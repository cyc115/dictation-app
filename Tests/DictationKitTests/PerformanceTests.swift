import AppKit
import AVFoundation
import XCTest
@testable import DictationKit

/// Budgets for the code that runs while you dictate or open the app.
/// Each prints "[perf] …" timings; budgets are ~10x the measured time on an M-series Mac,
/// so they catch real regressions (e.g. an accidental O(n²)) without flaking.
final class PerformanceTests: XCTestCase {
    /// The speech hint's echo check runs on every hinted dictation before its text is delivered.
    /// Worst case: a separator after every word, so 2,000 pieces to look up.
    func testEchoCheckOnALongTranscript() {
        let context = SpeechContext(words: (0..<20).map { "Term \($0)" })
        let transcript = (0..<2_000).map { $0 % 7 == 0 ? "Term \($0 % 20)" : "word\($0)" }.joined(separator: ", ")
        XCTAssertFalse(context.isEcho(transcript))
        assertFaster(than: 0.010, iterations: 50, "speech hint echo check: 2,000 words, 20 terms") {
            _ = context.isEcho(transcript)
        }
    }

    /// Every pasted dictation is logged right after the paste (`UsageLog.record`): the caller only
    /// encodes one line; the write happens off its thread.
    func testUsageLogRecordOnTheMainThread() {
        let log = UsageLog(file: makeTempURL(self, "events.jsonl"))
        let event = UsageEvent.dictation(mode: "cloud-flash", chosen: "cloud-flash", spoke: 4.2, transcribe: 0.8, polish: 0.4,
                                         speech: ModelAnswer(main: "a/b"), polished: ModelAnswer(main: "c/d"),
                                         text: String(repeating: "word ", count: 200), sent: false, entry: UUID())
        assertFaster(than: 0.000_5, iterations: 500, "usage log: record one dictation") {
            log.record(event)
        }
        log.flush()
    }

    /// Intelligent mic selection judges every buffer of every open mic (~47×/s each, four mics open).
    func testMicSelectorPerBuffer() {
        var selector = MicSelector(mics: 4)
        var n: Float = 0
        assertFaster(than: 0.000_1, iterations: 2_000, "mic selector: judge one buffer with 4 mics open") {
            n += 1
            selector.add(-40 + (n.truncatingRemainder(dividingBy: 7)) * 3, mic: Int(n) % 4)
            _ = selector.better(than: 0)
        }
    }

    /// Runs on the audio thread ~47×/s (1024 frames at 48 kHz = 21 ms per buffer).
    func testMicLevelPerBuffer() {
        let buffer = makeBuffer(amplitude: 0.2)
        assertFaster(than: 0.000_5, iterations: 2_000, "mic level per 1024-frame buffer") {
            _ = MicCapture.level(of: buffer)
        }
    }

    /// HALInput's render callback cuts each CoreAudio I/O cycle (often 512 frames) into ~21 ms chunks
    /// on the real-time audio thread; overrunning it drops audio.
    func testMicChunkingPerIOCycle() {
        var chunker = AudioChunker(format: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!)
        let samples = [Float](repeating: 0.1, count: 512)
        var chunks = 0
        assertFaster(than: 0.000_2, iterations: 2_000, "mic chunking per 512-frame I/O cycle") {
            samples.withUnsafeBufferPointer { chunker.append($0.baseAddress!, 512) { _ in chunks += 1 } }
        }
        XCTAssertGreaterThan(chunks, 0)
    }

    /// With "Keep recordings" on, the mic tap also converts each buffer to 16 kHz and writes it
    /// (on-device and cloud alike); a buffer arrives every 21 ms.
    /// Worst case: a silent buffer is scanned in full on every tap until a sample is non-zero.
    func testSilenceCheckPerBuffer() {
        let silent = makeBuffer(amplitude: 0)
        assertFaster(than: 0.000_2, iterations: 2_000, "mic silence check per 1024-frame buffer") {
            _ = MicCapture.hasSignal(silent)
        }
    }

