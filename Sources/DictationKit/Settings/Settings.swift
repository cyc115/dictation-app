import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// How the hotkey starts and stops dictation.
enum ActivationMode: String, CaseIterable {
    case hold    // hold the key while speaking, release to paste
    case toggle  // tap once to start, tap again to stop and paste

    var title: String {
        switch self {
        case .hold: return "Hold to talk"
        case .toggle: return "Press to toggle"
        }
    }
}

/// Light / dark mode for the app window.
enum AppearanceMode: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// A value a `@Setting` can save in UserDefaults, and show and read as text (`DictationApp settings`).
protocol SettingValue {
    init?(stored: Any)
    var stored: Any { get }
    init?(text: String)
    var text: String { get }
    /// Every value as text, or nil for free text.
    static var choices: [String]? { get }
}

extension SettingValue {
    static var choices: [String]? { nil }
}

extension Bool: SettingValue {
    init?(stored: Any) { guard let value = stored as? Bool else { return nil }; self = value }
    var stored: Any { self }
    init?(text: String) {
        switch text.lowercased() {
        case "on", "true", "yes", "1": self = true
        case "off", "false", "no", "0": self = false
        default: return nil
        }
    }
    var text: String { self ? "on" : "off" }
    static var choices: [String]? { ["on", "off"] }
}

extension String: SettingValue {
    init?(stored: Any) { guard let value = stored as? String else { return nil }; self = value }
    var stored: Any { self }
    init?(text: String) { self = text }
    var text: String { self }
}

extension Int: SettingValue {
    init?(stored: Any) { guard let value = stored as? Int else { return nil }; self = value }
    var stored: Any { self }
    init?(text: String) { guard let value = Int(text.trimmingCharacters(in: .whitespaces)) else { return nil }; self = value }
    var text: String { String(self) }
}

extension SettingValue where Self: RawRepresentable, RawValue == String {
    init?(stored: Any) { guard let value = (stored as? String).flatMap(Self.init(rawValue:)) else { return nil }; self = value }
    var stored: Any { rawValue }
    init?(text: String) { guard let value = Self(rawValue: text) else { return nil }; self = value }
    var text: String { rawValue }
}

extension SettingValue where Self: RawRepresentable & CaseIterable, RawValue == String {
    static var choices: [String]? { allCases.map(\.rawValue) }
    init?(text: String) {
        guard let value = Self.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(text) == .orderedSame }) else { return nil }
        self = value
    }
}

extension Hotkey: SettingValue {}
extension ActivationMode: SettingValue {}
extension MouseButton: SettingValue {}
extension AppearanceMode: SettingValue {}

/// An `AppSettings` property saved in its UserDefaults under `key` (`fallback` when unset or
/// unreadable). Setting it updates SwiftUI and calls `onChange`.
@propertyWrapper
struct Setting<Value: SettingValue> {
    let key: String
    let fallback: Value

    init(_ key: String, default fallback: Value) {
        self.key = key
        self.fallback = fallback
    }

    @available(*, unavailable, message: "only for AppSettings properties")
    var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }

    static subscript(_enclosingInstance settings: AppSettings,
                     wrapped _: ReferenceWritableKeyPath<AppSettings, Value>,
                     storage storage: ReferenceWritableKeyPath<AppSettings, Setting>) -> Value {
        get { settings[keyPath: storage].value(in: settings) }
        set { settings[keyPath: storage].save(newValue, in: settings) }
    }

    fileprivate func value(in settings: AppSettings) -> Value {
        settings.defaults.object(forKey: key).flatMap(Value.init(stored:)) ?? fallback
    }

    fileprivate func save(_ newValue: Value, in settings: AppSettings) {
        let old = value(in: settings).text
        settings.objectWillChange.send()
        settings.defaults.set(newValue.stored, forKey: key)
        settings.logChange(key, from: old, to: newValue.text)
        settings.onChange?()
    }
}

