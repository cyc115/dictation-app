import AppKit
import SwiftUI
import XCTest
@testable import DictationKit

final class HistoryUITests: XCTestCase {
    private func makeStore() -> HistoryStore {
        let store = makeHistory(self)
        store.add(text: "Hello from the history page.", duration: 2)
        store.add(text: "还有一个问题，中英文混用 works too.", duration: 3)
        return store
    }

    func testRowsListedAndCopyWritesTranscript() {
        let pasteboard = makePasteboard(self)
        HistoryRow.pasteboard = pasteboard
        addTeardownBlock { HistoryRow.pasteboard = .general }

        let store = makeStore()
        let hosted = host(HistoryView(store: store), size: NSSize(width: 760, height: 560))

        let copyButtons = hosted.elements(id: "history.copy")
        XCTAssertEqual(copyButtons.count, 2, "one copy button per entry")
        XCTAssertTrue(copyButtons.first.map(hosted.click) ?? false)
        let copied = pasteboard.string(forType: .string)
        XCTAssertTrue(store.entries.map(\.text).contains(copied ?? ""), "copied: \(copied ?? "nil")")
    }

    func testEmptyStateWhenNoHistory() {
        let store = makeHistory(self)
        let hosted = host(HistoryView(store: store), size: NSSize(width: 760, height: 400))
        XCTAssertTrue(hosted.elements(id: "history.copy").isEmpty)
        XCTAssertEqual(hosted.element(id: "history.empty").flatMap { $0.label ?? $0.value }?.hasPrefix("No dictations yet"), true)
    }

    func testEmptyStateSaysWhereToTurnHistoryBackOn() {
        let store = makeHistory(self)
        store.retention = .off
        let hosted = host(HistoryView(store: store), size: NSSize(width: 760, height: 400))
        XCTAssertEqual(hosted.element(id: "history.empty").flatMap { $0.label ?? $0.value }?.contains("Settings"), true)
    }

    /// 120 dictations, newest first, "Book the flight 001", "Call the dentist 002", …: half match "flight".
    private func makeLongStore() -> HistoryStore {
        let url = makeTempURL(self)
        let entries = (1...120).map { n in
            HistoryEntry(date: fixedDate(2026, 1, 6, 9, 0).addingTimeInterval(Double(-n * 600)),
                         text: (n % 2 == 1 ? "Book the flight " : "Call the dentist ") + String(format: "%03d", n), duration: 1)
        }
        JSONFile.save(entries, to: url)
        return HistoryStore(fileURL: url, defaults: makeDefaults(self))
    }

    private func label(_ hosted: HostedView<some View>) -> String? {
        hosted.element(id: "history.page.label").flatMap { $0.label ?? $0.value }
    }

    /// 50 a page; the bar counts the rows and steps through them.
    func testLongHistoryIsPaged() throws {
        let store = makeLongStore()
        let hosted = host(HistoryView(store: store), size: NSSize(width: 760, height: 560))
        XCTAssertEqual(label(hosted), "1–50 of 120")
        XCTAssertEqual(hosted.element(id: "history.page.prev")?.isEnabled, false, "nothing before the first page")
        XCTAssertTrue(hosted.allText.contains("Book the flight 001"))

        hosted.click(try XCTUnwrap(hosted.element(id: "history.page.next")))
        XCTAssertEqual(label(hosted), "51–100 of 120")
        XCTAssertTrue(hosted.allText.contains("Book the flight 051"), "page 2 starts at row 51")
        XCTAssertFalse(hosted.allText.contains("Book the flight 001"))

        hosted.click(try XCTUnwrap(hosted.element(id: "history.page.next")))
        XCTAssertEqual(label(hosted), "101–120 of 120")
        XCTAssertEqual(hosted.element(id: "history.page.next")?.isEnabled, false, "nothing after the last page")
        hosted.click(try XCTUnwrap(hosted.element(id: "history.page.prev")))
        XCTAssertEqual(label(hosted), "51–100 of 120")
    }