    func testRecordingPerBuffer() throws {
        let recorder = try WAVRecorder(url: makeTempURL(self, "rec.wav"))
        let buffer = makeBuffer(amplitude: 0.2)
        assertFaster(than: 0.002, iterations: 500, "WAV recorder append per 1024-frame buffer") {
            recorder.append(buffer)
        }
        recorder.finish()
    }

    /// Redrawn on every buffer while listening; must fit well inside a 16 ms frame.
    func testWaveformRedraw() {
        let waveform = WaveformView(frame: NSRect(x: 0, y: 0, width: 72, height: 20))
        let rep = waveform.bitmapImageRepForCachingDisplay(in: waveform.bounds)!
        var level: Float = 0
        assertFaster(than: 0.002, iterations: 500, "waveform push + redraw") {
            level = level > 1 ? 0 : level + 0.07
            waveform.push(level)
            waveform.cacheDisplay(in: waveform.bounds, to: rep)
        }
    }

    /// Read Aloud's level tap runs on every 1024-frame buffer the reader plays.
    func testReaderLevelTap() {
        let buffer = makeBuffer(amplitude: 0.2)
        assertFaster(than: 0.000_5, iterations: 1000, "reader level per 1024-frame buffer") {
            _ = ReaderLevel.level(buffer)
        }
    }

    /// The reader pill's frame, 60 times a second while it reads: the look for now, applied, and what
    /// changes every frame (the bars) drawn. The whole pill drawn is a budget of its own (opening out, a new state).
    func testReaderPillFrame() {
        var state = ReaderState(count: 5, at: 0)
        state.audioStarted(at: 0)
        let pill = ReaderPill(onClose: {}, onBack: {}, onToggle: {}, onNext: {})  // ReadAloud.tick's path
        pill.apply(state.look(at: 1, level: 0.5, progress: 0.4, reduceMotion: false))
        let view = pill.view
        let bars = view.bars.bitmapImageRepForCachingDisplay(in: view.bars.bounds)!
        var time: TimeInterval = 1
        assertFaster(than: 0.001, iterations: 500, "reader pill look + bars per frame") {
            time += 1.0 / 60
            pill.apply(state.look(at: time, level: Float(time.truncatingRemainder(dividingBy: 1)), progress: 0.4, reduceMotion: false))
            view.bars.cacheDisplay(in: view.bars.bounds, to: bars)
        }
        let whole = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        assertFaster(than: 0.004, iterations: 100, "reader pill drawn whole") {
            view.cacheDisplay(in: view.bounds, to: whole)
        }
    }

    /// From hotkey press to the pill on screen.
    func testOverlayShowLatency() {
        let overlay = makeOverlay()
        assertFaster(than: 0.01, iterations: 50, "overlay showListening") {
            overlay.showListening()
        }
    }

    /// Per buffer per mic on the audio queues with Intelligent mic selection (~47 buffers a second
    /// for each of up to ~4 mics): the selector's meter and decision, and keeping a backup's audio
    /// at 16 kHz.
    func testMicSelectionPerBuffer() {
        var selector = MicSelector(mics: 4)
        let buffer = makeBuffer(amplitude: 0.05)
        let keeper = FormatKeeper(format: MicCapture.backupFormat)
        var mic = 0
        assertFaster(than: 0.0005, iterations: 500, "selector + 16 kHz copy for one buffer") {
            selector.add(MicSelector.decibels(of: buffer), mic: mic % 4)
            _ = selector.better(than: 0)
            _ = keeper.conform(buffer)
            mic += 1
        }
    }

    /// 60 times a second while a Bluetooth mic starts and as it goes live (~1.5 s per dictation).
    func testOverlayWarmUpFrame() {
        let overlay = makeOverlay()
        var clock: TimeInterval = 0
        overlay.now = { clock }
        overlay.showListening(micName: "Mike’s Pixel Buds Pro", warmingUp: true)
        let view = overlay.panel!.contentView!
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        assertFaster(than: 0.004, iterations: 60, "one warm-up animation frame") {
            clock += 1.0 / 60
            overlay.tick()
            view.cacheDisplay(in: view.bounds, to: rep)
        }
    }