/// One setting as text, named by its UserDefaults key: what `DictationApp settings` lists and changes.
struct SettingEntry {
    let name: String
    let value: String
    /// Every value it takes, or nil for free text.
    let choices: [String]?
    /// Saves the value `text` names, like changing it in Settings; false when it isn't one it takes.
    let set: (String) -> Bool

    var isOnOff: Bool { choices == Bool.choices }
}

/// A `@Setting` of any type, for `AppSettings.entries`.
private protocol AnySetting {
    func entry(in settings: AppSettings) -> SettingEntry
}

extension Setting: AnySetting {
    fileprivate func entry(in settings: AppSettings) -> SettingEntry {
        SettingEntry(name: key, value: value(in: settings).text, choices: Value.choices) { text in
            guard let value = Value(text: text) else { return false }
            save(value, in: settings)
            return true
        }
    }
}

/// User settings, saved in UserDefaults. `onChange` fires after any change.
final class AppSettings: ObservableObject {
    var onChange: (() -> Void)?
    fileprivate let defaults: UserDefaults
    /// Where changes are logged (`UsageLog`): the off one until `AppServices` hands in the real one,
    /// so what `init` sets up is never logged as a change.
    var usage: UsageLog = .off
    /// Set while re-reading what another process saved: that process logged the change already.
    private var reloading = false

    /// Logs a setting's change (nothing when it didn't change, or while `reloading`).
    func logChange(_ name: String, from: String, to: String) {
        guard !reloading, let event = UsageEvent.setting(name, from: from, to: to) else { return }
        usage.record(event)
    }

    /// Every setting as text, for the launch event: the setup, each `@Setting`, then the rest (the key
    /// only as set or not).
    var snapshot: [String: String] {
        var all = Dictionary(entries.map { ($0.name, $0.value) }) { first, _ in first }
        all["setup"] = setup.id
        all["launchAtLogin"] = launchAtLogin.text
        all["excludedApps"] = String(excludedApps.count)
        all["openRouterKey"] = hasOpenRouterKey ? "set" : "not set"
        for (name, on) in builtInChoices { all["builtInCommands." + name] = on.text }
        return all
    }