    /// A new search goes back to page 1, and the bar counts the matches.
    func testSearchGoesBackToTheFirstPage() throws {
        let store = makeLongStore()
        let search = SearchText()
        let hosted = host(SearchedHistory(store: store, search: search), size: NSSize(width: 760, height: 560))
        hosted.click(try XCTUnwrap(hosted.element(id: "history.page.next")))
        XCTAssertEqual(label(hosted), "51–100 of 120")

        search.text = "flight"
        hosted.settle()
        XCTAssertEqual(label(hosted), "1–50 of 60", "searches the whole list, not the page in front")
        XCTAssertTrue(hosted.allText.contains("Book the flight 001"))
        XCTAssertFalse(hosted.allText.contains("dentist"))

        search.text = "dentist 120"
        hosted.settle()
        XCTAssertNil(hosted.element(id: "history.page.label"), "one page of matches: no bar")
        XCTAssertEqual(hosted.elements(id: "history.row").count, 1)
    }

    /// Deletes past the page show the last page there is; down to 50, the bar goes.
    func testDeletesClampThePageAndHideTheBar() throws {
        let store = makeLongStore()
        let hosted = host(HistoryView(store: store), size: NSSize(width: 760, height: 560))
        hosted.click(try XCTUnwrap(hosted.element(id: "history.page.next")))
        hosted.click(try XCTUnwrap(hosted.element(id: "history.page.next")))
        XCTAssertEqual(label(hosted), "101–120 of 120")

        for entry in store.entries.suffix(60) { store.delete(entry) }
        hosted.settle()
        XCTAssertEqual(label(hosted), "51–60 of 60")

        for entry in store.entries.suffix(10) { store.delete(entry) }
        hosted.settle()
        XCTAssertNil(hosted.element(id: "history.page.label"))
        XCTAssertTrue(hosted.allText.contains("Book the flight 001"))
    }

    func testNewDictationAppearsLive() {
        let store = makeStore()
        let hosted = host(HistoryView(store: store), size: NSSize(width: 760, height: 560))
        store.add(text: "Just dictated.", duration: 1)
        hosted.settle()
        XCTAssertEqual(hosted.elements(id: "history.copy").count, 3)
    }
}

final class CorrectionsUITests: XCTestCase {
    func testPencilMakesACorrectionAndOpensIt() {
        let store = makeHistory(self)
        store.add(text: "Can you install Cloud Code?", duration: 2)
        var opened: UUID?
        let hosted = host(HistoryView(store: store, onCorrect: { opened = $0 }), size: NSSize(width: 760, height: 400))
        let pencil = hosted.element(id: "history.correct")
        XCTAssertEqual(pencil?.label, "Correct this dictation")
        XCTAssertTrue(pencil.map(hosted.click) ?? false)
        XCTAssertEqual(opened, store.entries[0].id)
        XCTAssertEqual(store.corrections.first?.correction, "Can you install Cloud Code?", "starts as what the app wrote")
        XCTAssertEqual(hosted.element(id: "history.correct")?.label, "Open correction")

        hosted.click(hosted.element(id: "history.correct")!)
        XCTAssertEqual(store.corrections.count, 1, "opening it again doesn't make another")
    }

    /// A captured edit waits above the corrections: Accept makes it one (with a "captured" badge),
    /// Dismiss drops it.
    func testWaitingForYouAcceptAndDismiss() throws {
        let store = makeHistory(self)
        for text in ["I use cloud code.", "Send it to Jon."] {
            let id = try XCTUnwrap(store.add(text: text, duration: 1))
            store.setCapture(Capture(edited: text.replacingOccurrences(of: "cloud code", with: "Claude Code")
                .replacingOccurrences(of: "Jon", with: "John"), mode: .readback, app: "Slack"), for: id)
        }
        let hosted = host(CorrectionsView(store: store), size: NSSize(width: 760, height: 560))
        XCTAssertNil(hosted.element(id: "corrections.empty"), "a waiting edit is something to show")
        XCTAssertEqual(hosted.elements(id: "corrections.waitingCard").count, 2)
        XCTAssertTrue(hosted.allText.contains("Waiting for you"), hosted.allText)
        XCTAssertEqual(hosted.elements(id: "corrections.card").count, 0)

        hosted.click(try XCTUnwrap(hosted.elements(id: "corrections.accept").first))
        hosted.settle()
        XCTAssertEqual(store.corrections.map(\.correction), ["Send it to John."], "the newest: accepted")
        XCTAssertEqual(hosted.elements(id: "corrections.waitingCard").count, 1)
        XCTAssertEqual(hosted.elements(id: "corrections.card").count, 1)
        XCTAssertNotNil(hosted.element(id: "corrections.captured"))

        hosted.click(try XCTUnwrap(hosted.element(id: "corrections.dismiss")))
        hosted.settle()
        XCTAssertNil(hosted.element(id: "corrections.waiting"))
        XCTAssertEqual(store.entries.last?.capture?.state, .dismissed)
        XCTAssertEqual(store.corrections.count, 1)
    }

