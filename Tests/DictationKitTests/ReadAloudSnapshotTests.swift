import AppKit
import SwiftUI
import XCTest
@testable import DictationKit

/// The reader pill in each state and the Read Aloud tab. Record with
/// RECORD_SNAPSHOTS=1 ./test.sh --filter SnapshotTests, then look at the PNGs.
@MainActor
final class ReadAloudSnapshotTests: XCTestCase {
    private func snapshot(_ name: String, file: StaticString = #filePath, line: UInt = #line, _ state: (inout ReaderState) -> TimeInterval) throws {
        let pill = ReaderPill(onClose: {}, onBack: {}, onToggle: {}, onNext: {})
        pill.makePanel = { OffscreenPanel(contentRect: $0, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false) }
        addTeardownBlock { pill.hide() }
        var reader = ReaderState(count: 5, at: 0)
        let time = state(&reader)
        pill.show()
        pill.apply(reader.look(at: time, level: 0.7, progress: 0.3, reduceMotion: false))
        assertSnapshot(of: try XCTUnwrap(pill.panel?.contentView), named: name, file: file, line: line)
    }

    func testPreparing() throws {
        try snapshot("reader-preparing") { _ in 0.45 }
    }

    func testPlaying() throws {
        try snapshot("reader-playing") { state in
            state.audioStarted(at: 0)
            state.chunkChanged(to: 1)
            return 2
        }
    }

    func testPaused() throws {
        try snapshot("reader-paused") { state in
            state.audioStarted(at: 0)
            state.chunkChanged(to: 1)
            state.pause()
            return 2
        }
    }

    func testBuffering() throws {
        try snapshot("reader-buffering") { state in
            state.audioStarted(at: 0)
            state.chunkChanged(to: 2)
            state.bufferingStarted(at: 2)
            return 2.45
        }
    }

    func testDone() throws {
        try snapshot("reader-done") { state in
            state.audioStarted(at: 0)
            state.chunkChanged(to: 4)
            state.finished()
            return 9
        }
    }

    func testPlayingFaster() throws {
        try snapshot("reader-playing-1.5x") { state in
            state.audioStarted(at: 0)
            state.chunkChanged(to: 1)
            state.setSpeed(1.5)
            return 2
        }
    }

    func testStoppedEarly() throws {
        try snapshot("reader-stopped-early") { state in
            state.audioStarted(at: 0)
            state.chunkChanged(to: 2)
            state.voiceStopped()
            state.finished()
            return 9
        }
    }

    func testReadAloudTab() throws {
        let fakes = makeReadAloud(self)
        _ = try savedReadings(fakes.store)
        let hosted = host(ReadAloudView(store: fakes.store, readAloud: fakes.readAloud), size: NSSize(width: 760, height: 420))
        XCTAssertTrue(hosted.click(try XCTUnwrap(hosted.elements(id: "readAloud.row.expand").first)))
        assertSnapshot(of: hosted.hostingView, named: "read-aloud-tab")
    }
}