    @Setting("hotkey", default: .fn) var hotkey: Hotkey
    @Setting("activationMode", default: .hold) var mode: ActivationMode
    @Setting("mouseButton", default: .off) var mouseButton: MouseButton
    /// Command & Enter: while dictating, stops, pastes and presses Return; otherwise starts a command
    /// (`DictationController.enter`). A keyboard key (none by default) and a mouse button (Button 6).
    @Setting("commandHotkey", default: .off) var commandHotkey: Hotkey
    @Setting("mouseEnterButton", default: .button6) var mouseEnterButton: MouseButton
    /// Command & Enter has a key or button.
    var hasCommandTrigger: Bool { commandHotkey != .off || mouseEnterButton != .off }
    /// What picks the command: "jev" (TypeSafe's decision model), or an OpenRouter chat model id
    /// (bench/suite.py commands compares them). No Settings row: `defaults write com.mikechen.DictationApp commandModel <id>`.
    @Setting("commandModel", default: "jev") var commandModel: String
    /// The OpenRouter chat model that suggests a correction's text when you start one (`CorrectionSuggester`);
    /// blank is its default. Thinking is off whatever the model. No Settings row:
    /// `defaults write com.mikechen.DictationApp correctionModel <id>`, or `DictationApp settings set correctionModel <id>`.
    @Setting("correctionModel", default: CorrectionSuggester.defaultModel) var correctionModel: String
    @Setting("aiPolishEnabled", default: false) var polishEnabled: Bool
    /// Also give the 20 most useful terms to the on-device speech models as context words
    /// (`SpeechContext`, `Vocabulary.speechWords`). Off by default: on real recordings (Nov 22,
    /// bench/results/history/README.md) the on-device model once wrote the term list instead of what
    /// was said (1 of 25), though the synthetic run showed no harm (bench/results/local/README.md);
    /// and each term adds a little wait. When the model writes the list back, `SpeechContext.isEcho`
    /// catches it and `LocalSpeechModel.transcribe` transcribes again without the context.
    /// No Settings row since 1.0.395: `DictationApp settings set vocabularySpeechHint on`.
    @Setting("vocabularySpeechHint", default: false) var vocabularySpeechHint: Bool
    /// Learn from my edits: watch how you edit a dictation right after it's pasted (`EditWatcher`) and
    /// keep it as a captured fix, waiting in Corrections for your Accept; and, on the cloud setups,
    /// ask a model what each word change of a fix was: misheard, style, a change of mind or unclear
    /// (`FixJudge`), when the app is idle. Off by default: it reads the text box you typed into, and
    /// on a cloud setup sends your corrections and captured edits (what the app wrote, what you changed
    /// it to) to OpenRouter. On a setup that polishes on this Mac nothing is sent (`FixJudge.backend`).
    /// (It was two switches until 1.0.395; the judge's was `judgeFixes`.)
    @Setting("learnFromEdits", default: false) var learnFromEdits: Bool
    /// The OpenRouter model that judges fixes on the cloud setups; blank is the default. No Settings row: `DictationApp settings set judgeModel <id>`.
    @Setting("judgeModel", default: FixJudge.defaultModel) var judgeModel: String
    /// A term fixed in this many different dictations is learned (`VocabularyIntake`). No Settings
    /// row: `DictationApp settings set vocabularyLearnAfter 5`. Below 1 counts as 1.
    @Setting("vocabularyLearnAfter", default: 3) var vocabularyLearnAfter: Int
    /// CoreAudio device UID; empty means the system default input.
    @Setting("microphoneUID", default: "") var microphoneUID: String
    /// Also record from the other wired and built-in mics, move a dictation to whichever hears you
    /// clearly better, and make it the Microphone setting.
    @Setting("intelligentMicSelection", default: true) var intelligentMicSelection: Bool
    /// No Settings row since 1.0.395 (`DictationApp settings set interactionSounds off`).
    @Setting("interactionSounds", default: true) var interactionSounds: Bool
    /// Silences other audio while you dictate. On by default and no Settings row since 1.0.395
    /// (`DictationApp settings set muteWhileDictating off`).
    @Setting("muteWhileDictating", default: true) var muteWhileDictating: Bool
    /// No Settings row since 1.0.395: follows the system (`DictationApp settings set appearance dark`).
    @Setting("appearance", default: .system) var appearance: AppearanceMode
    @Setting("showInDock", default: false) var showInDock: Bool
    /// Save each dictation's audio and transcript on this Mac, for benchmarks (RecordingArchive).
    @Setting("keepRecordings", default: false) var keepRecordings: Bool
    /// Commands are decided the way the mode in use works: on this Mac by Perplexity's Decider
    /// (`LocalDecider`) in Offline (chosen, or standing in for lack of internet), else online by
    /// `commandModel`. (Until 1.0.395 a switch, `localCommandDecider`.)
    /// Read on the main thread, like every user of settings.
    var decidesCommandsLocally: Bool { MainActor.assumeIsolated { !effectiveSetup.needsNetwork } }
    /// The model that decides commands now.
    var commandDecider: String { decidesCommandsLocally ? LocalDecider.name : commandModel }
    /// Experimental: which model the On-device setup hears you with: Qwen3-ASR 1.7B (the default),
    /// Cohere Transcribe 2 Nano, or Nano routed to Qwen when it hears Chinese (`OnDeviceSpeech`).
    @Setting("onDeviceSpeech", default: .qwen) var onDeviceSpeech: OnDeviceSpeech

    private static let setupKey = "transcriptionModel"  // the setup's id
    private static let excludedAppsKey = "excludedApps"

