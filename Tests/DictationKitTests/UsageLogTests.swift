import XCTest
@testable import DictationKit

/// The usage log (`UsageLog`): what's logged when, that it holds no text or key, rotation, and the
/// `DictationApp telemetry` summary.
final class UsageLogTests: XCTestCase {
    private func makeLog(maxBytes: Int = 8 << 20) -> UsageLog {
        UsageLog(file: makeTempURL(self, "events.jsonl"), maxBytes: maxBytes)
    }

    func testTheOffLogWritesNothing() {
        let log = UsageLog.off
        log.record(UsageEvent(.launch))
        XCTAssertFalse(log.isOn)
        XCTAssertEqual(log.events(), [])
    }

    /// Settings › anything, and the command line's `set`: one event per real change, none when the
    /// value stays, none for what `init` and a re-read of another process's change do.
    func testSettingChangesAreLoggedOnceEach() {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        let log = makeLog()
        settings.usage = log
        settings.polishEnabled = true
        settings.polishEnabled = true
        settings.mode = .toggle
        settings.setOpenRouterKey("sk-or-v1-secret")
        settings.exclude(ExcludedApp(bundleID: "com.example.game", name: "Game"))
        settings.setOn(true, builtIn: .readAloud)
        defaults.set(false, forKey: "aiPolishEnabled")  // another process
        settings.reloadFromDefaults()
        let changes = log.events().map { [$0.name ?? "", $0.from ?? "", $0.to ?? ""] }
        XCTAssertEqual(changes, [
            ["aiPolishEnabled", "off", "on"],
            ["activationMode", "hold", "toggle"],
            ["openRouterKey", "not set", "set"],
            ["excludedApps", "0", "1"],
            ["builtInCommands.read-aloud", "off", "on"],
        ])
        XCTAssertFalse(String(data: (try? Data(contentsOf: log.file!)) ?? Data(), encoding: .utf8)!.contains("secret"))
    }

    func testChangingTheModeIsLogged() {
        let settings = makeSettings(self)
        let log = makeLog()
        settings.usage = log
        let other = settings.setups.first { $0.id != settings.setup.id }!
        let before = settings.setup.id
        settings.setup = other
        settings.setup = other
        XCTAssertEqual(log.events().map { [$0.name, $0.from, $0.to] }, [["setup", before, other.id]])
    }

