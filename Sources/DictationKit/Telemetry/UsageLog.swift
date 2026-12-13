import Foundation

/// One thing that happened, for the usage log: ids, names and numbers only, never what you said,
/// a term, a command's words or the key. Fields that don't apply to its `kind` are nil (and left out
/// of the file).
struct UsageEvent: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        /// The app started: its version and every setting (`settings`).
        case launch
        /// A setting changed (`name`, `from`, `to`), in Settings or from `DictationApp settings`.
        case setting
        /// A dictation was pasted.
        case dictation
        /// A dictation that never became text: every speech model failed, or the mic heard nothing.
        case failed
        /// Stopped, but the speech model heard nothing: nothing pasted.
        case empty
        /// Cancelled while speaking.
        case cancelled
        /// Command mode ran (or found no) command.
        case command
        /// You corrected a dictation in Corrections (or took a correction away).
        case correction
        /// *Learn from my edits* caught how you edited a dictation right after the paste.
        case capture
    }

    var date: Date
    var kind: Kind

    // setting
    var name: String?
    var from: String?
    var to: String?

    // dictation, failed, empty, cancelled, command
    /// The mode (setup id) the dictation used; `chosen` when that was a different one (Offline
    /// standing in for a mode that needs the internet).
    var mode: String?
    var chosen: String?
    /// How long you spoke, then stop → transcript, transcript → polished text, in seconds.
    var spoke: Double?
    var transcribe: Double?
    var polish: Double?
    /// The models whose answers were used, and whether the backup gave them.
    var speechModel: String?
    var speechBackup: Bool?
    var polishModel: String?
    var polishBackup: Bool?
    /// Model requests that failed along the way (the answer came from another).
    var failures: Int?
    /// The pasted text's size: words, and whether it has Chinese in it.
    var words: Int?
    var chinese: Bool?
    /// Pressed Enter to send it (the Command & Enter button).
    var sent: Bool?
    /// The History entry, so a correction or capture can be matched to its dictation.
    var entry: UUID?
    /// Started as a command, switched to a dictation with the Dictate key.
    var fromCommand: Bool?

    // command
    var command: String?
    var ok: Bool?
    /// What picked the command ("jev", "local", a model id), and how long picking and running it took.
    var decider: String?
    var decide: Double?

    // correction, capture
    /// How many words differ between the pasted text and the fix.
    var changed: Int?

    // launch
    var version: String?
    var settings: [String: String]?

    init(_ kind: Kind, date: Date = Date()) {
        self.kind = kind
        self.date = date
    }
}

/// The usage log: what you do with the app, so its settings and defaults can be tuned from data
/// rather than guesses. One JSON object a line in `Telemetry/events.jsonl` in the app's folder. It
/// never leaves the Mac, and holds no dictated text (`UsageEvent`). Read it with
/// `DictationApp telemetry` (`UsageCommand`).
///
/// Written off the main thread, one `write` per line on a file opened for appending, so the app
/// and `DictationApp settings set …` (another process) can both add to it. Past `maxBytes` the file
/// moves to `events.1.jsonl` (the one before that is dropped). Made once in `AppServices.live()`;
/// everything else is handed the off one (`file` nil), so tests never write.
final class UsageLog {
    let file: URL?
    let maxBytes: Int
    private let queue = DispatchQueue(label: "DictationApp.usage", qos: .utility)

    static let liveFile = AppPaths.directory("Telemetry").appendingPathComponent("events.jsonl")
    /// Records nothing.
    static var off: UsageLog { UsageLog(file: nil) }
    static func live() -> UsageLog { UsageLog(file: liveFile) }

    init(file: URL?, maxBytes: Int = 8 << 20) {
        self.file = file
        self.maxBytes = maxBytes
    }

    var isOn: Bool { file != nil }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func record(_ event: UsageEvent) {
        guard let file, var line = try? Self.encoder.encode(event) else { return }
        line.append(0x0A)
        queue.async { [maxBytes] in Self.append(line, to: file, maxBytes: maxBytes) }
    }

    /// Waits for every `record` so far to be written (tests, and the command line before it exits).
    func flush() { queue.sync {} }

    private static func append(_ line: Data, to file: URL, maxBytes: Int) {
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? manager.attributesOfItem(atPath: file.path))?[.size] as? Int, size + line.count > maxBytes {
            let older = rotated(file)
            try? manager.removeItem(at: older)
            try? manager.moveItem(at: file, to: older)
        }
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    /// events.jsonl → events.1.jsonl.
    static func rotated(_ file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(file.deletingPathExtension().lastPathComponent + ".1.jsonl")
    }

    /// Every event in the log, oldest first (the rotated file's, then the current one's); lines that
    /// don't read are skipped.
    func events() -> [UsageEvent] {
        flush()
        guard let file else { return [] }
        return [Self.rotated(file), file].flatMap { url -> [UsageEvent] in
            guard let data = try? Data(contentsOf: url) else { return [] }
            return data.split(separator: 0x0A).compactMap { try? Self.decoder.decode(UsageEvent.self, from: Data($0)) }
        }
    }
}

extension UsageEvent {
    /// A pasted dictation: no text, only its size.
    static func dictation(mode: String, chosen: String, spoke: Double, transcribe: Double, polish: Double?,
                          speech: ModelAnswer?, polished: ModelAnswer?, text: String, sent: Bool, entry: UUID?) -> UsageEvent {
        var event = UsageEvent(.dictation)
        event.mode = mode
        event.chosen = chosen == mode ? nil : chosen
        event.spoke = spoke.rounded(places: 2)
        event.transcribe = transcribe.rounded(places: 3)
        event.polish = polish?.rounded(places: 3)
        event.speechModel = speech?.model
        event.speechBackup = speech.map(\.byBackup)
        event.polishModel = polished?.model
        event.polishBackup = polished.map(\.byBackup)
        let failures = (speech?.failures?.count ?? 0) + (polished?.failures?.count ?? 0)
        event.failures = failures == 0 ? nil : failures
        event.words = Insights.wordCount(text)
        event.chinese = text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        event.sent = sent ? true : nil
        event.entry = entry
        return event
    }

    /// A setting's change; nil when it didn't change.
    static func setting(_ name: String, from: String, to: String) -> UsageEvent? {
        guard from != to else { return nil }
        var event = UsageEvent(.setting)
        event.name = name
        event.from = from
        event.to = to
        return event
    }

    /// How many words differ between what was pasted and the fix (words added plus words removed;
    /// Chinese is split into words the way Insights counts them).
    static func wordsChanged(from old: String, to new: String) -> Int {
        let diff = words(new).difference(from: words(old))
        return diff.insertions.count + diff.removals.count
    }

    private static func words(_ text: String) -> [Substring] {
        var words: [Substring] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, _ in
            if let word { words.append(Substring(word)) }
        }
        return words
    }
}

extension Double {
    /// Rounded to `places` decimals: the usage log's seconds (2 for speaking, 3 for waits).
    func rounded(places: Int) -> Double {
        let scale = Foundation.pow(10, Double(places))
        return (self * scale).rounded() / scale
    }
}