    /// 60 times a second for the 0.4 s after you stop, as the pill narrows into the processing one.
    func testOverlayNarrowingFrame() {
        let overlay = makeOverlay()
        var clock: TimeInterval = 0
        overlay.now = { clock }
        let view = { overlay.panel!.contentView! }
        assertFaster(than: 0.004, iterations: 60, "one narrowing animation frame") {
            if !overlay.isNarrowing {
                clock = 0
                overlay.showListening(micName: "MacBook Pro Microphone")
                overlay.showProcessing()
            }
            clock += 1.0 / 60
            overlay.tick()
            view().cacheDisplay(in: view().bounds, to: view().bitmapImageRepForCachingDisplay(in: view().bounds)!)
        }
    }

    /// Runs once per dictation; 10k words is far longer than any single dictation.
    func testWordCountLongMixedText() {
        let text = Array(repeating: "Today 我们 shipped the new 设置 page and it works", count: 1_000).joined(separator: " ")
        assertFaster(than: 0.05, "word count of ~10k mixed words") {
            XCTAssertGreaterThan(Insights.wordCount(text), 8_000)
        }
    }

    /// Scores every correction several times per tune (PromptTuner), off the main thread; a long
    /// dictation is ~300 tokens (the distance is O(n·m)).
    func testScoreLongCorrection() {
        let wanted = Array(repeating: "今天我们 shipped the new 设置 page and it works fine", count: 36).joined(separator: " ")
        let got = wanted.replacingOccurrences(of: "shipped", with: "shift").replacingOccurrences(of: "设置", with: "设")
        assertFaster(than: 0.1, iterations: 3, "error rate of a 500-token correction") {
            XCTAssertGreaterThan(PolishScore.errorRate(reference: wanted, hypothesis: got), 0.1)
        }
    }

    /// Shown as soon as a tune finishes; prompts are ~30 lines.
    func testPromptDiffOfLongPrompts() {
        let old = (1...60).map { "- Rule number \($0) about cleanup." }.joined(separator: "\n")
        let new = (1...60).map { $0 % 7 == 0 ? "- Rule number \($0), rewritten." : "- Rule number \($0) about cleanup." }.joined(separator: "\n")
        assertFaster(than: 0.02, iterations: 20, "diff of two 60-line prompts") {
            XCTAssertEqual(PromptDiff.hunks(old: old, new: new).count, 8)
        }
    }

    /// Saved after every dictation and loaded at launch.
    func testHistoryWithFiveThousandEntries() throws {
        let url = makeTempURL(self), defaults = makeDefaults(self)
        let sentence = "This is a fairly typical dictation of about twenty words, the kind people send in chat all day."
        let entries = (0..<5_000).map {
            HistoryEntry(date: Date().addingTimeInterval(Double(-$0 * 60)), text: sentence, duration: 6)
        }
        try JSONFile.write(entries, to: url)

        assertFaster(than: 0.25, "load 5k-entry history") {
            XCTAssertEqual(HistoryStore(fileURL: url, defaults: defaults).entries.count, 5_000)
        }
        let store = HistoryStore(fileURL: url, defaults: defaults)
        assertFaster(than: 0.25, iterations: 5, "add one entry to 5k history (includes save)") {
            store.add(text: sentence, duration: 6)
        }
        // Runs on every keystroke in Corrections, so it must not stall typing.
        let id = store.entries[2_500].id
        var n = 0
        assertFaster(than: 0.004, iterations: 20, "edit a correction in 5k history") {
            n += 1
            store.setCorrection("fixed \(n)", for: id)
        }
    }

