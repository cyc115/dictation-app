import AVFoundation
import Foundation

/// One reading: what was selected, what was said, and where its audio is. Saved as `reading.json`
/// beside its `chunk-N.m4a` files.
struct Reading: Codable, Equatable, Identifiable {
    let id: UUID
    let date: Date
    /// The app the text was selected in.
    var app: String?
    /// The selection as read (cut to `ReadAloudConfig.maxCharacters`).
    var selection: String
    /// The chunks it was split into (`ReadingChunker`), all of them, read or not.
    var chunks: [String]
    /// What was spoken for each chunk generated so far, in order (after cleanup).
    var cleaned: [String] = []
    var model: String
    var voice: String
    /// Seconds of audio per chunk generated.
    var durations: [TimeInterval] = []
    /// OpenRouter's generation id per chunk generated (empty when it sent none).
    var generationIDs: [String] = []
    /// The voice failed part-way: `cleaned.count` of `chunks.count` were read.
    var stoppedEarly = false
    /// Per chunk generated, in dollars: its cleanup (nil: OpenRouter didn't say, as when it timed out)
    /// and its voice call (nil while the lookup is on its way), and whether that voice cost is an
    /// estimate. All nil in readings saved before costs were kept.
    var cleanupCost: [Double?]?
    var voiceCost: [Double?]?
    var estimated: [Bool]?

    var duration: TimeInterval { durations.reduce(0, +) }

    /// What a reading cost: the sum, whether any of it is estimated, and whether a lookup is still out.
    struct Cost: Equatable {
        var total = 0.0
        var estimated = false
        var pending = false

        /// "$0.0123", "~$0.0123" with an estimate in it, "…" while a lookup is out.
        var label: String { pending ? "…" : (estimated ? "~" : "") + String(format: "$%.4f", total) }
    }

    var cost: Cost {
        var cost = Cost()
        for chunk in 0..<ready {
            if let cleanup = cleanupCost.flatMap({ $0.indices.contains(chunk) ? $0[chunk] : nil }) {
                cost.total += cleanup
            } else if cleanupCost != nil {
                cost.estimated = true  // OpenRouter didn't say (a timeout): not counted, so the total isn't exact
            }
            guard let voiceCost else {  // saved before costs were kept
                cost.total += estimate(chunk)
                cost.estimated = true
                continue
            }
            if voiceCost.indices.contains(chunk), let paid = voiceCost[chunk] {
                cost.total += paid
                if estimated.map({ $0.indices.contains(chunk) && $0[chunk] }) ?? false { cost.estimated = true }
            } else {
                cost.pending = true
            }
        }
        return cost
    }

    /// Chunk `chunk`'s voice cost as estimated from its characters or audio seconds (0 for an unknown model).
    func estimate(_ chunk: Int) -> Double {
        guard let voice = ReadAloudConfig.voices.first(where: { $0.model == model }) else { return 0 }
        let chars = cleaned.indices.contains(chunk) ? cleaned[chunk].count : 0
        let seconds = durations.indices.contains(chunk) ? durations[chunk] : 0
        return voice.estimate(chars: chars, seconds: seconds)
    }

    /// A chunk generated: its costs so far (the voice's still to be looked up when `voice` is nil and not estimated).
    mutating func addCosts(cleanup: Double?, voice: Double?, estimated isEstimate: Bool) {
        cleanupCost = (cleanupCost ?? []) + [cleanup]
        voiceCost = (voiceCost ?? []) + [voice]
        estimated = (estimated ?? []) + [isEstimate]
    }

    /// Chunk `chunk`'s voice cost landed: OpenRouter's, or (nil) the estimate.
    mutating func setVoiceCost(_ chunk: Int, _ cost: Double?) { setVoiceCost(chunk, calls: [cost]) }

    /// The same for a chunk that took several calls: their sum, each one OpenRouter never priced estimated.
    mutating func setVoiceCost(_ chunk: Int, calls: [Double?]) {
        guard var costs = voiceCost, var guesses = estimated, costs.indices.contains(chunk), guesses.indices.contains(chunk) else { return }
        let estimate = estimate(chunk)
        costs[chunk] = calls.reduce(0) { $0 + ($1 ?? estimate) }
        guesses[chunk] = calls.contains { $0 == nil }
        voiceCost = costs
        estimated = guesses
    }

    /// The voice costs that landed in `saved` (a lookup saves there) and not yet here.
    mutating func takeCosts(from saved: Reading?) {
        guard let saved, let theirs = saved.voiceCost else { return }
        for (chunk, cost) in theirs.enumerated() where cost != nil {
            guard voiceCost?.indices.contains(chunk) == true, voiceCost?[chunk] == nil else { continue }
            voiceCost?[chunk] = cost
            if let guess = saved.estimated, guess.indices.contains(chunk) { estimated?[chunk] = guess[chunk] }
        }
    }

