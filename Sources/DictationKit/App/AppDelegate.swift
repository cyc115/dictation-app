import AppKit
import AVFoundation
import Speech
import ApplicationServices

// MARK: - Entry point
public enum DictationAppMain {
    /// NSApplication holds its delegate weakly, so keep it alive here.
    private static var delegate: AppDelegate?

    @MainActor
    public static func run() {
        if let status = SettingsCommand.runIfRequested() ?? VocabularyCommand.runIfRequested() ?? UsageCommand.runIfRequested() { exit(status) }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        self.delegate = delegate
        app.delegate = delegate
        app.run()
    }
}

// MARK: - App delegate: menu bar + orchestration
@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var polishItem: NSMenuItem!
    private var hintItem: NSMenuItem!
    /// "Online — using Offline (no internet)", only while that's so.
    private var fallbackItem: NSMenuItem!
    private var updateItem: NSMenuItem!
    private var hotkey: HotkeyManager?
    private let overlay = OverlayWindow()
    private let injector = TextInjector()
    /// Your settings, History, Insights, recordings and commands: made here, once, and handed out.
    private let services = AppServices.live()
    private var settings: AppSettings { services.settings }
    private lazy var mainWindow = MainWindowController(services: services)
    private let muter = OutputMuter()
    private lazy var dictation = DictationController(
        settings: settings, overlay: overlay, injector: injector, history: services.history, insights: services.insights,
        archive: services.archive, muter: muter, commandMode: services.commands, vocabulary: services.vocabulary)
    private let relaunch = AppRelaunch()
    /// Keeps loaded only the on-device speech models the mode in use needs (none for Online).
    private var modelKeeper: LocalModelKeeper?
    private var bundleWatcher: BundleWatcher?
    private lazy var exclusion = ExclusionWatcher(excluded: settings.excludedApps)
    /// `DictationApp settings set …` from a script.
    private var settingsCommands: NSObjectProtocol?

    /// On power, the on-device model is kept in memory (`KeepLoaded`), so load it soon after launch:
    /// the first dictation is then as quick as the rest. Never downloads here, and waits a few
    /// seconds so launch itself isn't slowed.
    private func preloadLocalModel() {
        guard let id = settings.effectiveSetup.localModelID else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            for model in [self.settings.localModel(id)] + (self.settings.routeModel(id).map { [$0] } ?? []) {
                if model.isDownloaded && !model.onBattery() { model.prepare() }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Diagnostics.runIfRequested() { return }
        muter.restore()  // undo a mute left behind if the app quit mid-dictation
        defer { signalReady() }
        watchForNewBuild()
        applyAppearanceAndDock()
        buildMenu()
        installEditMenu()
        overlay.onCancel = { [weak self] in self?.dictation.cancel() }
        overlay.onConfirm = { [weak self] in self?.dictation.stop() }
        dictation.onDictatingChanged = { [weak self] in self?.updateStatusIcon() }
        dictation.onIdle = { [weak self] in
            self?.modelKeeper?.update()  // a switch made mid-dictation
            self?.relaunch.relaunchIfIdle()
            self?.services.updates.relaunchIfIdle()
            self?.services.intake.scheduleAfterIdle()
        }
        dictation.onMissingKey = { [weak self] _ in self?.mainWindow.show(.settings) }
        // Read Aloud: a dictation pauses a reading; a reading playing holds off a relaunch, which may
        // go ahead once it pauses, ends or closes.
        dictation.onDictationStart = { [weak self] in self?.services.readAloud.dictationStarted() }
        services.readAloud.onIdle = { [weak self] in self?.relaunch.relaunchIfIdle(); self?.services.updates.relaunchIfIdle() }
        modelKeeper = LocalModelKeeper(settings: settings, isBusy: { [weak self] in self?.dictation.isBusy ?? false })
        // No internet: modes that need it dictate with Offline until it's back.
        services.network.onChange = { [weak self] in self?.modelKeeper?.update(); self?.updateMenu() }
        services.network.start()
        settings.onChange = { [weak self] in self?.settingsChanged() }
        settingsCommands = SettingsCommand.observe(settings)
        exclusion.onChange = { [weak self] in self?.updateStatusIcon(); self?.updateMenu() }
        exclusion.start()
        preloadLocalModel()
        // Every setting as it is at launch, so the usage log says what was in use between changes.
        // Later, so launch itself isn't slowed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [services] in
            var launch = UsageEvent(.launch)
            launch.version = AppVersion.current.version
            launch.settings = services.settings.snapshot
            services.usage.record(launch)
        }
        services.updates.relaunch.isBusy = { [weak self] in (self?.dictation.isBusy ?? false) || (self?.services.readAloud.isBusy ?? false) }
        services.intake.isBusy = { [weak self] in self?.dictation.isBusy ?? false }
        dictation.editWatcher = services.editWatcher
        services.editWatcher.onCapture = { [weak self] in self?.services.intake.scheduleAfterIdle() }
        services.intake.scheduleAfterIdle()  // the first pass: every correction you already have
        services.updates.onChange = { [weak self] in self?.updateMenu() }
        services.updates.start()
        Permissions.requestAll { [weak self] granted in
            guard let self = self else { return }
            // HotkeyManager prompts for Accessibility itself when needed.
            let hotkey = HotkeyManager(hotkey: self.settings.hotkey, mode: self.settings.mode,
                                       mouseButton: self.settings.mouseButton)
            self.applyShortcuts(to: hotkey)
            hotkey.onPress = { [weak self] in self?.dictation.start() }
            hotkey.onRelease = { [weak self] in self?.dictation.stop() }
            hotkey.onCancel = { [weak self] in self?.dictation.cancel() }
            hotkey.onTap = { [weak self] in self?.dictation.toggle() }
            hotkey.onEnter = { [weak self] in self?.dictation.enter() }
            hotkey.onEscape = { [weak self] in self?.dictation.cancel() }
            hotkey.isRecording = { [weak self] in self?.dictation.dictating == true }
            hotkey.isPaused = { [weak self] in self?.exclusion.isPaused == true }
            self.services.editWatcher.listen = { [weak hotkey] handler in
                hotkey?.onKey = handler.map { handler in { event in handler(EditKey(event: event)) } }
            }
            self.hotkey = hotkey
            hotkey.start()
            if !granted {
                DispatchQueue.main.async { Permissions.showInstructions() }
            }
        }
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()
        let menu = NSMenu()
        hintItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        hintItem.isEnabled = false
        menu.addItem(hintItem)
        fallbackItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        fallbackItem.isEnabled = false
        menu.addItem(fallbackItem)
        menu.addItem(.separator())
        polishItem = NSMenuItem(title: "AI polish", action: #selector(togglePolish), keyEquivalent: "")
        polishItem.target = self
        menu.addItem(polishItem)
        menu.addItem(.separator())
        for (title, action, key) in [("Insights…", #selector(openHome), ""),
                                     ("History…", #selector(openHistory), "y"),
                                     ("Settings…", #selector(openSettings), ",")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        updateItem = NSMenuItem(title: "", action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)
        let versionItem = NSMenuItem(title: AppVersion.current.long, action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        menu.addItem(NSMenuItem(title: "Quit DictationApp", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        updateMenu()
    }

    private func updateMenu() {
        hintItem.title = exclusion.pausedFor.map { "Paused while \($0.name) is in front" } ?? settings.hint
        fallbackItem.title = settings.fallbackStatus ?? ""
        fallbackItem.isHidden = settings.fallbackStatus == nil
        polishItem.state = settings.polishEnabled ? .on : .off
        updateItem.title = services.updates.available.map { "Install Update \($0)…" } ?? "Check for Updates…"
        updateItem.isHidden = !services.updates.isAvailable
    }

    /// The Shortcuts settings, applied at start and whenever Settings change.
    private func applyShortcuts(to hotkey: HotkeyManager) {
        hotkey.hotkey = settings.hotkey
        hotkey.mode = settings.mode
        hotkey.mouseButton = settings.mouseButton
        hotkey.enterButton = settings.mouseEnterButton
        hotkey.commandKey = settings.commandHotkey
    }

    private func settingsChanged() {
        if let hotkey = hotkey {
            // A new key or mode mid-dictation would leave it with no release to stop it.
            if hotkey.hotkey != settings.hotkey || hotkey.mode != settings.mode { dictation.cancel() }
            applyShortcuts(to: hotkey)
        }
        exclusion.excluded = settings.excludedApps
        modelKeeper?.update()
        applyAppearanceAndDock()
        updateMenu()
    }

    /// For scripts/perf.sh: write a timestamp once launch finishes, if asked to.
    private func signalReady() {
        guard let path = ProcessInfo.processInfo.environment["DICTATIONAPP_READY_FILE"] else { return }
        try? String(Date().timeIntervalSince1970).write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func applyAppearanceAndDock() {
        NSApp.appearance = settings.appearance.nsAppearance
        let policy: NSApplication.ActivationPolicy = settings.showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
            if policy == .accessory { NSApp.activate(ignoringOtherApps: true) }  // keep an open window in front
        }
    }

    /// Clicking the Dock icon opens the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { mainWindow.show(.home) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        muter.restore()
        services.history.flush()
    }

    /// Menu-bar apps have no main menu, so ⌘C / ⌘A / ⌘F wouldn't work in the window without this.
    private func installEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu?.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        appItem.submenu?.addItem(NSMenuItem(title: "Quit DictationApp", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        edit.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    @objc private func openHome() { mainWindow.show(.home) }
    @objc private func openHistory() { mainWindow.show(.history) }
    @objc private func openSettings() { mainWindow.show(.settings) }
    @objc private func checkForUpdates() { services.updates.checkNow() }
    @objc private func togglePolish() { settings.polishEnabled.toggle() }

    /// Waveform glyph matching the app icon; red while the mic is open, struck through while paused.
    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let dictating = dictation.dictating
        let symbol = exclusion.isPaused && !dictating ? "waveform.slash" : "waveform"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "DictationApp")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        image?.isTemplate = !dictating
        button.image = image
        button.contentTintColor = dictating ? .systemRed : nil
    }

    /// Relaunch into a build installed while this one runs (it would lose the mic otherwise).
    private func watchForNewBuild() {
        guard Bundle.main.bundleURL.pathExtension == "app", let executable = Bundle.main.executableURL else { return }
        relaunch.isBusy = { [weak self] in (self?.dictation.isBusy ?? false) || (self?.services.readAloud.isBusy ?? false) }
        bundleWatcher = BundleWatcher(executable: executable) { [weak self] in self?.relaunch.updateInstalled() }
        bundleWatcher?.start()
    }
}

// MARK: - Permissions
enum Permissions {
    static func requestAll(completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { micGranted in
            SFSpeechRecognizer.requestAuthorization { status in
                let speechGranted = (status == .authorized)
                let axGranted = AXIsProcessTrusted()
                DispatchQueue.main.async {
                    completion(micGranted && speechGranted && axGranted)
                }
            }
        }
    }

    static func showInstructions() {
        let alert = NSAlert()
        alert.messageText = "DictationApp needs 3 permissions"
        alert.informativeText = """
            1. Microphone — allowed via the system prompt at launch.
            2. Speech Recognition — allowed via the system prompt at launch.
               (If you denied either: System Settings → Privacy & Security → \
               Microphone / Speech Recognition → enable DictationApp, then relaunch.)
            3. Accessibility — System Settings → Privacy & Security → Accessibility → \
               enable DictationApp. Needed for the hotkey, the mouse buttons and pasting text.

            The mic opens only while you dictate. On-device is completely private; \
            cloud models send your audio to the cloud for transcription and polish.
            """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
