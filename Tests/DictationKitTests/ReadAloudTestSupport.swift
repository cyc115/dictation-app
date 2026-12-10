import AVFoundation
import XCTest
@testable import DictationKit

/// A voice that's never on the network: each call's parts come from `respond` (by default about
/// 12 chars a second of quiet tone, plausible to the short-audio check), optionally after `delay`.
final class FakeVoice: ReadAloudVoice {
    let voice: ReadAloudConfig.Voice
    private(set) var spoken: [String] = []
    /// (call number from 0, text) → what it sends, or the error it ends with.
    var respond: (Int, String) -> Result<[VoicePart], Error>
    var delay: TimeInterval = 0
    /// Per call: an error to end with after its parts (a stream that breaks off part-way).
    var breakAfter: ((Int) -> Error?)?
    /// Per call, instead of `delay`.
    var delayFor: ((Int) -> TimeInterval)?

    init(_ voice: ReadAloudConfig.Voice = ReadAloudConfig.english, respond: ((Int, String) -> Result<[VoicePart], Error>)? = nil) {
        self.voice = voice
        self.respond = respond ?? { _, text in .success(FakeVoice.audio(seconds: Double(text.count) / 12)) }
    }

    /// The format, then `seconds` of tone in parts of 0.2 s.
    static func audio(seconds: Double, rate: Double = 24000) -> [VoicePart] {
        let data = pcm(seconds: seconds, rate: rate), part = Int(rate * 0.2) * 2
        return [.format(sampleRate: rate, generationID: "gen-test")]
            + stride(from: 0, to: data.count, by: part).map { .pcm(data.subdata(in: $0..<min($0 + part, data.count))) }
    }

