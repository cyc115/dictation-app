import AppKit
import SwiftUI
import XCTest
@testable import DictationKit

/// Drives the real views through the accessibility tree, the same way assistive tech
/// (and a user) would, and checks the app state they change.
final class SettingsUITests: XCTestCase {
    private func host(_ settings: AppSettings, history: HistoryStore? = nil) -> HostedView<SettingsView> {
        hostSettings(makeServices(self, settings: settings, history: history))
    }

    func testEverySettingIsReachable() {
        let hosted = host(makeSettings(self))
        for title in ["Appearance", "Launch app at login", "Show app in Dock", "Microphone",
                      "Interaction sounds", "Mute when dictating", "Dictate", "Dictate.key", "Dictate.mouse",
                      "Activation", "AI polish", "Model", "On-device model", "Keep history", "Keep recordings",
                      "Backup model when slow", "Pause in these apps", "Show detailed analytics",
                      "Command & Enter.key", "Command & Enter.mouse", "Command mode", "Commands",
                      "Paste where you dictated", "Decide commands on this Mac", "Check for updates automatically"] {
            XCTAssertNotNil(hosted.element(id: "setting." + title), "missing control: \(title)")
        }
    }

    /// Learn from my edits: off by default, turned on here; once on, how the watcher fared in each app.
    func testLearnFromMyEditsAndItsCountsPerApp() throws {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        let services = makeServices(self, settings: settings)
        services.editWatcher.stats.armed(in: "Slack")
        services.editWatcher.stats.probeFailed(in: "Slack")
        services.editWatcher.stats.armed(in: "Notes")
        let hosted = hostSettings(services)
        XCTAssertFalse(settings.learnFromEdits)
        XCTAssertNil(hosted.element(id: "editStats.Slack"), "only while it's on")
        XCTAssertTrue(hosted.click(try XCTUnwrap(hosted.element(id: "setting.Learn from my edits"))))
        XCTAssertTrue(makeSettings(self, defaults: defaults).learnFromEdits, "saved")
        hosted.settle()
        XCTAssertNotNil(hosted.element(id: "editStats.Slack"))
        XCTAssertNotNil(hosted.element(id: "editStats.Notes"))
        XCTAssertTrue(hosted.allText.contains("Edits watched, by app"), hosted.allText)
    }

    /// Ask a model about my fixes: off by default; a cloud setup's to turn on, saying captured edits
    /// still wait for Accept. On On-device it's unavailable, can't be turned on, and shows off even
    /// when it was left on (kept for when you switch back).
    func testAskAModelAboutMyFixesNeedsACloudSetup() throws {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        settings.setup = .onDevice
        let hosted = host(settings)
        let row = try XCTUnwrap(hosted.element(id: "setting.Ask a model about my fixes"))
        XCTAssertEqual(row.isEnabled, false, "unavailable on On-device")
        XCTAssertEqual(row.value, "0")
        hosted.click(row)
        XCTAssertFalse(settings.judgeFixes, "can't be turned on there")

        settings.setup = .cloudFlash
        hosted.settle()
        XCTAssertNotEqual(hosted.element(id: "setting.Ask a model about my fixes")?.isEnabled, false, "a cloud setup's to turn on")
        XCTAssertTrue(hosted.allText.contains("still wait for your Accept"), "the rule it can't change: \(hosted.allText)")
        XCTAssertTrue(hosted.click(try XCTUnwrap(hosted.element(id: "setting.Ask a model about my fixes"))))
        XCTAssertTrue(makeSettings(self, defaults: defaults).judgeFixes, "saved")
        XCTAssertEqual(hosted.element(id: "setting.Ask a model about my fixes")?.value, "1")

        settings.setup = .onDevice
        hosted.settle()
        XCTAssertEqual(hosted.element(id: "setting.Ask a model about my fixes")?.value, "0", "left on, but shows off where it can't run")
        XCTAssertTrue(settings.judgeFixes, "kept for a cloud setup")
    }

