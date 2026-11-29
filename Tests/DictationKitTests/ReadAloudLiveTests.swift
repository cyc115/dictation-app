import AVFoundation
import XCTest
@testable import DictationKit

/// Speakers that play nothing and say each buffer played at once, so a live reading runs through.
private final class SilentOutput: ReaderOutput {
    var level: Float { 0 }
    var onReset: (() -> Void)?
    var rate: Float = 1
    func schedule(_ buffer: AVAudioPCMBuffer, played: @escaping () -> Void) { DispatchQueue.main.async(execute: played) }
    func play() {}
    func pause() {}
    func stop() {}
    func close() {}
}

/// The real cleanup and both real voices, through `ReadAloud.start` with an injected selection (the
/// app's own path, not a helper), on silent speakers. Opt-in: ./test.sh --live (~$0.002). The clips
/// are left in a temp folder, printed at the end, to listen to.
@MainActor
final class ReadAloudLiveTests: XCTestCase {
    private let english = """
        Show HN: A tiny build cache that cut our CI from ~14 min to 3 min. We kept rebuilding the same 900 MB of dependencies on every push to https://github.com/acme/ci-cache/pull/2114.
        So we hashed the lockfile (sha256: 9f2c41e41a) and stored the result in S3. The whole thing is ~200 LOC; config lives in .cache/config.yml. Happy to answer Qs, ping me @jkl on X.
        """
    private let chinese = "今天下午三点，我们在 2 号会议室讨论新版本的发布计划。请大家提前看一下文档：https://example.com/plan ，有问题随时在群里说。"

    func testLiveReadsEnglishAndChineseAloud() async throws {
        let key = try liveOpenRouterKey()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DictationApp-ReadAloud-live-\(Int(Date().timeIntervalSince1970))")
        let store = ReadingStore(directory: folder)
        let log = CloudLog { _, text in print("[live] readaloud: \(text)") }
        let readAloud = ReadAloud(store: store, parts: ReadAloud.Parts(
            selection: { .empty }, apiKey: { key }, frontApp: { "Live test" },
            voice: { OpenRouterVoice(voice: $0, apiKey: $1, log: log) }, cleaner: { SpeechCleaner(apiKey: $0, log: log) },
            output: SilentOutput(), voiceCost: { await GenerationCost(apiKey: $0, log: log).cost(of: $1) }), log: log)
        addTeardownBlock { @MainActor in readAloud.close() }
        for (name, text, voice) in [("English", english, ReadAloudConfig.english), ("Chinese", chinese, ReadAloudConfig.chinese)] {
            let started = Date()
            let result = await readAloud.start(selection: text, app: "Live test")
            let firstAudio = Date().timeIntervalSince(started)
            print("[live] \(name): first audio in \(String(format: "%.2f", firstAudio)) s, cleanup included")
            XCTAssertTrue(result.ok, "\(name): \(result.message) \(result.details ?? "")")
            XCTAssertLessThan(firstAudio, 10, name)
            let end = Date().addingTimeInterval(90)
            func done() -> Bool { store.last.map { $0.ready == $0.chunks.count || $0.stoppedEarly } ?? false }
            while !done(), Date() < end { try await Task.sleep(for: .milliseconds(100)) }
            let reading = try XCTUnwrap(store.last)
            XCTAssertEqual(reading.model, voice.model)
            XCTAssertFalse(reading.stoppedEarly, name)
            XCTAssertEqual(reading.ready, reading.chunks.count, name)
            for (chunk, spoken) in reading.cleaned.enumerated() {
                let file = try AVAudioFile(forReading: store.audioURL(reading.id, chunk: chunk))
                let seconds = Double(file.length) / file.processingFormat.sampleRate
                print("[live] \(name) chunk \(chunk + 1): \(String(format: "%.1f", seconds)) s for \(spoken.count) chars: \(spoken)")
                XCTAssertGreaterThanOrEqual(seconds, ReadAloud.minimumSeconds(spoken), "\(name) chunk \(chunk + 1) implausibly short")
                XCTAssertFalse(spoken.contains("https://"), "a URL is never read out")
            }
            // OpenRouter's records lag: the lookups land within ~15 s of each chunk.
            let costsBy = Date().addingTimeInterval(30)
            while store.reading(reading.id)?.cost.pending ?? false, Date() < costsBy { try await Task.sleep(for: .milliseconds(250)) }
            let costed = try XCTUnwrap(store.reading(reading.id))
            for chunk in 0..<costed.ready {
                let cleanup = costed.cleanupCost?[chunk].map { String(format: "$%.6f", $0) } ?? "-"
                let voice = costed.voiceCost?[chunk].map { String(format: "$%.6f", $0) } ?? "-"
                print("[live] \(name) chunk \(chunk + 1) cost: cleanup \(cleanup), voice \(voice)" + (costed.estimated?[chunk] == true ? " (estimated)" : ""))
            }
            print("[live] \(name) total: \(costed.cost.label)")
            XCTAssertFalse(costed.cost.pending, "\(name): every voice cost looked up")
            readAloud.close()
        }
        print("[live] clips to listen to: \(folder.path)")
    }
}
