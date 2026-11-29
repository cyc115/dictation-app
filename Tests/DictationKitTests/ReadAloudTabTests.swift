import AppKit
import SwiftUI
import XCTest
@testable import DictationKit

/// The Read Aloud tab: saved readings, replayed from their audio or deleted, searched.
@MainActor
final class ReadAloudTabTests: XCTestCase {
    func testTheTabListsReadingsToReplayOrDelete() throws {
        let fakes = makeReadAloud(self)
        let readings = try savedReadings(fakes.store)
        let hosted = host(ReadAloudView(store: fakes.store, readAloud: fakes.readAloud), size: NSSize(width: 760, height: 600))
        XCTAssertEqual(hosted.elements(id: "readAloud.row").count, 3)
        let details = hosted.elements(id: "readAloud.row.details").map(\.text)
        XCTAssertEqual(details.count, 3)
        XCTAssertTrue(details[0].contains("Nov 29, 2026 at 2:05") && details[0].contains("PM · Safari · 0:07 · English"), "\(details)")
        XCTAssertTrue(details[2].contains("Notes · 0:02 · English · stopped early, 1 of 3"), "\(details)")
        XCTAssertTrue(hosted.click(try XCTUnwrap(hosted.elements(id: "readAloud.row.replay").first)))
        XCTAssertEqual(fakes.readAloud.reading?.id, readings[0].id, "the newest, from its saved audio")
        XCTAssertEqual(fakes.readAloud.state?.phase, .playing)
        XCTAssertEqual(fakes.voice.spoken, [], "never the voice")
        XCTAssertNil(hosted.element(id: "readAloud.row.text"))
        XCTAssertTrue(hosted.click(try XCTUnwrap(hosted.elements(id: "readAloud.row.expand").first)))
        XCTAssertTrue(hosted.element(id: "readAloud.row.text")?.text.contains("nine hundred megabytes") ?? false)
        XCTAssertTrue(hosted.click(try XCTUnwrap(hosted.elements(id: "readAloud.row.delete").last)))
        XCTAssertEqual(fakes.store.readings.map(\.id), [readings[0].id, readings[1].id])
    }

    func testTheTabSearches() throws {
        let fakes = makeReadAloud(self)
        _ = try savedReadings(fakes.store)
        let hosted = host(ReadAloudView(store: fakes.store, readAloud: fakes.readAloud, search: "公园"), size: NSSize(width: 760, height: 600))
        XCTAssertEqual(hosted.elements(id: "readAloud.row").count, 1)
        let none = host(ReadAloudView(store: fakes.store, readAloud: fakes.readAloud, search: "zebra"), size: NSSize(width: 760, height: 600))
        XCTAssertNotNil(none.element(id: "readAloud.empty"))
    }
}
