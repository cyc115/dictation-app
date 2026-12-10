import Foundation

/// `DictationApp telemetry …`: reads the usage log (`UsageLog`) from a shell, for tuning settings and
/// defaults from what you actually do.
///
///   DictationApp telemetry [summary] [--days N] [--json]   totals: modes, waits per model, commands, fixes, settings
///   DictationApp telemetry tail [N]                        the last N events (20), one JSON line each
///   DictationApp telemetry path                            where the log is
///
/// Exit status: 0 done, 2 bad usage.
enum UsageCommand {
    struct IO {
        var out: (String) -> Void = { print($0) }
        var err: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
        var now: () -> Date = { Date() }
    }

    static func runIfRequested(_ arguments: [String] = CommandLine.arguments) -> Int32? {
        guard arguments.dropFirst().first == "telemetry" else { return nil }
        return run(Array(arguments.dropFirst(2)), log: .live())
    }

    static let usage = """
        usage: DictationApp telemetry [summary] [--days N] [--json]
               DictationApp telemetry tail [N]
               DictationApp telemetry path
        """

    static func run(_ arguments: [String], log: UsageLog, io: IO = IO()) -> Int32 {
        let json = arguments.contains("--json")
        var args = arguments.filter { $0 != "--json" }
        var days: Int?
        if let flag = args.firstIndex(of: "--days") {
            guard flag + 1 < args.count, let n = Int(args[flag + 1]), n > 0 else { io.err(usage); return 2 }
            days = n
            args.removeSubrange(flag...(flag + 1))
        }
        switch (args.first, args.count) {
        case (nil, _), ("summary", 1):
            var events = log.events()
            if let days {
                let since = io.now().addingTimeInterval(-Double(days) * 86_400)
                events = events.filter { $0.date >= since }
            }
            let summary = UsageSummary(events)
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                io.out(String(decoding: (try? encoder.encode(summary)) ?? Data(), as: UTF8.self))
            } else {
                io.out(summary.text)
            }
            return 0
        case ("tail", 1), ("tail", 2):
            guard let n = args.count == 2 ? Int(args[1]) : 20, n > 0 else { io.err(usage); return 2 }
            for event in log.events().suffix(n) {
                io.out(String(decoding: (try? UsageLog.encoder.encode(event)) ?? Data(), as: UTF8.self))
            }
            return 0
        case ("path", 1):
            io.out(log.file?.path ?? "off")
            return 0
        case ("help", _), ("--help", _), ("-h", _):
            io.out(usage)
            return 0
        default:
            io.err(usage)
            return 2
        }
    }
}

/// The usage log's totals: what `DictationApp telemetry` shows.
struct UsageSummary: Codable, Equatable {
    struct Waits: Codable, Equatable {
        var count: Int
        var median: Double
        var p95: Double
        /// Share answered by the backup model.
        var backup: Double?
    }

    var from: Date?
    var to: Date?
    var events: Int
    var launches: Int
    var versions: [String]
    var dictations: Int
    /// Dictations per mode (setup id) used.
    var modes: [String: Int]
    /// Dictations made with Offline standing in for a mode that needs the internet.
    var offlineFallbacks: Int
    var sent: Int
    var chinese: Int
    var words: Int
    /// Stop → transcript, per speech model; transcript → polished text, per polish model.
    var speech: [String: Waits]
    var polish: [String: Waits]
    /// Dictations that ended without text, per kind (failed, empty, cancelled).
    var unfinished: [String: Int]
    var commands: Int
    var commandsByName: [String: Int]
    var commandsOK: Int
    var commandWait: Waits?
    /// Corrections by what happened (typed, accepted, dismissed, removed), and captured edits.
    var corrections: [String: Int]
    var captures: Int
    /// Setting changes per setting.
    var settingChanges: [String: Int]
    /// Each setting as it stands at the end: the last launch's snapshot, then the changes since.
    var settings: [String: String]

