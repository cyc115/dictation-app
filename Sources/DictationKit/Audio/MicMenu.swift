import AppKit

/// One choice of the Microphone setting, as Settings › Audio and the menu bar menu both list them.
struct MicChoice: Hashable {
    /// What choosing it puts in `microphoneUID`; empty is the system default.
    let uid: String
    let name: String

    /// The system default, then every connected mic. A chosen mic that isn't connected stays listed,
    /// so the setting always has a choice to show.
    static func all(chosen: String, connected: [AudioInputDevice]) -> [MicChoice] {
        var choices = [MicChoice(uid: "", name: "System default")]
        if !chosen.isEmpty, !connected.contains(where: { $0.uid == chosen }) {
            choices.append(MicChoice(uid: chosen, name: "Disconnected device"))
        }
        return choices + connected.map { MicChoice(uid: $0.uid, name: $0.name) }
    }
}

/// The menu bar menu's Microphone submenu: picks the Microphone setting without opening Settings.
/// Filled each time it opens, so it shows the mics connected now and the setting as it is now.
@MainActor
final class MicMenu: NSObject, NSMenuDelegate {
    let item = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
    private let settings: AppSettings
    private let inputDevices: () -> [AudioInputDevice]

    init(settings: AppSettings, inputDevices: @escaping () -> [AudioInputDevice] = AudioDevices.inputDevices) {
        self.settings = settings
        self.inputDevices = inputDevices
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.submenu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let chosen = settings.microphoneUID
        menu.items = MicChoice.all(chosen: chosen, connected: inputDevices()).map { choice in
            let item = NSMenuItem(title: choice.name, action: #selector(choose), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.uid
            item.state = choice.uid == chosen ? .on : .off
            return item
        }
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let uid = item.representedObject as? String, uid != settings.microphoneUID else { return }
        settings.microphoneUID = uid
    }
}