    /// Opened from History's pencil, a waiting edit stays a waiting card (no editor started from what
    /// the app wrote).
    func testAWaitingEditOpenedFromHistoryStaysWaiting() throws {
        let services = makeServices(self)
        let store = services.history
        let id = try XCTUnwrap(store.add(text: "I use cloud.", duration: 1))
        store.setCapture(Capture(edited: "I use Claude.", mode: .keystrokes, app: "Notes"), for: id)
        let selection = TabSelection()
        let hosted = host(MainView(selection: selection, services: services), size: NSSize(width: 860, height: 620))
        selection.editing = id  // as History's pencil does
        selection.tab = .corrections
        hosted.settle()
        XCTAssertNotNil(hosted.element(id: "corrections.waitingCard"))
        XCTAssertNil(hosted.element(id: "corrections.card"))
        XCTAssertNil(store.entries[0].correction)
    }

    /// 150 corrections, "Fixed 001" newest; `waiting` of them (the oldest) captured edits instead.
    private func makeCorrections(_ count: Int = 150, waiting: Int = 0) -> URL {
        let url = makeTempURL(self)
        let entries = (1...count).map { (n: Int) -> HistoryEntry in
            var entry = HistoryEntry(date: fixedDate(2026, 1, 6, 9, 0).addingTimeInterval(TimeInterval(-n * 600)),
                                     text: "Dictation " + String(format: "%03d", n), duration: 1)
            if n > count - waiting {
                entry.capture = Capture(edited: "Edited " + String(format: "%03d", n), mode: .readback, app: "Notes")
            } else {
                entry.correction = "Fixed " + String(format: "%03d", n)
            }
            return entry
        }
        JSONFile.save(entries, to: url)
        return url
    }

    /// History's pencil on a dictation whose correction is on page 3 opens page 3, at that card.
    func testEditingOpensThePageItIsOn() throws {
        let store = HistoryStore(fileURL: makeCorrections(), defaults: makeDefaults(self))
        let services = makeServices(self, history: store)
        let selection = TabSelection()
        let hosted = host(MainView(selection: selection, services: services), size: NSSize(width: 860, height: 620))
        let target = try XCTUnwrap(store.entries.first { $0.text == "Dictation 120" })
        selection.editing = target.id  // as History's pencil does
        selection.tab = .corrections
        hosted.settle()
        XCTAssertEqual(hosted.element(id: "corrections.page.label").flatMap { $0.label ?? $0.value }, "101–150 of 150")
        XCTAssertTrue(hosted.elements(id: "corrections.wanted").contains { $0.value == "Fixed 120" }, "scrolled to its card")
        XCTAssertFalse(hosted.allText.contains("Fixed 001"))
        XCTAssertEqual((hosted.window.firstResponder as? NSTextView)?.string, "Fixed 120", "the cursor in its editor")
    }

    /// A new search goes back to the first page of corrections.
    func testCorrectionsSearchGoesBackToTheFirstPage() throws {
        let store = HistoryStore(fileURL: makeCorrections(), defaults: makeDefaults(self))
        let search = SearchText()
        let hosted = host(SearchedCorrections(store: store, search: search), size: NSSize(width: 760, height: 560))
        let label = { hosted.element(id: "corrections.page.label").flatMap { $0.label ?? $0.value } }
        hosted.click(try XCTUnwrap(hosted.element(id: "corrections.page.next")))
        XCTAssertEqual(label(), "51–100 of 150")
        search.text = "Fixed 1"  // Fixed 100 to Fixed 150
        hosted.settle()
        XCTAssertEqual(label(), "1–50 of 51")
    }