    func testTogglesChangeAndPersistSettings() {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        let hosted = host(settings)
        for (title, read) in [("Interaction sounds", { settings.interactionSounds }),
                              ("Mute when dictating", { settings.muteWhileDictating }),
                              ("Show app in Dock", { settings.showInDock }),
                              ("AI polish", { settings.polishEnabled }),
                              ("Keep recordings", { settings.keepRecordings }),
                              ("Show detailed analytics", { settings.showDetailedAnalytics }),
                              ("Paste where you dictated", { settings.pasteWhereDictated })] as [(String, () -> Bool)] {
            let before = read()
            guard let toggle = hosted.element(id: "setting." + title) else { XCTFail("no \(title)"); continue }
            XCTAssertTrue(hosted.click(toggle), "\(title) not clickable")
            XCTAssertEqual(read(), !before, "\(title) did not flip")
        }
        let reloaded = makeSettings(self, defaults: defaults)
        XCTAssertFalse(reloaded.interactionSounds)
        XCTAssertTrue(reloaded.muteWhileDictating)
        XCTAssertTrue(reloaded.showInDock)
        XCTAssertTrue(reloaded.polishEnabled)
        XCTAssertTrue(reloaded.keepRecordings)
        XCTAssertTrue(reloaded.showDetailedAnalytics)
        XCTAssertFalse(reloaded.pasteWhereDictated, "on by default")
    }

    /// Turning on "Decide commands on this Mac" shows whether Decider is ready, and the way to get it.
    func testDecidingOnThisMacShowsDecidersStatus() {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        let hosted = host(settings)
        XCTAssertNil(hosted.element(id: "setting.Decider"))
        guard let toggle = hosted.element(id: "setting.Decide commands on this Mac") else { return XCTFail("no toggle") }
        XCTAssertTrue(hosted.click(toggle))
        hosted.settle()
        XCTAssertTrue(settings.localCommandDecider)
        XCTAssertTrue(makeSettings(self, defaults: defaults).localCommandDecider, "remembered")
        XCTAssertNotNil(hosted.element(id: "setting.Decider"))
    }

    /// Not installed: "Get Decider…" opens its download (in the browser), "About" its page; installed
    /// but not running: "Open Decider" launches it.
    func testDecidersRowLeadsToInstallingIt() {
        var opened: [URL] = [], launched = 0
        func row(_ status: LocalDecider.Status) -> HostedView<some View> {
            let hosted = host(Form { Section { LocalDeciderRow(check: { status }, openURL: { opened.append($0) }, launch: { launched += 1 }) } }
                .formStyle(.grouped), size: NSSize(width: 640, height: 160))
            return hosted
        }
        func button(_ title: String, in hosted: HostedView<some View>) -> AXNode? { hosted.elements { $0.label == title }.first }
        let missing = row(.notInstalled)
        waitUntil { button("Get Decider…", in: missing) != nil }
        XCTAssertTrue(missing.click(button("Get Decider…", in: missing)!))
        XCTAssertTrue(missing.click(button("About", in: missing)!))
        XCTAssertEqual(opened, [LocalDecider.download, LocalDecider.about])
        let installed = row(.notRunning)
        waitUntil { button("Open Decider", in: installed) != nil }
        XCTAssertTrue(installed.click(button("Open Decider", in: installed)!))
        XCTAssertEqual(launched, 1)
        let ready = row(.ready)
        waitUntil { ready.allText.contains("Ready") }
        XCTAssertNil(button("Get Decider…", in: ready))
        XCTAssertNil(button("Open Decider", in: ready))
    }