    /// Every keystroke in History's search filters the whole list, then pages and groups the first
    /// 50 (HistoryView's own `filtered`, `Pager.slice`, `grouped`). 10,000 dictations: a search that
    /// matches none (every entry scanned to its end), one that matches all, and none typed.
    /// ~17 ms for the first two (about a 60 Hz frame; the filter is as before paging), 0.4 ms for none.
    func testSearchingAndPagingTenThousandHistoryEntries() {
        let sentence = "This is a fairly typical dictation of about twenty words, the kind people send in chat all day."
        let entries = (0..<10_000).map {
            HistoryEntry(date: fixedDate(2026, 11, 1, 9, 0).addingTimeInterval(Double(-$0 * 600)), text: "\(sentence) \($0)", duration: 6)
        }
        for (search, matches) in [("zebra crossing", 0), ("typical", 10_000), ("", 10_000)] {
            var page: [(title: String, items: [HistoryEntry])] = []
            var found: [HistoryEntry] = []
            assertFaster(than: 0.15, iterations: 5, "History search “\(search)”: filter 10k, page and group the first 50") {
                found = HistoryView.filtered(entries, search)
                page = HistoryView.grouped(Pager().slice(found), by: \.date, testDates)
            }
            XCTAssertEqual(found.count, matches)
            XCTAssertEqual(page.map(\.items.count).reduce(0, +), min(matches, Pager.pageSize))
        }
    }

    /// Read 2–4 times per dictation start and on every Settings redraw.
    func testReadingTheAPIKey() {
        let store = FileSecretStore(file: makeTempURL(self, "secrets.json"))
        store.set("sk-test", for: "openRouter")
        assertFaster(than: 0.000_05, iterations: 500, "read the API key") {
            XCTAssertEqual(store.get("openRouter"), "sk-test")
        }
    }

