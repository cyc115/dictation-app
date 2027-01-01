import AppKit
import XCTest
@testable import DictationKit

/// The menu bar menu's Microphone submenu: the same choices as Settings › Audio, on the same setting.
@MainActor
final class MicMenuTests: XCTestCase {
    private let desk = AudioInputDevice(id: 1, uid: "desk", name: "Desk Mic")
    private let buds = AudioInputDevice(id: 2, uid: "buds", name: "Buds", isBluetooth: true)

    /// Opens the submenu the way AppKit does: it asks the delegate to fill it first.
    private func open(_ mic: MicMenu) throws -> NSMenu {
        let menu = try XCTUnwrap(mic.item.submenu)
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu
    }

    private func checked(_ menu: NSMenu) -> [String] { menu.items.filter { $0.state == .on }.map(\.title) }

    func testListsTheSystemDefaultThenEachMic() throws {
        let mic = MicMenu(settings: makeServices(self).settings, inputDevices: { [desk, buds] in [desk, buds] })
        let menu = try open(mic)
        XCTAssertEqual(mic.item.title, "Microphone")
        XCTAssertEqual(menu.items.map(\.title), ["System default", "Desk Mic", "Buds"])
        XCTAssertEqual(checked(menu), ["System default"])
    }

    func testChoosingAMicChangesTheSettingAndTheCheckmark() throws {
        let settings = makeServices(self).settings
        let mic = MicMenu(settings: settings, inputDevices: { [desk, buds] in [desk, buds] })
        let menu = try open(mic)
        menu.performActionForItem(at: 2)
        XCTAssertEqual(settings.microphoneUID, "buds")
        XCTAssertEqual(checked(try open(mic)), ["Buds"])
        menu.performActionForItem(at: 0)
        XCTAssertEqual(settings.microphoneUID, "")
        XCTAssertEqual(checked(try open(mic)), ["System default"])
    }

    func testFollowsSettingsAndMicsPluggedInSinceItLastOpened() throws {
        let settings = makeServices(self).settings
        var connected = [desk]
        let mic = MicMenu(settings: settings, inputDevices: { connected })
        _ = try open(mic)
        connected.append(buds)
        settings.microphoneUID = "buds"
        let menu = try open(mic)
        XCTAssertEqual(menu.items.map(\.title), ["System default", "Desk Mic", "Buds"])
        XCTAssertEqual(checked(menu), ["Buds"])
    }

    func testAChosenMicThatIsUnpluggedStaysChosen() throws {
        let settings = makeServices(self).settings
        settings.microphoneUID = "buds"
        let mic = MicMenu(settings: settings, inputDevices: { [desk] in [desk] })
        let menu = try open(mic)
        XCTAssertEqual(menu.items.map(\.title), ["System default", "Disconnected device", "Desk Mic"])
        XCTAssertEqual(checked(menu), ["Disconnected device"])
        XCTAssertEqual(settings.microphoneUID, "buds")
    }
}