    /// Settings → Model: speech model, polish model and prompt (DictationSetup).
    @Published var setup: DictationSetup {
        didSet {
            defaults.set(setup.id, forKey: Self.setupKey)
            logChange("setup", from: oldValue.id, to: setup.id)
            onChange?()
        }
    }
    /// Whether the internet is there (`NetworkWatch`; not saved). Without it, a mode that needs it
    /// falls back to Offline (`effectiveSetup`).
    @Published var networkAvailable = true
    /// The mode dictations use: the chosen one (`setup`), or Offline while the chosen one needs the
    /// internet and there's none, if Offline's speech model is downloaded (one can't be got
    /// offline). The choice itself stays as it is.
    @MainActor var effectiveSetup: DictationSetup {
        guard setup.needsNetwork, !networkAvailable, offlineModelDownloaded else { return setup }
        return setups.first { $0.id == DictationSetup.onDevice.id } ?? .onDevice
    }
    /// Offline's speech model is on disk.
    @MainActor private var offlineModelDownloaded: Bool {
        DictationSetup.onDevice.localModelID.map { localModel($0).isDownloaded } ?? true
    }
    /// While the chosen mode needs the internet and there's none: "Online — using Offline (no
    /// internet)", or that Offline can't stand in until its model is downloaded; nil otherwise.
    @MainActor var fallbackStatus: String? {
        guard setup.needsNetwork, !networkAvailable else { return nil }
        let offline = DictationSetup.onDevice.title
        return offlineModelDownloaded ? "\(setup.title) — using \(offline) (no internet)"
            : "\(setup.title) — no internet, and \(offline)'s model isn't downloaded"
    }
    /// The built-in setups, then the valid ones in `customSetupsFile`, each with its active learned
    /// prompt (`learned`) applied.
    @Published private(set) var setups: [DictationSetup] = DictationSetup.builtIns
    /// `setups` as read, before learned prompts are applied.
    private var ownSetups = DictationSetup.builtIns
    /// Prompts learned from your corrections; a kept or re-chosen one shows up in `setups` at once.
    let learned: LearnedPromptStore
    private var learnedChanges: AnyCancellable?
    /// What's wrong in `customSetupsFile`, if anything.
    @Published private(set) var setupsError: String?
    let customSetupsFile: URL
    /// Apps in which the hotkey and mouse button are ignored (ExclusionWatcher), in the order added.
    @Published private(set) var excludedApps: [ExcludedApp] {
        didSet {
            defaults.set(try? JSONFile.encoder.encode(excludedApps), forKey: Self.excludedAppsKey)
            // How many, not which: the count says whether the feature is used.
            logChange("excludedApps", from: String(oldValue.count), to: String(excludedApps.count))
            onChange?()
        }
    }

    /// "Mouse button for Enter" was an on/off switch beside the button; off is now the button set to None.
    private static func migrate(_ defaults: UserDefaults) {
        // Command mode lost its switch: it's always on. And settings no build reads any more.
        // 1.0.395's simpler Settings: these are always on, follow the mode, or joined Learn from my edits.
        if defaults.bool(forKey: "judgeFixes") { defaults.set(true, forKey: "learnFromEdits") }
        for gone in ["commandMode", "experimentalBackupWhenSlow", "streamWhileSpeaking", "vocabularyEnabled", "judgeFixes",
                     "backupWhenSlow", "showDetailedAnalytics", "pasteWhereDictated", "localCommandDecider"] {
            defaults.removeObject(forKey: gone)
        }
        // The experimental Cohere Nano switch became a choice: on is "Nano only".
        if let nano = defaults.object(forKey: "cohereNano") as? Bool {
            if nano, defaults.object(forKey: "onDeviceSpeech") == nil { defaults.set(OnDeviceSpeech.nano.rawValue, forKey: "onDeviceSpeech") }
            defaults.removeObject(forKey: "cohereNano")
        }
        guard let enabled = defaults.object(forKey: "mouseEnterEnabled") as? Bool else { return }
        if !enabled { defaults.set(MouseButton.off.rawValue, forKey: "mouseEnterButton") }
        defaults.removeObject(forKey: "mouseEnterEnabled")
    }

    private static func excludedApps(in defaults: UserDefaults) -> [ExcludedApp] {
        defaults.data(forKey: excludedAppsKey).flatMap { try? JSONFile.decoder.decode([ExcludedApp].self, from: $0) } ?? []
    }

