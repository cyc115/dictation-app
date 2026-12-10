import SwiftUI

/// Settings › Updates: the version, and check (or install) now. A daily check is always on (`Updates.start`).
struct UpdatesSection: View {
    @ObservedObject var updates: Updates
    var version = AppVersion.current.version
    @Environment(\.dateContext) private var dates

    var body: some View {
        Section {
            SettingRow("Version \(version)", detail, available: updates.isAvailable) {
                if updates.available != nil {
                    Button("Install…") { updates.checkNow() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Check Now") { updates.checkNow() }
                }
            }
        } header: {
            Label("Updates", systemImage: "arrow.down.circle")
        }
    }

    private var detail: String {
        if !updates.isAvailable { return "Updates work in the installed app." }
        if let new = updates.available { return "Version \(new) is available." }
        guard let last = updates.lastChecked else { return "Not checked yet." }
        return "Last checked " + dates.string(last, AppVersion.builtStyle) + "."
    }
}