    /// At launch no lookup is out: a voice cost that never landed is estimated.
    mutating func settleCosts() {
        guard let costs = voiceCost else { return }
        for chunk in costs.indices where costs[chunk] == nil { setVoiceCost(chunk, nil) }
    }
    /// Chunks with audio.
    var ready: Int { min(cleaned.count, durations.count) }
    var language: String { ReadAloudConfig.voices.first { $0.model == model }?.language ?? model }
    /// For the Read Aloud tab: the first line of what was said (or selected, before any was).
    var firstLine: String {
        (cleaned.first ?? chunks.first ?? selection).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }
}

/// Every reading for `ReadAloudConfig.keepFor` (7 days): `Readings/<uuid>/` in the app's folder,
/// `reading.json` and the audio, AAC at the encoder's own bitrate (forcing 96 kbps is refused for
/// 24 kHz mono; raw PCM would be ~170 MB an hour), written as the voice sends it. Replays read these,
/// never the API. Made once in `AppServices.live()`; tests use a temporary folder.
final class ReadingStore: ObservableObject {
    let directory: URL
    /// Newest first.
    @Published private(set) var readings: [Reading] = []
    private let now: () -> Date

    init(directory: URL = AppPaths.directory("Readings"), now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
        prune()
        // Launch: lookups that were out when the app quit won't land.
        readings = readings.map { reading in
            var settled = reading
            settled.settleCosts()
            // Saved, so a later prune (which reads the files again) doesn't bring the "…" back.
            if settled != reading { JSONFile.save(settled, to: folder(reading.id).appendingPathComponent("reading.json"), pretty: true) }
            return settled
        }
    }

    func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }
    func audioURL(_ id: UUID, chunk: Int) -> URL { folder(id).appendingPathComponent("chunk-\(chunk + 1).m4a") }

    var last: Reading? { readings.first }
    func reading(_ id: UUID) -> Reading? { readings.first { $0.id == id } }

    /// Saves `reading` (new or changed) and lists it.
    func save(_ reading: Reading) {
        JSONFile.save(reading, to: folder(reading.id).appendingPathComponent("reading.json"), pretty: true)
        var all = readings.filter { $0.id != reading.id }
        all.append(reading)
        readings = all.sorted { $0.date > $1.date }
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
        readings.removeAll { $0.id == id }
    }

    /// Reads the folder again, deleting readings older than `keepFor` (at launch and after each new
    /// reading), except `keeping` (the one open in the pill).
    func prune(keeping: UUID? = nil) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let cutoff = now().addingTimeInterval(-ReadAloudConfig.keepFor)
        var kept: [Reading] = []
        for folder in folders where folder.hasDirectoryPath || (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            guard let reading = JSONFile.read(Reading.self, from: folder.appendingPathComponent("reading.json")) else { continue }
            if reading.date < cutoff, reading.id != keeping {
                try? FileManager.default.removeItem(at: folder)
            } else {
                kept.append(reading)
            }
        }
        readings = kept.sorted { $0.date > $1.date }
    }

    /// A file for chunk `chunk`'s audio, written as the PCM comes in.
    func writer(for id: UUID, chunk: Int, sampleRate: Double) throws -> ChunkWriter {
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        return try ChunkWriter(url: audioURL(id, chunk: chunk), sampleRate: sampleRate)
    }

    /// Chunk `chunk`'s saved audio, in parts of about 0.2 s, ready to play; empty when there's none.
    func audio(_ id: UUID, chunk: Int) -> [AVAudioPCMBuffer] {
        guard let file = try? AVAudioFile(forReading: audioURL(id, chunk: chunk)) else { return [] }
        let format = file.processingFormat
        let part = AVAudioFrameCount(format.sampleRate * 0.2)
        var buffers: [AVAudioPCMBuffer] = []
        while file.framePosition < file.length, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: part) {
            guard (try? file.read(into: buffer, frameCount: part)) != nil, buffer.frameLength > 0 else { break }
            buffers.append(buffer)
        }
        return buffers
    }
}

/// One chunk's audio file: AAC in an .m4a, from float PCM buffers.
final class ChunkWriter {
    private let file: AVAudioFile
    private(set) var frames: AVAudioFramePosition = 0
    let sampleRate: Double

    init(url: URL, sampleRate: Double) throws {
        self.sampleRate = sampleRate
        // No bitrate: the encoder picks one that 24 kHz mono takes.
        file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                                                          AVNumberOfChannelsKey: 1],
                               commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func write(_ buffer: AVAudioPCMBuffer) throws {
        try file.write(from: buffer)
        frames += AVAudioFramePosition(buffer.frameLength)
    }

    var seconds: TimeInterval { Double(frames) / sampleRate }

    func close() { file.close() }
}
