import AppKit
import XCTest
@testable import DictationKit

/// Reading the front app's selection, with a fake Accessibility answer, a fake ⌘C and a private
/// clipboard: never the user's apps or clipboard. The real apps are Fable's pass on the installed build.
final class SelectionReaderTests: XCTestCase {
    private func reader(_ pasteboard: NSPasteboard, _ lines: CloudLogTests.Lines, ax: String? = nil,
                        copy: ((NSPasteboard) -> Void)? = nil) -> (SelectionReader, () -> Int) {
        var presses = 0
        var reader = SelectionReader(pasteboard: pasteboard, log: lines.log)
        reader.isTrusted = { true }
        reader.accessibilitySelection = { ax }
        reader.pressCopy = { presses += 1; copy?(pasteboard) }
        reader.wait = 0.1
        return (reader, { presses })
    }

    @MainActor
    func testTheFocusedElementsSelectionIsReadWithoutCopying() async {
        let lines = CloudLogTests.Lines()
        let (reader, presses) = reader(makePasteboard(self), lines, ax: "Secret words to read.")
        let outcome = await reader.read()
        XCTAssertEqual(outcome, .text("Secret words to read."))
        XCTAssertEqual(presses(), 0)
        XCTAssertEqual(lines.at(.info), ["selection: AX, 21 chars"])
        XCTAssertFalse(lines.all.contains { $0.text.contains("Secret") }, "never the text")
    }

    @MainActor
    func testWithoutOneItCopiesAndPutsTheClipboardBack() async throws {
        let lines = CloudLogTests.Lines()
        let pasteboard = makePasteboard(self)
        let item = NSPasteboardItem()
        item.setString("what you had copied", forType: .string)
        item.setData(Data([1, 2, 3]), forType: NSPasteboard.PasteboardType("com.example.private"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let (reader, presses) = reader(pasteboard, lines, ax: "") { board in
            // The app copies a moment later, as a real one does.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                board.clearContents()
                board.setString("The selected paragraph.", forType: .string)
            }
        }
        let outcome = await reader.read()
        XCTAssertEqual(outcome, .text("The selected paragraph."))
        XCTAssertEqual(presses(), 1)
        XCTAssertEqual(pasteboard.string(forType: .string), "what you had copied")
        XCTAssertEqual(pasteboard.pasteboardItems?.first?.data(forType: NSPasteboard.PasteboardType("com.example.private")), Data([1, 2, 3]))
        XCTAssertEqual(lines.at(.info), ["selection: ⌘C, 23 chars"])
    }

    @MainActor
    func testNothingCopiedInTimeIsNothingSelectedAndTheClipboardIsUntouched() async {
        let lines = CloudLogTests.Lines()
        let pasteboard = makePasteboard(self)
        pasteboard.clearContents()
        pasteboard.setString("kept", forType: .string)
        let count = pasteboard.changeCount
        let (reader, _) = reader(pasteboard, lines)
        let started = Date()
        let outcome = await reader.read()
        XCTAssertEqual(outcome, .empty)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        XCTAssertEqual(pasteboard.changeCount, count)
        XCTAssertEqual(pasteboard.string(forType: .string), "kept")
        XCTAssertEqual(lines.at(.notice), ["selection: none (⌘C copied nothing in 0.10 s)"])
    }

    /// A slow app copies after the wait: the clipboard is still put back.
    @MainActor
    func testACopyThatLandsLateStillHasTheClipboardPutBack() async throws {
        let lines = CloudLogTests.Lines()
        let pasteboard = makePasteboard(self)
        pasteboard.clearContents()
        pasteboard.setString("kept", forType: .string)
        var (reader, _) = reader(pasteboard, lines) { board in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                board.clearContents()
                board.setString("too late", forType: .string)
            }
        }
        reader.lateCopy = 0.4
        let outcome = await reader.read()
        XCTAssertEqual(outcome, .empty)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(pasteboard.string(forType: .string), "kept")
    }

    @MainActor
    func testBlankIsNothingSelected() async {
        let lines = CloudLogTests.Lines()
        let pasteboard = makePasteboard(self)
        let (reader, _) = reader(pasteboard, lines, ax: "  \n ") { board in
            board.clearContents()
            board.setString(" \n\t", forType: .string)
        }
        let outcome = await reader.read()
        XCTAssertEqual(outcome, .empty)
    }

    @MainActor
    func testWithoutAccessibilityNothingIsPressed() async {
        let lines = CloudLogTests.Lines()
        var (reader, presses) = reader(makePasteboard(self), lines, ax: "text")
        reader.isTrusted = { false }
        let outcome = await reader.read()
        XCTAssertEqual(outcome, .noAccessibility)
        XCTAssertEqual(presses(), 0)
    }

    @MainActor
    func testAHugeSelectionIsCutAtAParagraphAndLogged() async {
        let lines = CloudLogTests.Lines()
        let paragraph = String(repeating: "Word word word. ", count: 60) + "\n"  // 961 chars
        let huge = String(repeating: paragraph, count: 30)
        let (reader, _) = reader(makePasteboard(self), lines, ax: huge)
        guard case .text(let kept) = await reader.read() else { return XCTFail() }
        XCTAssertLessThanOrEqual(kept.count, ReadAloudConfig.maxCharacters)
        XCTAssertGreaterThan(kept.count, ReadAloudConfig.maxCharacters - paragraph.count)
        XCTAssertTrue(huge.hasPrefix(kept + "\n"), "ends where a paragraph does")
        XCTAssertEqual(lines.at(.notice), ["selection: AX, \(huge.count) chars, cut to \(kept.count)"])
    }

    func testACutWithoutParagraphsEndsAtASentence() {
        let text = String(repeating: "一句话说完了。", count: 10)
        XCTAssertEqual(SelectionReader.cut(text, to: 30), String(repeating: "一句话说完了。", count: 4))
        XCTAssertEqual(SelectionReader.cut(String(repeating: "a", count: 50), to: 20).count, 20)
        XCTAssertEqual(SelectionReader.cut("short", to: 20), "short")
    }
}
