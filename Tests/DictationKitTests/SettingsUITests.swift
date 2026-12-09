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
                      "Activation", "AI polish", "Model", "On-device model", "On-device speech", "Keep history", "Keep recordings",
                      "Pause in these apps", "Command & Enter.key", "Command & Enter.mouse", "Command mode",
                      "Learn from my edits"] {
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

    /// Learn from my edits is one switch: on a cloud setup it also asks the judge (and says so, with
    /// the online badge); on Offline it sends nothing.
    func testLearnFromMyEditsAsksTheJudgeOnlyOnCloudSetups() throws {
        let settings = makeSettings(self)
        settings.setup = .onDevice
        let hosted = host(settings)
        XCTAssertNil(hosted.element(id: "setting.Ask a model about my fixes"), "merged into Learn from my edits")
        XCTAssertNil(hosted.element(id: "badge.Learn from my edits"), "Offline sends nothing")
        XCTAssertTrue(hosted.allText.contains("nothing is sent"))
        settings.setup = .cloudFlash
        hosted.settle()
        XCTAssertNotNil(hosted.element(id: "badge.Learn from my edits"))
        XCTAssertTrue(hosted.allText.contains("still wait for your Accept"), "the rule it can't change: \(hosted.allText)")
    }

    /// 1.0.395's simpler Settings: the judge's old switch carries over into Learn from my edits, and the
    /// switches that became always on (or follow the mode) are gone from Settings and the command line.
    func testRemovedSwitchesAreGoneAndTheJudgesCarriesOver() {
        let defaults = makeDefaults(self)
        defaults.set(true, forKey: "judgeFixes")
        defaults.set(false, forKey: "backupWhenSlow")
        defaults.set(false, forKey: "pasteWhereDictated")
        let settings = makeSettings(self, defaults: defaults)
        XCTAssertTrue(settings.learnFromEdits)
        for gone in ["judgeFixes", "backupWhenSlow", "pasteWhereDictated", "vocabularyEnabled", "showDetailedAnalytics", "localCommandDecider"] {
            XCTAssertNil(defaults.object(forKey: gone), gone)
            XCTAssertNil(settings.entries.first { $0.name == gone }, gone)
        }
        let hosted = host(settings)
        for title in ["Use vocabulary", "Backup model when slow", "Show detailed analytics", "Paste where you dictated",
                      "Decide commands on this Mac", "Check for updates automatically", "Recordings folder"] {
            XCTAssertNil(hosted.element(id: "setting." + title), title)
        }
    }

    func testTogglesChangeAndPersistSettings() {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        let hosted = host(settings)
        for (title, read) in [("Interaction sounds", { settings.interactionSounds }),
                              ("Mute when dictating", { settings.muteWhileDictating }),
                              ("Show app in Dock", { settings.showInDock }),
                              ("AI polish", { settings.polishEnabled }),
                              ("keepRecordings", { settings.keepRecordings })] as [(String, () -> Bool)] {
            let before = read()
            guard let toggle = hosted.element(id: "setting." + title) ?? hosted.element(id: "settings." + title) else { XCTFail("no \(title)"); continue }
            XCTAssertTrue(hosted.click(toggle), "\(title) not clickable")
            XCTAssertEqual(read(), !before, "\(title) did not flip")
        }
        let reloaded = makeSettings(self, defaults: defaults)
        XCTAssertFalse(reloaded.interactionSounds)
        XCTAssertTrue(reloaded.muteWhileDictating)
        XCTAssertTrue(reloaded.showInDock)
        XCTAssertTrue(reloaded.polishEnabled)
        XCTAssertTrue(reloaded.keepRecordings)
    }

    /// Commands follow the mode: in Offline, Decider decides them on this Mac (no key needed) and
    /// Settings shows whether it's ready; Online and Max Speed decide them in the cloud.
    func testOfflineDecidesCommandsOnThisMacAndShowsDecidersStatus() {
        let settings = makeSettings(self)
        settings.setOpenRouterKey("test-key")
        settings.setup = .cloudFlash
        let hosted = host(settings)
        XCTAssertFalse(settings.decidesCommandsLocally)
        XCTAssertEqual(settings.commandDecider, settings.commandModel)
        XCTAssertNil(hosted.element(id: "setting.Decider"))
        settings.setup = .onDevice
        hosted.settle()
        XCTAssertTrue(settings.decidesCommandsLocally)
        XCTAssertEqual(settings.commandDecider, LocalDecider.name)
        XCTAssertNotNil(hosted.element(id: "setting.Decider"))
        settings.setOpenRouterKey(nil)
        XCTAssertTrue(settings.commandModeOn, "Offline needs no key")
        settings.setup = .maxSpeed
        XCTAssertFalse(settings.decidesCommandsLocally, "Max Speed: cloud polish and cloud commands")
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

    /// Keep recordings and its folder are one row: Show in Finder appears beside the switch once it's on.
    func testRecordingsFolderOnlyShownWhileKeepingRecordings() {
        let settings = makeSettings(self)
        let hosted = host(settings)
        XCTAssertNil(hosted.element(id: "settings.recordingsFolder"))
        guard let toggle = hosted.element(id: "settings.keepRecordings") else { return XCTFail("no toggle") }
        XCTAssertTrue(hosted.click(toggle))
        hosted.settle()
        XCTAssertNotNil(hosted.element(id: "settings.recordingsFolder"))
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

    /// The backup model is always on, wherever the setup has one.
    func testBackupModelIsAlwaysOnForSetupsThatHaveOne() {
        let settings = makeSettings(self)
        settings.setup = .onDevice
        XCTAssertFalse(settings.effectiveBackup, "Offline has no backup")
        settings.setOpenRouterKey("sk-or-v1-test")
        settings.setup = .cloudFlash
        XCTAssertTrue(settings.effectiveBackup, "Cloud Flash has a backup")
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

    /// Command mode has no switch: it's on whenever a command can be decided. Its row (and the
    /// Commands tab button) is never greyed out; without the key it says what's missing.
    func testCommandModeIsOnWithTheKeyAndHasNoSwitch() {
        let settings = makeSettings(self)
        settings.setup = .cloudFlash  // online: Offline decides commands on this Mac, with no key
        let hosted = host(settings)
        XCTAssertEqual(hosted.element(id: "setting.Command mode")?.isEnabled, true)
        XCTAssertFalse(settings.commandModeOn)
        XCTAssertTrue(hosted.allText.contains("Needs the cloud API key"))
        XCTAssertNotNil(hosted.element(id: "badge.Command mode"), "says it's online, not on-device")
        settings.setOpenRouterKey("test-key")
        spinRunLoop(0.1)
        XCTAssertTrue(settings.commandModeOn)
        XCTAssertFalse(hosted.allText.contains("Needs the cloud API key"))
        settings.mouseEnterButton = .off
        hosted.settle()
        XCTAssertEqual(hosted.element(id: "setting.Command mode")?.isEnabled, true, "no trigger: still reachable")
        XCTAssertNil(settings.entries.first { $0.name == "commandMode" }, "no setting left")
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