    func testRecordingsFolderOnlyShownWhileKeepingRecordings() {
        let settings = makeSettings(self)
        let hosted = host(settings)
        XCTAssertNil(hosted.element(id: "setting.Recordings folder"))
        guard let toggle = hosted.element(id: "setting.Keep recordings") else { return XCTFail("no toggle") }
        XCTAssertTrue(hosted.click(toggle))
        hosted.settle()
        XCTAssertNotNil(hosted.element(id: "setting.Recordings folder"))
    }

    func testKeepHistoryLivesInSettings() {
        let defaults = makeDefaults(self)
        let history = HistoryStore(fileURL: makeTempURL(self), defaults: defaults)
        let hosted = host(makeSettings(self), history: history)
        XCTAssertNotNil(hosted.element(id: "setting.Keep history"))
        history.retention = .days30
        hosted.settle()
        XCTAssertEqual(HistoryStore(fileURL: makeTempURL(self), defaults: defaults).retention, .days30, "remembered")
    }

    func testBackupModelForCloudModelsOnByDefaultAndPersists() {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        XCTAssertTrue(settings.backupWhenSlow, "on by default")
        let hosted = host(settings)
        let id = "setting.Backup model when slow"
        XCTAssertEqual(hosted.element(id: id)?.isEnabled, false,
                       "On-device has no backup")

        settings.setOpenRouterKey("sk-or-v1-test")
        settings.setup = .cloudFlash
        hosted.settle()
        XCTAssertTrue(settings.effectiveBackup)
        guard let toggle = hosted.element(id: id) else { return XCTFail("no toggle") }
        XCTAssertTrue(hosted.click(toggle))
        XCTAssertFalse(settings.backupWhenSlow)
        XCTAssertFalse(makeSettings(self, defaults: defaults).backupWhenSlow,
                       "turning it off is remembered")
        XCTAssertTrue(hosted.click(toggle))

        settings.setup = .cloudFlash
        hosted.settle()
        XCTAssertTrue(settings.effectiveBackup, "Cloud Flash has a backup")
        XCTAssertEqual(hosted.element(id: id)?.isEnabled, true)

        settings.setup = .onDevice
        hosted.settle()
        XCTAssertFalse(settings.effectiveBackup)
        XCTAssertEqual(hosted.element(id: id)?.value, "0", "unavailable toggle shows off")
        XCTAssertTrue(settings.backupWhenSlow, "the saved choice is kept")
    }

    func testPolishRunsWhereTheSpeechModelRuns() {
        let settings = makeSettings(self)
        settings.polishEnabled = true
        let hosted = host(settings)
        XCTAssertTrue(settings.setup.polishesOnDevice, "On-device speech: nothing leaves the Mac")
        XCTAssertTrue(hosted.allText.contains("nothing leaves it"))
        settings.setOpenRouterKey("sk-or-v1-test")
        for model in [DictationSetup.cloudFlash] {
            settings.setup = model
            hosted.settle()
            XCTAssertFalse(settings.setup.polishesOnDevice, model.title)
            XCTAssertTrue(hosted.allText.contains("with a cloud model"), model.title)
        }
        XCTAssertNil(hosted.element(id: "setting.Polish model"), "no separate choice: it follows the speech model")
    }

    func testAPIKeyRowOnlyForCloudModels() {
        let settings = makeSettings(self)
        let hosted = host(settings)
        XCTAssertNil(hosted.element(id: "setting.Cloud API key"), "key row only for cloud models")
        settings.setOpenRouterKey("sk-or-v1-test")
        for setup in [DictationSetup.cloudFlash] {
            settings.setup = setup
            hosted.settle()
            XCTAssertNotNil(hosted.element(id: "setting.Cloud API key"), "same key for every cloud model")
        }
    }