    /// The Waiting group isn't paged: 50 cards, then "and N more"; the count says all of them.
    func testWaitingGroupShowsFiftyAndSaysHowManyMore() throws {
        let store = HistoryStore(fileURL: makeCorrections(60, waiting: 55), defaults: makeDefaults(self))
        let hosted = host(CorrectionsView(store: store), size: NSSize(width: 760, height: 560))
        XCTAssertEqual(hosted.elements(id: "corrections.waitingCard").count, 50)
        XCTAssertEqual(hosted.element(id: "corrections.waiting.more").flatMap { $0.label ?? $0.value }, "and 5 more")
        XCTAssertNil(hosted.element(id: "corrections.page.label"), "5 corrections: one page")

        let last = try XCTUnwrap(store.entries.last)
        XCTAssertEqual(WaitingGroup.shown(store.entries.filter(\.isWaiting), opened: last.id).last?.id, last.id,
                       "one opened from History shows even past the first 50")
    }

    /// The pencil on a dictation whose edit is waiting opens it as it is, instead of starting over
    /// from what the app wrote.
    func testThePencilOnAWaitingEditOpensIt() throws {
        let store = makeHistory(self)
        let id = try XCTUnwrap(store.add(text: "I use cloud.", duration: 1))
        store.setCapture(Capture(edited: "I use Claude.", mode: .keystrokes, app: "Notes"), for: id)
        var opened: UUID?
        let hosted = host(HistoryView(store: store, onCorrect: { opened = $0 }), size: NSSize(width: 760, height: 400))
        hosted.click(try XCTUnwrap(hosted.element(id: "history.correct")))
        XCTAssertEqual(opened, id)
        XCTAssertNil(store.entries[0].correction)
        XCTAssertTrue(store.entries[0].isWaiting)
    }

    func testCardsShowBothSidesAndTypingSaves() throws {
        let store = makeHistory(self)
        store.add(text: "Can you install Cloud Code?", duration: 2, raw: "can you install cloud code", setup: "cloud-flash", prompt: "v3")
        store.add(text: "Not corrected.", duration: 1)
        let id = store.entries[1].id
        store.setCorrection("Can you install Claude Code?", for: id)
        let hosted = host(CorrectionsView(store: store, editing: id), size: NSSize(width: 760, height: 480))

        XCTAssertEqual(hosted.elements(id: "corrections.card").count, 1, "only corrected dictations")
        XCTAssertTrue(hosted.allText.contains("Cloud Flash · prompt v3"), hosted.allText)
        XCTAssertTrue(hosted.allText.contains("Before polish"))
        let editor = try XCTUnwrap(hosted.element(id: "corrections.wanted"))
        hosted.click(editor)
        let field = try XCTUnwrap(hosted.window.firstResponder as? NSTextView, "the editor has the cursor")
        field.moveToEndOfDocument(nil)
        field.insertText(" Thanks.", replacementRange: field.selectedRange())
        hosted.settle()
        XCTAssertEqual(store.corrections.first?.correction, "Can you install Claude Code? Thanks.")

        hosted.click(try XCTUnwrap(hosted.element(id: "corrections.delete")))
        hosted.window.makeFirstResponder(nil)
        hosted.settle()
        XCTAssertTrue(store.corrections.isEmpty)
        XCTAssertNotNil(hosted.element(id: "corrections.empty"))
    }

    func testChangedWordsAreFound() {
        func changed(_ old: String, _ new: String) -> [String] { WordDiff.changed(from: old, to: new).map { String(old[$0]) } }
        XCTAssertEqual(changed("Can you install Cloud Code?", "Can you install Claude Code?"), ["Cloud"])
        XCTAssertEqual(changed("No, I. So I want the app.", "I want the app."), ["No,", "I.", "So"])
        XCTAssertEqual(changed("那你让我看干什么？", "那你想让我看什么？"), ["干"])
        XCTAssertEqual(changed("Same text.", "Same text."), [])
    }