    /// Switching tabs shows a kept page instead of rebuilding it: ~23 ms, including Settings' refresh
    /// as it opens; rebuilding Settings took ~100 ms.
    func testTabSwitch() {
        let selection = TabSelection()
        selection.tab = .settings
        let hosted = host(MainView(selection: selection, services: makeServices(self)),
                          size: NSSize(width: 860, height: 620))
        // Without the accessibility tree HostedView turns on (as when no assistive app is running).
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApplication.shared.accessibilitySetValue(false, forAttribute: enhanced)
        addTeardownBlock { NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced) }
        selection.tab = .history
        hosted.settle()
        assertFaster(than: 0.06, iterations: 10, "tab switch History ⇄ Settings") {
            selection.tab = selection.tab == .settings ? .history : .settings
            spinRunLoop(0.001)
            hosted.hostingView.layoutSubtreeIfNeeded()
            hosted.hostingView.display()
        }
    }

    /// Typing in a correction must not stall: with every page kept mounted (MainView) and a 2k-entry
    /// History, each keystroke's redraw stays well under a frame.
    func testKeystrokeInACorrectionWithEveryPageMounted() {
        let defaults = makeDefaults(self)
        let url = makeTempURL(self)
        let sentence = "This is a fairly typical dictation of about twenty words, the kind people send in chat all day."
        var entries = (0..<2_000).map {
            HistoryEntry(date: Date().addingTimeInterval(Double(-$0 * 60)), text: sentence, duration: 6,
                         transcribeSeconds: 0.4, polishSeconds: 0.3)
        }
        entries[0].correction = sentence
        try? JSONFile.write(entries, to: url)
        let store = HistoryStore(fileURL: url, defaults: defaults)
        let selection = TabSelection()
        selection.tab = .home
        let hosted = host(MainView(selection: selection, services: makeServices(self, history: store)),
                          size: NSSize(width: 860, height: 620))
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApplication.shared.accessibilitySetValue(false, forAttribute: enhanced)
        addTeardownBlock { NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced) }
        for tab in MainTab.allCases { selection.tab = tab; hosted.settle() }  // every page is now kept
        selection.tab = .corrections
        hosted.settle()
        let id = store.entries[0].id
        var n = 0
        assertFaster(than: 0.008, iterations: 20, "keystroke in a correction, every page mounted, 2k history") {
            n += 1
            store.setCorrection("\(sentence) \(n)", for: id)
            spinRunLoop(0.001)
            hosted.hostingView.layoutSubtreeIfNeeded()
            hosted.hostingView.display()
        }
    }

    /// Vocabulary replacement runs twice between stop and paste (before and after polish): it's the
    /// only wait vocabulary adds. A long dictation (~1,500 words, English and Chinese) with 200 terms.
    func testVocabularyApplyOnALongDictation() {
        let added = fixedDate(2026, 11, 1, 9, 0)
        var entries = (0..<190).map { VocabularyEntry(term: "Term\($0)", heardAs: ["turn \($0)", "term number \($0)"], added: added) }
        entries += [VocabularyEntry(term: "Claude", heardAs: ["cloud", "Coloule"], added: added),
                    VocabularyEntry(term: "GeForce Now", heardAs: ["G Four Snow"], added: added),
                    VocabularyEntry(term: "HRV", heardAs: ["而差v"], added: added)]
        entries += (0..<7).map { VocabularyEntry(term: "术语\($0)", heardAs: ["树雨\($0)"], added: added) }
        let vocabulary = Vocabulary(entries)
        let sentence = "so I asked cloud about the G Four Snow setup and turn 42 again, 我的而差v一般 then we moved on. "
        let text = String(repeating: sentence, count: 80)
        var out = ""
        assertFaster(than: 0.03, iterations: 10, "vocabulary apply: 200 terms, a long dictation") {
            out = vocabulary.apply(text).text
        }
        XCTAssertTrue(out.contains("Claude about the GeForce Now setup and Term42 again, 我的HRV一般"))
    }

    /// The idle pass's work (intake for every correction, candidates, the ordinary-word scan of every
    /// uncorrected dictation) runs off the main thread when the app is idle; it still has to stay
    /// cheap as History grows. 2,000 dictations, 100 terms fixed in 200 of them, first pass (backfill).
    /// ~130 ms and ~70 ms (later passes) in a debug build on a quiet Mac; budgets leave room for a busy one,
    /// since it never runs on the paste path.
    func testVocabularyIntakePassOnALargeHistory() {
        let sentence = "so I asked the cloud about the setup again and we moved on to the next thing, 我们明天再说"
        var entries: [HistoryEntry] = []
        for n in 0..<2_000 {
            let fixed = n % 10 == 0, term = (n / 10) % 100
            // Uncorrected ones have the heard words inside longer ones: found by the scan, not whole words.
            var entry = HistoryEntry(date: fixedDate(2026, 11, 1, 9, 0).addingTimeInterval(Double(-n * 60)),
                                     text: "\(sentence) number \(n % 50) \(fixed ? "heard\(term)" : "heard\(n % 100)s") here", duration: 6)
            if fixed { entry.correction = "\(sentence) number \(n % 50) Term\(term) here" }
            entries.append(entry)
        }
        var support: [VocabularyCandidate] = []
        assertFaster(than: 0.5, iterations: 3, "vocabulary intake pass: 2k history, 100 terms") {
            support = VocabularyIntake.work(entries).support
        }
        XCTAssertEqual(support.count, 100)
        // Every later pass: intake is already there, so only the counting and the scan.
        let intakes = VocabularyIntake.work(entries).intakes
        for i in entries.indices { if let intake = intakes[entries[i].id] { entries[i].intake = intake } }
        assertFaster(than: 0.25, iterations: 3, "vocabulary intake pass, intake already worked out: 2k history, 100 terms") {
            XCTAssertTrue(VocabularyIntake.work(entries).intakes.isEmpty)
        }
    }

    /// Every key you press goes through the event tap, which holds it until it returns: with no edit
    /// watch on, the watcher's part is one nil check.
    func testTheKeyPathWithNoWatch() {
        let hotkeys = HotkeyManager(hotkey: .fn, mode: .hold, mouseButton: .off)
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 0x00, keyDown: true)!  // "a", never posted
        withExtendedLifetime(event) {
            assertFaster(than: 0.000_005, iterations: 20_000, "key path, no edit watch") {
                _ = hotkeys.handleTap(type: .keyDown, event: event)
            }
        }
    }

    /// With a watch on, each key is an in-memory update before the app gets it: readback mode (the
    /// pause timer and the key model), keystroke mode (the key model and the input-source check).
    func testTheKeyPathWithAWatch() throws {
        let hotkeys = HotkeyManager(hotkey: .fn, mode: .hold, mouseButton: .off)
        let services = makeServices(self)
        services.settings.learnFromEdits = true
        let desk = FakeEditDesk()
        desk.attach(services.editWatcher)
        services.editWatcher.listen = { handler in hotkeys.onKey = handler.map { h in { h(EditKey(event: $0)) } } }
        let text = String(repeating: "I use cloud code every day. ", count: 20)
        let id = try XCTUnwrap(services.history.add(text: text, duration: 1))
        desk.show("Hi " + text)
        services.editWatcher.arm(spot: FakeDesk.slack, pasted: " " + text, text: text, entry: id)
        desk.clock.advance(EditWatcher.probeDelay)
        let left = CGEvent(keyboardEventSource: nil, virtualKey: 0x7B, keyDown: true)!
        let right = CGEvent(keyboardEventSource: nil, virtualKey: 0x7C, keyDown: true)!
        withExtendedLifetime([left, right]) {
            assertFaster(than: 0.000_03, iterations: 5_000, "key path, readback watch: two keys") {
                _ = hotkeys.handleTap(type: .keyDown, event: left)
                _ = hotkeys.handleTap(type: .keyDown, event: right)
            }
        }
        XCTAssertTrue(services.editWatcher.isWatching)
        assertFaster(than: 0.000_02, iterations: 2_000, "input source check (keystroke mode, per key)") {
            _ = EditWatcher.inputMethodActive()
        }
    }

    /// Return in readback mode: the last read (instant here) is compared with the one before, a whole
    /// 50k-character box, after the Return has gone on (`toMain`); this bounds that work.
    func testReturnInABigBox() throws {
        let services = makeServices(self)
        services.settings.learnFromEdits = true
        let desk = FakeEditDesk()
        desk.attach(services.editWatcher)
        let before = String(repeating: "Earlier text in a long document. ", count: 1_500)
        let text = String(repeating: "I use cloud code every day. ", count: 36)
        let id = try XCTUnwrap(services.history.add(text: text, duration: 1))
        assertFaster(than: 0.05, iterations: 20, "edit watch: arm, a key and Return in a 50k-character box") {
            desk.show(before + " " + text)
            services.editWatcher.arm(spot: FakeDesk.slack, pasted: " " + text, text: text, entry: id)
            desk.clock.advance(EditWatcher.probeDelay)
            desk.type("x")
            desk.show(before + " " + text.replacingOccurrences(of: "cloud", with: "Claude"))
            desk.press([.returnKey])
        }
    }

    /// Keystroke mode applies each key to the pasted text in memory.
    func testTypedEditPerKey() {
        let text = String(repeating: "I use cloud code every day. ", count: 40)
        var edit = TypedEdit(pasted: text)
        for _ in 0..<500 { _ = edit.apply(.left) }
        assertFaster(than: 0.000_02, iterations: 5_000, "TypedEdit: two keys, 1,100-character paste") {
            _ = edit.apply(.text("x"))
            _ = edit.apply(.backspace)
        }
    }

    /// Also report XCTest's own metrics (visible in the test log; no pass/fail outside Xcode).
    func testMicLevelMetrics() {
        let buffer = makeBuffer(amplitude: 0.2)
        measure(metrics: [XCTClockMetric(), XCTCPUMetric()]) {
            for _ in 0..<1_000 { _ = MicCapture.level(of: buffer) }
        }
    }
}
