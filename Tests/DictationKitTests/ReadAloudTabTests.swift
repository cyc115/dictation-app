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
        XCTAssertTrue(details[1].hasSuffix("WeChat · 0:06 · Gemini Flash-Lite · Kore · ~$0.0009"), "saved before costs: estimated, \(details)")
        XCTAssertTrue(details[0].contains("Nov 29, 2026 at 2:05") && details[0].contains("PM · Safari · 0:07 · Simba 3.5 · beatrice · $0.0016"), "\(details)")
        XCTAssertTrue(details[2].contains("Notes · 0:02 · Simba 3.5 · beatrice · stopped early, 1 of 3 · …"), "\(details)")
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

    /// 50 readings a page; the header counts them all.
    func testManyReadingsArePaged() throws {
        let fakes = makeReadAloud(self)
        for n in 1...55 {
            fakes.store.save(Reading(id: UUID(), date: fixedDate(2026, 11, 29, 14, 0).addingTimeInterval(TimeInterval(-n * 600)), app: "Safari",
                                     selection: "Reading \(n)", chunks: ["Reading " + String(format: "%03d", n)],
                                     model: ReadAloudConfig.english.model, voice: ReadAloudConfig.english.voice))
        }
        let hosted = host(ReadAloudView(store: fakes.store, readAloud: fakes.readAloud), size: NSSize(width: 760, height: 5_000))
        let label = { hosted.element(id: "readAloud.page.label").flatMap { $0.label ?? $0.value } }
        XCTAssertEqual(label(), "1–50 of 55")
        XCTAssertTrue(hosted.allText.contains("Readings (55)"))
        XCTAssertEqual(hosted.elements(id: "readAloud.row").count, 50)
        hosted.click(try XCTUnwrap(hosted.element(id: "readAloud.page.next")))
        XCTAssertEqual(label(), "51–55 of 55")
        XCTAssertEqual(hosted.elements(id: "readAloud.row").count, 5)
        XCTAssertTrue(hosted.allText.contains("Reading 055"))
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