    func testPencilPrefillsACloudPolishOfWhatYouSaid() {
        let store = makeHistory(self)
        store.add(text: "Can you install Cloud Code?", duration: 2, raw: "can you install cloud code", setup: "cloud-flash", prompt: "v3")
        let log = EventLog()
        let polish = FakePolish(delay: 0.5, output: "Can you install Claude Code?", log: log)
        let suggester = CorrectionSuggester { polish }
        let hosted = host(HistoryView(store: store, suggester: suggester), size: NSSize(width: 760, height: 400))
        hosted.click(hosted.element(id: "history.correct")!)
        XCTAssertEqual(store.entries[0].correction, "Can you install Cloud Code?", "the app's text until the model answers")
        XCTAssertEqual(suggester.pending, [store.entries[0].id])
        waitUntil { suggester.pending.isEmpty }
        XCTAssertEqual(store.entries[0].correction, "Can you install Claude Code?")
        XCTAssertEqual(store.entries[0].text, "Can you install Cloud Code?", "left side is still what the app wrote")

        hosted.click(hosted.element(id: "history.correct")!)
        spinRunLoop(0.1)
        XCTAssertEqual(log.events.filter { $0 == "polish" }.count, 1, "opening an existing correction doesn't ask again")
    }

    func testSuggestionUsesTheChosenSetupsPrompt() throws {
        let model = try XCTUnwrap(CorrectionSuggester.backend(apiKey: "k", setup: otherCloudSetup, vocabulary: .none) as? OpenRouterPolish)
        XCTAssertEqual(model.model, "openai/gpt-6.1-sol-pro", "the default model")
        XCTAssertEqual(model.instructions, otherCloudSetup.promptText)
        XCTAssertEqual(model.wrap, otherCloudSetup.wrap)
        XCTAssertNil(CorrectionSuggester.backend(apiKey: "", setup: .cloudFlash, vocabulary: .none), "no key, no suggestion")
    }