    func exclude(_ app: ExcludedApp) {
        guard !excludedApps.contains(where: { $0.bundleID == app.bundleID }) else { return }
        excludedApps.append(app)
    }

    func include(_ app: ExcludedApp) {
        excludedApps.removeAll { $0.bundleID == app.bundleID }
    }

    private let secrets: SecretStore
    /// The on-device speech model a repo names (`LocalSpeechModel.named`; tests pass models that
    /// never download).
    let localModelNamed: @MainActor (String) -> LocalSpeechModel

    /// The on-device speech model for a setup's `localModelID`: Cohere Nano in place of the On-device
    /// setup's Qwen when `onDeviceSpeech` is Nano or Auto, else the model it names.
    @MainActor func localModel(_ id: String) -> LocalSpeechModel { localModelNamed(onDeviceSpeech.first(for: id)) }
    /// Where a dictation goes when `localModel`'s text has Chinese in it: Qwen in Auto, else nil.
    @MainActor func routeModel(_ id: String) -> LocalSpeechModel? { onDeviceSpeech.route(for: id).map(localModelNamed) }
    static let openRouterAccount = "openrouter-api-key"

    var openRouterKey: String? { secrets.get(Self.openRouterAccount) }
    var hasOpenRouterKey: Bool { openRouterKey != nil }
    /// Command mode can run: it's always on (no switch since 1.0.395), but a cloud model picks the
    /// command, so without the API key (and without the local decider) the Enter button just presses Return.
    var commandModeOn: Bool { canDecideCommands }
    /// A command can be decided: online with the key, or on this Mac without one.
    var canDecideCommands: Bool { hasOpenRouterKey || decidesCommandsLocally }

    /// The built-in commands you switched on or off in the Commands tab, by name. Your choices, not
    /// just the ones turned off: a built-in you never touched is as it ships (`Command.defaultOn`).
    private static let builtInChoicesKey = "builtInCommands"
    private var builtInChoices: [String: Bool] { defaults.dictionary(forKey: Self.builtInChoicesKey) as? [String: Bool] ?? [:] }

    /// Whether a command is on: a built-in by your switch or as it ships; a script always (its folder decides).
    func isOn(_ command: Command) -> Bool {
        command.script != nil || (builtInChoices[command.name] ?? command.defaultOn)
    }

    /// Read Aloud's speed (the pill's chip), one of `ReadAloudConfig.speeds`, kept across readings and
    /// launches; a saved value that isn't one snaps to the nearest. No Settings row.
    private static let readAloudSpeedKey = "readAloudSpeed"
    var readAloudSpeed: Double {
        get { (defaults.object(forKey: Self.readAloudSpeedKey) as? Double).map(ReadAloudConfig.snapSpeed) ?? 1 }
        set { defaults.set(ReadAloudConfig.snapSpeed(newValue), forKey: Self.readAloudSpeedKey) }
    }

    func setOn(_ on: Bool, builtIn command: Command) {
        objectWillChange.send()
        var choices = builtInChoices
        logChange("builtInCommands." + command.name, from: isOn(command).text, to: on.text)
        choices[command.name] = on
        defaults.set(choices, forKey: Self.builtInChoicesKey)
        onChange?()
    }

    func setOpenRouterKey(_ key: String?) {
        objectWillChange.send()
        let had = hasOpenRouterKey
        secrets.set(key?.trimmingCharacters(in: .whitespacesAndNewlines), for: Self.openRouterAccount)
        // Only whether there is one, never the key.
        logChange("openRouterKey", from: had ? "set" : "not set", to: hasOpenRouterKey ? "set" : "not set")
        onChange?()
    }

    /// A slow cloud model gets a faster backup (AdaptiveBackup) whenever the setup has one: always on
    /// since 1.0.395 (it cut Cloud Flash's p95 from 9.35 s to 1.20 s, bench/README.md).
    var effectiveBackup: Bool { setup.backup != nil }

    /// Mirrors macOS's login-item state; change it with setLaunchAtLogin(_:).
    @Published private(set) var launchAtLogin = false
    @Published private(set) var loginItemNeedsApproval = false