    func testNoVendorOrModelNamesInSettings() {
        let settings = makeSettings(self)
        settings.setOpenRouterKey("sk-or-v1-test")
        let hosted = host(settings)
        for model in DictationSetup.builtIns {
            settings.setup = model
            hosted.settle()
            // Experimental › On-device speech names its models on purpose: it's for trying them.
            let experimental = [OnDeviceSpeech.detail] + OnDeviceSpeech.allCases.map(\.title)
            let text = experimental.reduce(hosted.allText) { $0.replacingOccurrences(of: $1, with: "") }.lowercased()
            for banned in ["openrouter", "muse", "qwen", "meta", "alibaba", "sk-or"] {
                XCTAssertFalse(text.contains(banned), "\(model.title): settings mention \(banned)")
            }
        }
    }

    func testActivationGreyedOutWithoutADictationKey() {
        let settings = makeSettings(self)
        let hosted = host(settings)
        func enabled() -> Bool? {
            hosted.element(id: "setting.Activation")?.isEnabled
        }
        XCTAssertEqual(enabled(), true)
        settings.hotkey = .off
        hosted.settle()
        XCTAssertEqual(enabled(), false, "a mouse button always toggles")
    }

    func testCommandAndEnterWarnsWhenItSharesDictatesKeyOrButton() {
        let settings = makeSettings(self)
        let hosted = host(settings)
        XCTAssertFalse(hosted.allText.contains("dictates instead"))
        settings.commandHotkey = settings.hotkey
        hosted.settle()
        XCTAssertTrue(hosted.allText.contains("Its key is also Dictate's"))
        settings.commandHotkey = .rightOption
        settings.mouseButton = settings.mouseEnterButton
        hosted.settle()
        XCTAssertTrue(hosted.allText.contains("Its button is also Dictate's"))
        XCTAssertFalse(hosted.allText.contains("Its key is also Dictate's"))
    }

    func testCommandModeGreyedOutWithoutACommandKeyOrButton() {
        let settings = makeSettings(self)
        settings.setOpenRouterKey("test-key")
        let hosted = host(settings)
        func enabled() -> Bool? {
            hosted.element(id: "setting.Command mode")?.isEnabled
        }
        XCTAssertEqual(enabled(), true)
        settings.mouseEnterButton = .off
        hosted.settle()
        XCTAssertEqual(enabled(), false)
        settings.commandHotkey = .rightOption
        hosted.settle()
        XCTAssertEqual(enabled(), true, "a keyboard key is enough")
    }

    func testCommandModeGreyedOutWithoutTheAPIKey() {
        let settings = makeSettings(self)
        let hosted = host(settings)
        func enabled() -> Bool? {
            hosted.element(id: "setting.Command mode")?.isEnabled
        }
        XCTAssertEqual(enabled(), false)
        XCTAssertFalse(settings.commandModeOn)
        XCTAssertNotNil(hosted.element(id: "badge.Command mode"), "says it's online, not on-device")
        settings.setOpenRouterKey("test-key")
        spinRunLoop(0.1)
        XCTAssertEqual(enabled(), true)
        XCTAssertTrue(settings.commandModeOn)
    }

    func testExcludedAppsListedAndRemovable() {
        let settings = makeSettings(self)
        settings.exclude(ExcludedApp(bundleID: "com.example.game", name: "Some Game"))
        let hosted = host(settings)
        XCTAssertTrue(hosted.allText.contains("Some Game"))
        let remove = try? XCTUnwrap(hosted.element(id: "excluded.remove.com.example.game"))
        XCTAssertTrue(remove.map { hosted.click($0) } ?? false)
        XCTAssertEqual(settings.excludedApps, [])
        XCTAssertFalse(hosted.allText.contains("Some Game"))
    }

    func testFnTipOnlyShownForFn() {
        let settings = makeSettings(self)
        let hosted = host(settings)
        func tipShown() -> Bool { hosted.allText.contains("Press 🌐 key to") }
        XCTAssertTrue(tipShown())
        settings.hotkey = .rightCommand
        hosted.settle()
        XCTAssertFalse(tipShown())
        settings.commandHotkey = .fn
        hosted.settle()
        XCTAssertTrue(tipShown(), "also for the command key")
    }
}