    static func pcm(seconds: Double, rate: Double = 24000, amplitude: Double = 0.2) -> Data {
        let frames = Int(seconds * rate)
        var data = Data(capacity: frames * 2)
        for i in 0..<frames {
            let sample = Int16(amplitude * 32767 * sin(2 * .pi * 220 * Double(i) / rate))
            withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    func speak(_ text: String) -> AsyncThrowingStream<VoicePart, Error> {
        let call = spoken.count
        spoken.append(text)
        let result = respond(call, text), delay = delayFor?(call) ?? delay, brokeOff = breakAfter?(call)
        return AsyncThrowingStream { continuation in
            let task = Task {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                switch result {
                case .success(let parts):
                    for part in parts { continuation.yield(part) }
                    continuation.finish(throwing: brokeOff)
                case .failure(let error):
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Cleanup that never calls a model: the chunk as is, or as `transform` says.
final class FakeCleaner: SpeechCleaning {
    private(set) var cleaned: [String] = []
    var transform: (String) -> String = { $0 }
    /// What each cleanup "cost", as OpenRouter's usage would say.
    var cost: Double? = 0.0001
    func clean(_ chunk: String) async -> Cleaned {
        cleaned.append(chunk)
        return Cleaned(text: transform(chunk), cost: cost)
    }
}

/// Speakers that never make a sound: buffers are only listed, and "played" when the test says.
final class FakeOutput: ReaderOutput {
    private(set) var scheduled: [(buffer: AVAudioPCMBuffer, played: () -> Void)] = []
    private(set) var events: [String] = []
    var level: Float = 0.5
    var onReset: (() -> Void)?
    var rate: Float = 1

    func schedule(_ buffer: AVAudioPCMBuffer, played: @escaping () -> Void) { scheduled.append((buffer, played)) }
    func play() { events.append("play") }
    func pause() { events.append("pause") }
    func stop() { events.append("stop"); scheduled = [] }
    func close() { events.append("close"); scheduled = [] }

    /// The next `count` scheduled buffers finish playing.
    func finish(_ count: Int = 1) {
        for _ in 0..<count where !scheduled.isEmpty { scheduled.removeFirst().played() }
    }

    /// What's scheduled is lost, as a changed output device loses it (no `played` ever comes).
    func drop() { scheduled = [] }

    /// Everything scheduled finishes, and whatever that schedules next, until nothing's left.
    func finishAll(limit: Int = 10_000) {
        var n = 0
        while !scheduled.isEmpty, n < limit { finish(); n += 1 }
    }
}

/// Read Aloud with every part faked: no clipboard, network, model or sound; readings in a temp folder.
/// The saved speed, as `AppSettings.readAloudSpeed` keeps it.
final class SpeedSetting {
    var value: Double = 1
}

struct ReadAloudFakes {
    let readAloud: ReadAloud
    let speed: SpeedSetting
    let voice: FakeVoice
    let cleaner: FakeCleaner
    let output: FakeOutput
    let store: ReadingStore
}

func makeReadAloud(_ test: XCTestCase, key: String? = "test-key", selection: SelectionReader.Outcome = .empty,
                   voice: FakeVoice = FakeVoice(), store: ReadingStore? = nil, log: CloudLog = CloudLog { _, _ in },
                   voiceCost: @escaping (String, String) async -> Double? = { _, _ in 0.002 }) -> ReadAloudFakes {
    let cleaner = FakeCleaner(), output = FakeOutput()
    // A fixed clock: the day after `savedReadings`' newest. The store prunes readings older than 7 days
    // (at launch, and each time the tab shows), so the real clock would drop those fixed dates once a
    // week had passed. Readings a test makes now are later than this, so they're never pruned either.
    let store = store ?? ReadingStore(directory: makeTempURL(test, "Readings"), now: { readingsNow })
    let speed = SpeedSetting()
    let parts = ReadAloud.Parts(selection: { selection }, apiKey: { key }, frontApp: { "Notes" },
                                voice: { _, _ in voice }, cleaner: { _ in cleaner }, output: output,
                                speed: { speed.value }, setSpeed: { speed.value = $0 }, voiceCost: voiceCost)
    let readAloud = ReadAloud(store: store, parts: parts, log: log)
    MainActor.assumeIsolated {
        readAloud.pill.makePanel = { OffscreenPanel(contentRect: $0, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false) }
        readAloud.reduceMotion = { false }
    }
    test.addTeardownBlock { @MainActor in readAloud.close() }
    return ReadAloudFakes(readAloud: readAloud, speed: speed, voice: voice, cleaner: cleaner, output: output, store: store)
}

/// What the fake store takes for now: the day after `savedReadings`' newest (Nov 29, 2026).
let readingsNow = fixedDate(2026, 11, 30, 12, 0)

/// Saved readings for the tab, with audio, at fixed dates.
@MainActor
func savedReadings(_ store: ReadingStore) throws -> [Reading] {
    // Costs: the English one's real, the Chinese one saved before costs were kept (estimated), the
    // stopped one's voice lookup still out.
    var english = Reading(id: UUID(), date: fixedDate(2026, 11, 29, 14, 5), app: "Safari",
                          selection: "Show HN: A tiny build cache that cut our CI from 14 to 3 minutes.",
                          chunks: ["Show HN: A tiny build cache that cut our CI from 14 to 3 minutes.", "We kept rebuilding the same 900 MB."],
                          model: ReadAloudConfig.english.model, voice: ReadAloudConfig.english.voice)
    english.cleaned = ["Show HN: a tiny build cache that cut our CI from fourteen to three minutes.",
                       "We kept rebuilding the same nine hundred megabytes."]
    english.durations = [4.2, 3.1]
    english.addCosts(cleanup: 0.00011, voice: 0.0008, estimated: false)
    english.addCosts(cleanup: 0.00009, voice: 0.0006, estimated: false)
    var chinese = Reading(id: UUID(), date: fixedDate(2026, 11, 28, 9, 30), app: "WeChat", selection: "今天的天气非常好，我们一起去公园散步吧。",
                          chunks: ["今天的天气非常好，我们一起去公园散步吧。"], model: ReadAloudConfig.chinese.model, voice: ReadAloudConfig.chinese.voice)
    chinese.cleaned = chinese.chunks
    chinese.durations = [5.8]
    var stopped = Reading(id: UUID(), date: fixedDate(2026, 11, 27, 18, 45), app: "Notes", selection: "Three paragraphs about the trip.",
                          chunks: ["The first paragraph about the trip.", "The second.", "The third."],
                          model: ReadAloudConfig.english.model, voice: ReadAloudConfig.english.voice)
    stopped.cleaned = ["The first paragraph about the trip."]
    stopped.durations = [2.4]
    stopped.stoppedEarly = true
    stopped.addCosts(cleanup: 0.0001, voice: nil, estimated: false)
    for reading in [english, chinese, stopped] {
        for chunk in 0..<reading.ready {
            let writer = try store.writer(for: reading.id, chunk: chunk, sampleRate: 24000)
            try writer.write(PCM.buffer(FakeVoice.pcm(seconds: 0.4), sampleRate: 24000)!)
            writer.close()
        }
        store.save(reading)
    }
    return [english, chinese, stopped]
}