    init(_ events: [UsageEvent]) {
        from = events.first?.date
        to = events.last?.date
        self.events = events.count
        let launches = events.filter { $0.kind == .launch }
        self.launches = launches.count
        versions = launches.compactMap(\.version).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        let dictations = events.filter { $0.kind == .dictation }
        self.dictations = dictations.count
        modes = Self.count(dictations.compactMap(\.mode))
        offlineFallbacks = dictations.filter { $0.chosen != nil }.count
        sent = dictations.filter { $0.sent == true }.count
        chinese = dictations.filter { $0.chinese == true }.count
        words = dictations.compactMap(\.words).reduce(0, +)
        speech = Self.waits(dictations, model: \.speechModel, seconds: \.transcribe, backup: \.speechBackup)
        polish = Self.waits(dictations, model: \.polishModel, seconds: \.polish, backup: \.polishBackup)
        unfinished = Self.count(events.filter { [.failed, .empty, .cancelled].contains($0.kind) }.map(\.kind.rawValue))
        let commands = events.filter { $0.kind == .command }
        self.commands = commands.count
        commandsByName = Self.count(commands.compactMap(\.command))
        commandsOK = commands.filter { $0.ok == true }.count
        commandWait = Self.waits(commands.compactMap(\.decide), backup: [])
        corrections = Self.count(events.filter { $0.kind == .correction }.compactMap(\.name))
        captures = events.filter { $0.kind == .capture }.count
        let changes = events.filter { $0.kind == .setting }
        settingChanges = Self.count(changes.compactMap(\.name))
        var settings: [String: String] = [:]
        for event in events {
            if event.kind == .launch, let snapshot = event.settings { settings = snapshot }
            if event.kind == .setting, let name = event.name, let to = event.to { settings[name] = to }
        }
        self.settings = settings
    }

    private static func count(_ values: [String]) -> [String: Int] {
        values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    private static func waits(_ events: [UsageEvent], model: KeyPath<UsageEvent, String?>, seconds: KeyPath<UsageEvent, Double?>,
                              backup: KeyPath<UsageEvent, Bool?>) -> [String: Waits] {
        Dictionary(grouping: events.filter { $0[keyPath: model] != nil && $0[keyPath: seconds] != nil }) { $0[keyPath: model]! }
            .compactMapValues { group in waits(group.compactMap { $0[keyPath: seconds] }, backup: group.compactMap { $0[keyPath: backup] }) }
    }

    private static func waits(_ seconds: [Double], backup: [Bool]) -> Waits? {
        guard !seconds.isEmpty else { return nil }
        let sorted = seconds.sorted()
        func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded()))] }
        return Waits(count: sorted.count, median: at(0.5), p95: at(0.95),
                     backup: backup.isEmpty ? nil : Double(backup.filter { $0 }.count) / Double(backup.count))
    }

    /// For a person: a few lines a section.
    var text: String {
        guard events > 0 else { return "No usage logged yet." }
        let day = Date.FormatStyle.dateTime.year().month(.abbreviated).day()
        func top(_ counts: [String: Int]) -> String {
            counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        }
        func line(_ name: String, _ w: Waits) -> String {
            String(format: "  %@: %d, median %.2f s, p95 %.2f s", name, w.count, w.median, w.p95)
                + (w.backup.map { String(format: ", backup %.0f%%", $0 * 100) } ?? "")
        }
        var lines = ["\(events) events, \(from.map { $0.formatted(day) } ?? "?") – \(to.map { $0.formatted(day) } ?? "?"); \(launches) launches (\(versions.joined(separator: ", ")))"]
        lines.append("Dictations: \(dictations) (\(top(modes))); \(offlineFallbacks) on Offline for lack of internet; \(sent) sent; \(chinese) with Chinese; \(words) words")
        if !unfinished.isEmpty { lines.append("Without text: \(top(unfinished))") }
        if !speech.isEmpty { lines.append("Speech waits:"); lines += speech.sorted { $0.key < $1.key }.map { line($0.key, $0.value) } }
        if !polish.isEmpty { lines.append("Polish waits:"); lines += polish.sorted { $0.key < $1.key }.map { line($0.key, $0.value) } }
        if commands > 0 {
            lines.append("Commands: \(commands), \(commandsOK) ran (\(top(commandsByName)))")
            if let commandWait { lines.append(line("decide and run", commandWait)) }
        }
        if !corrections.isEmpty || captures > 0 { lines.append("Fixes: \(top(corrections)); \(captures) captured edits") }
        if !settingChanges.isEmpty { lines.append("Settings changed: \(top(settingChanges))") }
        return lines.joined(separator: "\n")
    }
}
