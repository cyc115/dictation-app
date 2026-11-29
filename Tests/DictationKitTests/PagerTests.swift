import XCTest
@testable import DictationKit

final class PagerTests: XCTestCase {
    private let size = Pager.pageSize

    func testPageSizeIsFifty() {
        XCTAssertEqual(Pager.pageSize, 50)
    }

    func testEmptyIsOnePageOfNothing() {
        let pager = Pager()
        XCTAssertEqual(pager.pageCount(0), 1)
        XCTAssertEqual(pager.range(0), 0..<0)
        XCTAssertEqual(Array(pager.slice([Int]())), [])
        XCTAssertEqual(Pager(page: 3).current(0), 0)
    }

    func testExactlyFiftyIsOnePage() {
        let items = Array(0..<size)
        XCTAssertEqual(Pager().pageCount(items.count), 1)
        XCTAssertEqual(Array(Pager().slice(items)), items)
    }

    func testFiftyOneIsTwoPages() {
        let items = Array(0..<(size + 1))
        XCTAssertEqual(Pager().pageCount(items.count), 2)
        XCTAssertEqual(Pager().slice(items).count, size)
        XCTAssertEqual(Array(Pager(page: 1).slice(items)), [size])
        XCTAssertEqual(Pager(page: 1).range(items.count), 50..<51)
    }

    func testLastPartialPage() {
        let items = Array(0..<120)
        XCTAssertEqual(Pager().pageCount(120), 3)
        XCTAssertEqual(Pager(page: 1).range(120), 50..<100, "reads 51–100")
        XCTAssertEqual(Array(Pager(page: 2).slice(items)), Array(100..<120))
    }

    /// Rows deleted under the page: it shows the last page there still is.
    func testClampsPastTheEndAfterDeletes() {
        let pager = Pager(page: 4)
        XCTAssertEqual(pager.current(120), 2)
        XCTAssertEqual(Array(pager.slice(Array(0..<120))), Array(100..<120))
        XCTAssertEqual(pager.current(50), 0)
        XCTAssertEqual(pager.range(50), 0..<50)
        XCTAssertEqual(Pager(page: -1).current(120), 0)
    }

    func testPageContaining() {
        XCTAssertEqual(Pager.page(containing: 0), 0)
        XCTAssertEqual(Pager.page(containing: 49), 0)
        XCTAssertEqual(Pager.page(containing: 50), 1)
        XCTAssertEqual(Pager.page(containing: 119), 2)
    }

    func testSearchedTrimsAndIgnoresCase() {
        let words = ["Book the flight", "Call the dentist", "Flight home"]
        XCTAssertEqual(words.searched("") { [$0] }, words)
        XCTAssertEqual(words.searched("   ") { [$0] }, words)
        XCTAssertEqual(words.searched(" FLIGHT ") { [$0] }, ["Book the flight", "Flight home"])
        XCTAssertEqual(words.searched("zebra") { [$0] }, [])
        XCTAssertEqual(words.searched("dent") { [$0.uppercased(), "x"] }, ["Call the dentist"], "any field")
        XCTAssertEqual(words.searched(" FLIGHT ") { $0 }, ["Book the flight", "Flight home"], "one field")
        XCTAssertEqual(words.searched(" ") { $0 }, words)
    }
}