    init(defaults: UserDefaults = .standard, secrets: SecretStore = FileSecretStore(),
         customSetupsFile: URL = DictationSetup.customFile, learned: LearnedPromptStore,
         localModel: @escaping @MainActor (String) -> LocalSpeechModel = { LocalSpeechModel.named($0) }) {
        self.defaults = defaults
        self.secrets = secrets
        localModelNamed = localModel
        self.customSetupsFile = customSetupsFile
        self.learned = learned
        setup = .onDevice
        excludedApps = Self.excludedApps(in: defaults)
        Self.migrate(defaults)
        let saved = defaults.string(forKey: Self.setupKey).map(DictationSetup.currentID)
        reloadSetups(selecting: saved)
        refreshLoginItem()
        // objectWillChange fires before the store changes; the setups are re-read once it has.
        // Settings shows the learned versions' scores through `learned`, so it's redrawn too.
        learnedChanges = learned.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.objectWillChange.send(); self?.reloadSetups() }
        }
    }

    /// Re-reads `customSetupsFile` (Settings calls this when it opens, so edits show up). The chosen
    /// setup picks up its edits; if it's gone, On-device is chosen.
    func reloadSetups(selecting id: String? = nil) {
        let custom = DictationSetup.loadCustom(from: customSetupsFile)
        ownSetups = DictationSetup.builtIns + custom.setups
        // Assigned only when changed: Settings calls this each time it opens, and every
        // assignment redraws it.
        let applied = ownSetups.map(learned.apply(to:))
        if applied != setups { setups = applied }
        if custom.error != setupsError { setupsError = custom.error }
        let wanted = id ?? setup.id
        let chosen = setups.first { $0.id == wanted } ?? .onDevice
        if chosen != setup || defaults.string(forKey: Self.setupKey) != chosen.id { setup = chosen }
    }

    /// Every `@Setting`, in the order they're declared. Found by reflection, so a new one is on the
    /// command line (`SettingsCommand`) without a line of its own.
    var entries: [SettingEntry] {
        Mirror(reflecting: self).children.compactMap { ($0.value as? AnySetting)?.entry(in: self) }
    }

    /// Picks up what another process saved (`DictationApp settings set …`): the `@Setting`s are read
    /// from UserDefaults each time, so only views need telling; the setup, excluded apps and login
    /// item are re-read. Then `onChange` applies them, as if changed in Settings.
    func reloadFromDefaults() {
        reloading = true
        defer { reloading = false }
        objectWillChange.send()
        let excluded = Self.excludedApps(in: defaults)
        if excluded != excludedApps { excludedApps = excluded }
        reloadSetups(selecting: defaults.string(forKey: Self.setupKey).map(DictationSetup.currentID))
        refreshLoginItem()
        onChange?()
    }

    /// The setup's own prompt version, under any learned one.
    func builtInPrompt(for setup: DictationSetup) -> String {
        ownSetups.first { $0.id == setup.id }?.prompt ?? setup.prompt
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        logChange("launchAtLogin", from: launchAtLogin.text, to: enabled.text)
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("DictationApp: login item change failed: \(error.localizedDescription)")
        }
        refreshLoginItem()
    }

    func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        let enabled = status == .enabled || status == .requiresApproval, pending = status == .requiresApproval
        if enabled != launchAtLogin { launchAtLogin = enabled }
        if pending != loginItemNeedsApproval { loginItemNeedsApproval = pending }
    }

    /// One-line usage hint, e.g. "Hold Fn to dictate — release to paste".
    var hint: String {
        guard hotkey != .off else {
            return mouseButton == .off ? "No dictation shortcut — choose one in Settings › Shortcuts"
                : "Press \(mouseButton.title) to start — press again to paste"
        }
        switch mode {
        case .hold: return "Hold \(hotkey.shortName) to dictate — release to paste"
        case .toggle: return "Tap \(hotkey.shortName) to start — tap again to paste"
        }
    }
}
