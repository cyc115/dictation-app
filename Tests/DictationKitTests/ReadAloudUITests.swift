import AppKit
import SwiftUI
import XCTest
@testable import DictationKit

/// The reader pill hosted in a window, so a click reaches its buttons as a user's would.
private struct PillHost: NSViewRepresentable {
    let pill: ReaderPillView
    func makeNSView(context: Context) -> ReaderPillView { pill }
    func updateNSView(_ view: ReaderPillView, context: Context) {}
}

@MainActor
final class ReadAloudUITests: XCTestCase {
    func testThePillsButtonsAreClickable() throws {
        var pressed: [String] = []
        let pill = ReaderPillView(onClose: { pressed.append("close") }, onBack: { pressed.append("back") },
                                  onToggle: { pressed.append("toggle") }, onNext: { pressed.append("next") })
        var state = ReaderState(count: 5, at: 0)
        state.audioStarted(at: 0)
        pill.apply(state.look(at: 1, level: 0.5, progress: 0.2, reduceMotion: false))
        let hosted = host(PillHost(pill: pill).frame(width: ReaderLook.width, height: PillLayout.height),
                          size: NSSize(width: ReaderLook.width, height: PillLayout.height))
        for id in ["reader.close", "reader.back", "reader.toggle", "reader.next"] {
            XCTAssertTrue(hosted.click(try XCTUnwrap(hosted.element(id: id), id)), id)
        }
        XCTAssertEqual(pressed, ["close", "back", "toggle", "next"])
        XCTAssertEqual(hosted.element(id: "reader.toggle")?.label, "Pause")
        state.pause()
        pill.apply(state.look(at: 2, level: 0, progress: 0.2, reduceMotion: false))
        hosted.settle()
        XCTAssertEqual(hosted.element(id: "reader.toggle")?.label, "Play", "one ⏯, its symbol swapped")
        XCTAssertEqual(hosted.elements(id: "reader.toggle").count, 1)
    }

    /// A click on the speed chip, as a user's: the next step, on the label and the speakers.
    func testClickingTheSpeedChipSpeedsUpTheReading() async throws {
        let fakes = makeReadAloud(self, selection: .text("A short paragraph to read. And another sentence."))
        _ = await fakes.readAloud.readSelection()
        let pill = fakes.readAloud.pill.view
        let hosted = host(PillHost(pill: pill).frame(width: ReaderLook.width, height: PillLayout.height),
                          size: NSSize(width: ReaderLook.width + 2 * ReaderPill.margin, height: PillLayout.height + 2 * ReaderPill.margin))
        let chip = try XCTUnwrap(hosted.element(id: "reader.speed"))
        XCTAssertEqual(chip.label, "Speed 1×")
        XCTAssertTrue(hosted.click(chip))
        XCTAssertEqual(fakes.output.rate, 1.1)
        XCTAssertEqual(fakes.speed.value, 1.1)
        XCTAssertEqual(hosted.element(id: "reader.speed")?.label, "Speed 1.1×")
        XCTAssertEqual(pill.speedChip.text, "1.1×")
    }

    /// While preparing the chip is hidden, and a click where it will be does nothing.
    func testTheHiddenSpeedChipTakesNoClicks() {
        let pill = ReaderPillView(onClose: {}, onBack: {}, onToggle: {}, onNext: {})
        pill.apply(ReaderState(count: 2, at: 0).look(at: 0, level: 0, progress: 0, reduceMotion: false))
        XCTAssertTrue(pill.speedChip.isHidden)
        XCTAssertNil(pill.speedChip.hitTest(NSPoint(x: pill.speedChip.frame.midX, y: pill.speedChip.frame.midY)))
    }

    func testTheRealPillDrivesTheReading() async throws {
        let fakes = makeReadAloud(self, selection: .text("A short paragraph to read. And another sentence."))
        _ = await fakes.readAloud.readSelection()
        let pill = fakes.readAloud.pill.view
        func press(_ id: String) throws {
            let button = try XCTUnwrap(pill.subviews.first { $0.accessibilityIdentifier() == id } as? CircleButton, id)
            XCTAssertTrue(button.accessibilityPerformPress())
        }
        try press("reader.toggle")
        XCTAssertEqual(fakes.readAloud.state?.phase, .paused)
        XCTAssertEqual(pill.caption.stringValue, "Paused · 1 of 1")
        try press("reader.toggle")
        XCTAssertEqual(fakes.readAloud.state?.phase, .playing)
        try press("reader.close")
        XCTAssertNil(fakes.readAloud.state)
        XCTAssertFalse(fakes.readAloud.pill.isVisible)
    }

    func testTheReaderPillSitsARowAboveTheDictationPill() throws {
        let pill = ReaderPill(onClose: {}, onBack: {}, onToggle: {}, onNext: {})
        pill.makePanel = { OffscreenPanel(contentRect: $0, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false) }
        pill.show()
        addTeardownBlock { pill.hide() }
        let overlay = makeOverlay(fixedScale: true)
        overlay.showListening(micName: "MacBook Pro Microphone")
        let frame = try XCTUnwrap(pill.panel?.frame).insetBy(dx: ReaderPill.margin, dy: ReaderPill.margin)
        XCTAssertEqual(frame.minY - overlay.pillFrame.maxY, 10, accuracy: 0.5, "10 pt above the dictation pill's top")
        XCTAssertEqual(frame.midX, overlay.pillFrame.midX, accuracy: 0.5)
    }
}