    /// The suggestion follows polish: on a setup that polishes on this Mac there's none, even with a
    /// key (and even with cloud speech); a cloud setup gets one.
    func testNoSuggestionOnASetupThatPolishesOnThisMac() throws {
        XCTAssertNil(CorrectionSuggester.backend(apiKey: "k", setup: .onDevice, vocabulary: .none))
        let cloudSpeechApplePolish = try JSONDecoder().decode(DictationSetup.self, from: Data(
            #"{"id": "a", "title": "A", "speech": "openrouter:qwen/qwen3-asr-1.7b", "polish": "apple", "prompt": "v3"}"#.utf8))
        XCTAssertNil(CorrectionSuggester.backend(apiKey: "k", setup: cloudSpeechApplePolish, vocabulary: .none), "polish decides, not speech")
        XCTAssertNotNil(CorrectionSuggester.backend(apiKey: "k", setup: .cloudFlash, vocabulary: .none))
    }

    /// The pencil on the On-device setup, with a key saved: the correction starts as the app wrote it,
    /// no cloud polish is even made, and Corrections shows no suggestion state. The same wiring on a
    /// cloud setup does ask (so the check below can fail).
    func testThePencilSendsNothingOnTheOnDeviceSetup() throws {
        var made = 0
        let settings = makeSettings(self)
        settings.setOpenRouterKey("sk-test")
        settings.setup = .onDevice
        let services = makeServices(self, settings: settings, suggestionCloud: { _, _, _, _ in
            made += 1
            return FakePolish(delay: 0.1, output: "Can you install Claude Code?")
        })
        services.history.add(text: "Can you install Cloud Code?", duration: 2, raw: "can you install cloud code", setup: "on-device", prompt: "v3")
        let hosted = host(HistoryView(store: services.history, suggester: services.suggester), size: NSSize(width: 760, height: 400))
        hosted.click(try XCTUnwrap(hosted.element(id: "history.correct")))
        spinRunLoop(0.3)
        XCTAssertEqual(made, 0, "nothing sent on a setup that polishes on this Mac")
        XCTAssertTrue(services.suggester.pending.isEmpty)
        XCTAssertNil(services.suggester.failed[services.history.entries[0].id])
        XCTAssertEqual(services.history.entries[0].correction, "Can you install Cloud Code?", "as the app wrote it")
        let corrections = host(CorrectionsView(store: services.history, suggester: services.suggester), size: NSSize(width: 760, height: 600))
        XCTAssertNil(corrections.element(id: "corrections.suggesting"))
        XCTAssertNil(corrections.element(id: "corrections.suggestionError"))

        settings.setup = .cloudFlash
        services.suggester.suggest(for: services.history.entries[0], in: services.history)
        waitUntil { services.suggester.pending.isEmpty }
        XCTAssertEqual(made, 1, "the same wiring on a cloud setup asks")
    }

    func testSuggestionModelIsASettingWithThinkingOff() throws {
        let settings = makeServices(self).settings
        XCTAssertEqual(settings.correctionModel, "openai/gpt-6.1-sol-pro", "the default")
        func backend(_ model: String) throws -> OpenRouterPolish {
            try XCTUnwrap(CorrectionSuggester.backend(apiKey: "k", setup: otherCloudSetup, model: model, vocabulary: .none) as? OpenRouterPolish)
        }
        XCTAssertEqual(try backend(" anthropic/claude-haiku-5.5 ").model, "anthropic/claude-haiku-5.5", "trimmed")
        XCTAssertEqual(try backend("  ").model, "openai/gpt-6.1-sol-pro", "blank is the default")
        XCTAssertEqual(try backend("qwen/qwen3.8-27b@Cerebras").provider, "Cerebras")
        // Every model is asked with thinking off, or at the lowest effort when it can't be turned off.
        let expected: [(String, [String: Any])] = [("anthropic/claude-haiku-5.5", ["enabled": false]), ("openai/gpt-6.1-sol-pro", ["effort": "minimal"])]
        for (model, reasoning) in expected {
            let polish = try backend(model)
            let request = OpenRouterPolish.request(model: polish.model, apiKey: "k", text: "t", instructions: "i")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["reasoning"] as? NSDictionary, reasoning as NSDictionary, model)
        }
        XCTAssertTrue(settings.entries.contains { $0.name == "correctionModel" }, "on the settings command line")
    }

    /// A model the app doesn't know has to think still works: the refusal is answered at minimal effort.
    func testAModelThatRefusesReasoningOffIsAskedAgainAtMinimalEffort() async throws {
        StubURLProtocol.respond = { request in
            let reasoning = StubURLProtocol.body(request)?["reasoning"] as? [String: Any]
            return reasoning?["enabled"] != nil
                ? .success((400, #"{"error":{"message":"Reasoning is mandatory for this endpoint and cannot be disabled."}}"#))
                : .success((200, #"{"choices":[{"message":{"content":"Claude Code"}}]}"#))
        }
        let polish = OpenRouterPolish(model: "acme/thinker-1", apiKey: "k", session: StubURLProtocol.session())
        let text = try await polish.polish("cloud code")
        XCTAssertEqual(text, "Claude Code")
        XCTAssertEqual(StubURLProtocol.sent.compactMap(StubURLProtocol.body).map { $0["reasoning"] as? NSDictionary },
                       [["enabled": false] as NSDictionary, ["effort": "minimal"] as NSDictionary], "off first, then minimal")
    }

    /// An `auto` capture an earlier build saved shows among your corrections with the "captured"
    /// badge, and its trash button takes it back out (dismissed, no longer training Learn).
    func testAnAutoCaptureFromAnEarlierBuildShowsAndCanBeTakenOut() throws {
        let url = makeTempURL(self)
        var entry = HistoryEntry(date: Date(), text: "ask cloud", duration: 1)
        entry.correction = "ask Claude"
        entry.capture = Capture(edited: "ask Claude", mode: .readback, app: "Slack", state: .auto)
        try JSONFile.write([entry], to: url)
        let store = HistoryStore(fileURL: url, defaults: makeDefaults(self))
        let hosted = host(CorrectionsView(store: store), size: NSSize(width: 760, height: 480))
        XCTAssertEqual(hosted.elements(id: "corrections.card").count, 1)
        XCTAssertNotNil(hosted.element(id: "corrections.captured"))
        XCTAssertNil(hosted.element(id: "corrections.waitingCard"), "not waiting: it already trains")
        hosted.click(try XCTUnwrap(hosted.element(id: "corrections.delete")))
        hosted.settle()
        XCTAssertEqual(store.entries[0].capture?.state, .dismissed)
        XCTAssertNil(store.entries[0].correction)
        XCTAssertTrue(store.corrections.isEmpty)
    }

    func testSuggestionDoesNotOverwriteWhatYouTyped() {
        let store = makeHistory(self)
        store.add(text: "Cloud Code", duration: 1)
        let suggester = CorrectionSuggester { FakePolish(delay: 0.2, output: "Claude Code") }
        store.setCorrection("Cloud Code", for: store.entries[0].id)
        suggester.suggest(for: store.entries[0], in: store)
        store.setCorrection("Claude Code, the CLI", for: store.entries[0].id)
        waitUntil { suggester.pending.isEmpty }
        XCTAssertEqual(store.entries[0].correction, "Claude Code, the CLI")
    }

    func testSuggestionFailureKeepsTheAppsTextAndSaysWhy() {
        let store = makeHistory(self)
        store.add(text: "Cloud Code", duration: 1)
        let suggester = CorrectionSuggester { FakePolish(error: .failed("No credits.")) }
        store.setCorrection("Cloud Code", for: store.entries[0].id)
        suggester.suggest(for: store.entries[0], in: store)
        waitUntil { suggester.pending.isEmpty }
        XCTAssertEqual(store.entries[0].correction, "Cloud Code")
        XCTAssertEqual(suggester.failed[store.entries[0].id], "No credits.")

        let noKey = CorrectionSuggester { nil }
        noKey.suggest(for: store.entries[0], in: store)
        XCTAssertTrue(noKey.pending.isEmpty, "no API key: nothing asked")
    }

    func testClearAllSaysCorrectionsGoToo() {
        XCTAssertEqual(HistoryView.clearTitle(corrections: 0), "Delete all dictation history?")
        XCTAssertEqual(HistoryView.clearTitle(corrections: 1), "Delete all dictation history, including 1 correction?")
        XCTAssertEqual(HistoryView.clearTitle(corrections: 3), "Delete all dictation history, including 3 corrections?")
    }
}

final class InsightsUITests: XCTestCase {
    func testCardsShowFormattedTotals() {
        let insights = Insights(defaults: makeDefaults(self))
        // 19,400 words over 3h31m.
        insights.record(text: Array(repeating: "w", count: 19_400).joined(separator: " "), duration: 3 * 3600 + 31 * 60)
        let hosted = host(InsightsView(insights: insights), size: NSSize(width: 600, height: 260))

        func text(_ caption: String) -> String { hosted.element(id: "insights." + caption)?.text ?? "<missing>" }
        XCTAssertTrue(text("Words dictated").contains("19.4K"), text("Words dictated"))
        XCTAssertTrue(text("Total dictation time").contains("3") && text("Total dictation time").contains("31"),
                      text("Total dictation time"))
        XCTAssertTrue(text("Average dictation speed").contains("\(insights.wordsPerMinute)"),
                      text("Average dictation speed"))
        XCTAssertTrue(text("Time saved").contains("hr"), text("Time saved"))
    }
}

/// The toolbar's search text, changed by a test while the page stays up (as MainView's field does).
final class SearchText: ObservableObject {
    @Published var text = ""
}

private struct SearchedHistory: View {
    let store: HistoryStore
    @ObservedObject var search: SearchText
    var body: some View { HistoryView(store: store, search: search.text) }
}

private struct SearchedCorrections: View {
    let store: HistoryStore
    @ObservedObject var search: SearchText
    var body: some View { CorrectionsView(store: store, search: search.text) }
}
