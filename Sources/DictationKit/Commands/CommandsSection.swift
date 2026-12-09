import SwiftUI

/// Settings › Commands: what command mode needs (it's always on, given a way to decide commands);
/// the commands themselves are managed in the Commands tab (`CommandsView`).
struct CommandsSection: View {
    @ObservedObject var settings: AppSettings
    var onShowCommands: (() -> Void)?

    var body: some View {
        Section {
            SettingRow("Command mode", settings.localCommandDecider
                       ? "Press the Command & Enter key or button when you're not dictating, say what you want — “brightness to half”, “声音小一点” — and press it again: it runs one of your commands. Decider picks which, on this Mac (Settings › Experimental); a command it isn't sure of doesn't run. Manage them in the Commands tab."
                       : settings.hasOpenRouterKey
                       ? "Press the Command & Enter key or button when you're not dictating, say what you want — “brightness to half”, “声音小一点” — and press it again: it runs one of your commands. A cloud model picks which, with your API key; a command it isn't sure of doesn't run. Manage them in the Commands tab."
                       : "Needs the cloud API key: a cloud model picks the command. Add it under Speech model. Until then the Command & Enter button just presses Return.",
                       // Never greyed out: the Commands tab is there with or without the key.
                       badge: settings.localCommandDecider ? nil : "Online · needs API key") {
                Button("Manage Commands…") { onShowCommands?() }
                    .accessibilityIdentifier("settings.manageCommands")
            }
        } header: {
            Label("Commands", systemImage: "chevron.forward.square")
        }
    }
}