    func testTheCommandModeSettingIsGoneAndItsKeyCleared() {
        let defaults = makeDefaults(self)
        defaults.set(false, forKey: "commandMode")
        defaults.set(true, forKey: "streamWhileSpeaking")
        let settings = makeSettings(self, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "commandMode"))
        XCTAssertNil(defaults.object(forKey: "streamWhileSpeaking"))
        settings.setOpenRouterKey("test-key")
        XCTAssertTrue(settings.canDecideCommands, "on, whatever the old switch said")
    }

    func testTheSnapshotHasEverySettingButNotTheKey() {
        let settings = makeSettings(self)
        settings.setOpenRouterKey("sk-or-v1-secret")
        let snapshot = settings.snapshot
        XCTAssertEqual(snapshot["setup"], settings.setup.id)
        XCTAssertEqual(snapshot["openRouterKey"], "set")
        XCTAssertEqual(snapshot["aiPolishEnabled"], "off")
        XCTAssertFalse(snapshot.values.contains { $0.contains("secret") })
    }

    /// Corrections: typed and removed (not each keystroke), a capture, its accept and dismiss.
    func testFixesAreLoggedWithTheirSize() {
        let history = makeHistory(self)
        let log = makeLog()
        history.usage = log
        let id = history.add(text: "send it to Jon", duration: 2, setup: "cloud-flash")!
        history.setCorrection("s", for: id)
        history.setCorrection("send it to John", for: id)
        history.setCorrection("", for: id)
        let other = history.add(text: "meet at noon", duration: 1)!
        history.setCapture(Capture(edited: "meet at one", mode: .readback, app: "Notes"), for: other)
        history.accept(other)
        let events = log.events()
        XCTAssertEqual(events.map(\.kind), [.correction, .correction, .capture, .correction])
        XCTAssertEqual(events.map(\.name), ["typed", "removed", "readback", "accepted"])
        XCTAssertEqual(events[0].entry, id)
        XCTAssertEqual(events[0].mode, "cloud-flash")
        XCTAssertEqual(events[2].changed, 2, "noon → one: one out, one in")
        XCTAssertEqual(events[3].changed, 2)
    }

    func testWordsChangedCountsChineseWords() {
        XCTAssertEqual(UsageEvent.wordsChanged(from: "a b c", to: "a b c"), 0)
        XCTAssertEqual(UsageEvent.wordsChanged(from: "a b c", to: "a x c"), 2)
        XCTAssertGreaterThan(UsageEvent.wordsChanged(from: "我们明天开会", to: "我们后天开会"), 0)
    }

    func testTheRetentionSettingIsLogged() {
        let history = makeHistory(self)
        let log = makeLog()
        history.usage = log
        history.retention = .days30
        XCTAssertEqual(log.events().map { [$0.name, $0.to] }, [["historyRetention", "days30"]])
    }

    func testAFullLogMovesAsideAndKeepsGoing() {
        let log = makeLog(maxBytes: 400)
        for _ in 0..<20 { log.record(UsageEvent(.cancelled)) }
        log.flush()
        let file = log.file!
        XCTAssertTrue(FileManager.default.fileExists(atPath: UsageLog.rotated(file).path))
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
        XCTAssertLessThanOrEqual(size, 400)
        let kept = log.events().count
        XCTAssertGreaterThan(kept, 0)
        XCTAssertLessThan(kept, 20, "the oldest are dropped")
    }

    func testABrokenLineIsSkipped() throws {
        let log = makeLog()
        log.record(UsageEvent(.launch))
        log.flush()
        let handle = try FileHandle(forWritingTo: log.file!)
        handle.seekToEndOfFile()
        handle.write(Data("{not json\n".utf8))
        try handle.close()
        log.record(UsageEvent(.cancelled))
        XCTAssertEqual(log.events().map(\.kind), [.launch, .cancelled])
    }

    // MARK: Summary and command line

    private func event(_ kind: UsageEvent.Kind, _ day: Int, _ change: (inout UsageEvent) -> Void = { _ in }) -> UsageEvent {
        var event = UsageEvent(kind, date: fixedDate(2026, 12, day, 10, 0))
        change(&event)
        return event
    }

    private var sample: [UsageEvent] {
        [
            event(.launch, 1) { $0.version = "1.0.395"; $0.settings = ["setup": "on-device", "aiPolishEnabled": "on"] },
            event(.dictation, 1) { $0.mode = "on-device"; $0.speechModel = "local:qwen"; $0.transcribe = 0.4; $0.words = 10 },
            event(.dictation, 2) { $0.mode = "on-device"; $0.chosen = "cloud-flash"; $0.speechModel = "local:qwen"; $0.transcribe = 0.6; $0.words = 5; $0.chinese = true },
            event(.dictation, 3) {
                $0.mode = "cloud-flash"; $0.speechModel = "backup-model"; $0.speechBackup = true; $0.transcribe = 1.2
                $0.polishModel = "polisher"; $0.polish = 0.3; $0.polishBackup = false; $0.words = 7; $0.sent = true
            },
            event(.cancelled, 3) { $0.mode = "cloud-flash" },
            event(.command, 4) { $0.command = "volume"; $0.ok = true; $0.decide = 0.5 },
            event(.command, 4) { $0.command = "none"; $0.ok = false; $0.decide = 0.3 },
            event(.setting, 5) { $0.name = "setup"; $0.from = "on-device"; $0.to = "cloud-flash" },
            event(.correction, 5) { $0.name = "typed" },
        ]
    }

    func testTheSummaryAddsItUp() {
        let summary = UsageSummary(sample)
        XCTAssertEqual(summary.dictations, 3)
        XCTAssertEqual(summary.modes, ["on-device": 2, "cloud-flash": 1])
        XCTAssertEqual(summary.offlineFallbacks, 1)
        XCTAssertEqual(summary.sent, 1)
        XCTAssertEqual(summary.chinese, 1)
        XCTAssertEqual(summary.words, 22)
        XCTAssertEqual(summary.speech["local:qwen"]?.count, 2)
        XCTAssertEqual(summary.speech["backup-model"]?.backup, 1)
        XCTAssertEqual(summary.polish["polisher"]?.median, 0.3)
        XCTAssertEqual(summary.unfinished, ["cancelled": 1])
        XCTAssertEqual(summary.commands, 2)
        XCTAssertEqual(summary.commandsOK, 1)
        XCTAssertEqual(summary.commandsByName, ["volume": 1, "none": 1])
        XCTAssertEqual(summary.corrections, ["typed": 1])
        XCTAssertEqual(summary.settingChanges, ["setup": 1])
        XCTAssertEqual(summary.settings, ["setup": "cloud-flash", "aiPolishEnabled": "on"], "the snapshot, then the change")
        XCTAssertEqual(summary.versions, ["1.0.395"])
        XCTAssertTrue(summary.text.contains("Dictations: 3"))
    }

    func testTheCommandLinePrintsTheSummaryTailAndPath() throws {
        let log = makeLog()
        sample.forEach(log.record)
        var out: [String] = [], err: [String] = []
        let io = UsageCommand.IO(out: { out.append($0) }, err: { err.append($0) }, now: { fixedDate(2026, 12, 5, 12, 0) })
        XCTAssertEqual(UsageCommand.run([], log: log, io: io), 0)
        XCTAssertTrue(out.last!.contains("Dictations: 3"))
        XCTAssertEqual(UsageCommand.run(["summary", "--json", "--days", "2"], log: log, io: io), 0)
        let recent = try JSONDecoder().decode(UsageSummary.self, from: Data(out.last!.utf8), dates: true)
        XCTAssertEqual(recent.dictations, 0, "only the last two days: commands and the change")
        XCTAssertEqual(recent.commands, 2)
        XCTAssertEqual(UsageCommand.run(["tail", "2"], log: log, io: io), 0)
        XCTAssertTrue(out.suffix(2).allSatisfy { $0.hasPrefix("{") })
        XCTAssertEqual(UsageCommand.run(["path"], log: log, io: io), 0)
        XCTAssertEqual(out.last, log.file?.path)
        XCTAssertEqual(UsageCommand.run(["nonsense"], log: log, io: io), 2)
        XCTAssertEqual(UsageCommand.run(["--days", "x"], log: log, io: io), 2)
        XCTAssertEqual(err.count, 2)
    }
}

private extension JSONDecoder {
    func decode<T: Decodable>(_ type: T.Type, from data: Data, dates: Bool) throws -> T {
        dateDecodingStrategy = .iso8601
        return try decode(type, from: data)
    }
}
