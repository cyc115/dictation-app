import AppKit
import AVFoundation
import SwiftUI
import XCTest
@testable import DictationKit

/// A throwaway UserDefaults suite, removed when the test ends. Its file lives in a temp folder (a
/// suite named by an absolute path is stored there): suites in ~/Library/Preferences left an empty
/// plist behind for every test, thousands of them, as macOS writes the file after the removal.
func makeDefaults(_ test: XCTestCase) -> UserDefaults {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DictationAppTests-defaults-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let name = dir.appendingPathComponent("defaults").path
    let defaults = UserDefaults(suiteName: name)!
    test.addTeardownBlock {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: dir)
    }
    return defaults
}

/// Microphones for `MicCapture` without hardware: start() finds `chosen`, intelligent mic
/// selection finds `backups`, and each opened mic's audio is fed in by hand through `feeds`, as
/// CoreAudio would. Installing it into a mic keeps it alive as long as the mic.
final class FakeMics {
    final class Input: MicInput {
        let device: AudioDeviceID
        let stopped: () -> Void
        var isRunning = true
        init(device: AudioDeviceID, stopped: @escaping () -> Void) { self.device = device; self.stopped = stopped }
        func stop() { isRunning = false }
        /// CoreAudio stopping it.
        func dropOut() { isRunning = false; stopped() }
    }

    static let wired = AudioInputDevice(id: 11, uid: "wired", name: "USB Mic")
    static let buds = AudioInputDevice(id: 12, uid: "buds", name: "Mike’s Pixel Buds Pro", isBluetooth: true)
    static let builtIn = AudioInputDevice(id: 13, uid: "builtin", name: "MacBook Pro Microphone")
    static let webcam = AudioInputDevice(id: 14, uid: "webcam", name: "Logitech BRIO")

    /// Every input opened, in order.
    private(set) var opened: [Input] = []
    /// Each mic's latest input's audio feed.
    private(set) var feeds: [AudioDeviceID: (AVAudioPCMBuffer) -> Void] = [:]

    /// `chosen`: nil leaves this Mac's real devices to pick from. `failing`: every open throws.
    @discardableResult
    init(_ mic: MicCapture, chosen: AudioInputDevice? = FakeMics.wired, backups: [AudioInputDevice] = [],
         failing: Bool = false) {
        if let chosen { mic.resolveInput = { _ in chosen } }
        mic.backupInputs = { _ in backups }
        mic.openInBackground = { $0() }
        mic.openInput = { device, feed, stopped in
            if failing { throw TranscriptionError.message("no mic") }
            let input = Input(device: device, stopped: stopped)
            self.opened.append(input)
            self.feeds[device] = feed
            return input
        }
    }
}

/// This checkout: tests read the bench's cases and fixtures and the app's own sources from it.
let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
/// The bench folder of this checkout (`bench/`).
let benchFolder = repoRoot.appendingPathComponent("bench")
/// The app's code (`Sources/DictationKit`).
let sourcesFolder = repoRoot.appendingPathComponent("Sources/DictationKit")

/// The API key for a test that calls the real OpenRouter; skips the test unless `./test.sh --live`
/// opted in (LIVE_OPENROUTER=1 OPENROUTER_API_KEY=…).
func liveOpenRouterKey() throws -> String {
    let env = ProcessInfo.processInfo.environment
    guard env["LIVE_OPENROUTER"] == "1", let key = env["OPENROUTER_API_KEY"] else {
        throw XCTSkip("set LIVE_OPENROUTER=1 and OPENROUTER_API_KEY to run")
    }
    return key
}

/// For AppSettings in tests: no custom setups, never the user's own setups.json.
let noCustomSetups = URL(fileURLWithPath: "/nonexistent/DictationAppTests/setups.json")

/// A second cloud setup whose backup is Cloud Flash's main model, like the Cloud Big the app once
/// shipped (now a custom setup if anyone wants it back).
let otherCloudSetup = try! JSONDecoder().decode(DictationSetup.self, from: Data("""
    {"id": "cloud-muse", "title": "Cloud Muse",
     "speech": "openrouter:meta/muse-voice-transcribe-1.0", "backup": "qwen/qwen3-asr-1.7b", "backupWait": 4,
     "polish": "openrouter:~deepseek/deepseek-flash-latest@Together,DeepInfra",
     "polishBackup": "openrouter:~deepseek/deepseek-flash-latest@DeepInfra,Together", "polishBackupWait": 0.8,
     "prompt": "v7", "wrap": true}
    """.utf8))

/// A throwaway file location, removed when the test ends.
func makeTempURL(_ test: XCTestCase, _ name: String = "history.json") -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DictationAppTests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir.appendingPathComponent(name)
}

/// A private pasteboard so tests never touch the user's clipboard.
func makePasteboard(_ test: XCTestCase) -> NSPasteboard {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("DictationAppTests.\(UUID().uuidString)"))
    test.addTeardownBlock { pasteboard.releaseGlobally() }
    return pasteboard
}

/// Fixed local date, so rendered text is stable.
func fixedDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
    testDates.calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
}

/// Region, clock and time zone for views under test, whatever this Mac is set to.
let testDates = DateContext(locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "America/Chicago")!)

/// An empty learned-prompt store in a throwaway file: never the user's own learned-prompts.json.
func noLearnedPrompts(_ test: XCTestCase) -> LearnedPromptStore {
    LearnedPromptStore(fileURL: makeTempURL(test, "learned-prompts.json"))
}

/// The built-in commands that work the Mac, faked, so a test never changes this Mac's brightness,
/// volume, lock or apps: each hands "<name> <choice>" to `ran` and says `message`. No apps are open.
func fakeSystem(_ mode: CommandMode, message: String = "Done", ran: @escaping (String) -> Void = { _ in }) {
    mode.system = Dictionary(uniqueKeysWithValues: SystemCommands.live.keys.map { name in
        (name, { choice, _ in
            ran("\(name) \(choice ?? "-")")
            return CommandResult(ok: true, message: message)
        } as SystemCommands.Action)
    })
    mode.running = { [] }
    mode.pressReturn = {}  // never the front app's
    mode.typeText = { _ in }
}

/// An empty vocabulary in a throwaway file: never the user's own vocabulary.json.
func makeVocabulary(_ test: XCTestCase) -> VocabularyStore {
    VocabularyStore(fileURL: makeTempURL(test, "vocabulary.json"))
}

/// An empty History in a throwaway file with throwaway defaults: never the user's own.
func makeHistory(_ test: XCTestCase) -> HistoryStore {
    HistoryStore(fileURL: makeTempURL(test), defaults: makeDefaults(test))
}

/// The app's shared objects with nothing of yours in them: `settings` (else `makeSettings`), a
/// throwaway History, Insights and recordings folder, an empty commands folder, and Read Aloud with
/// nothing real in it (no clipboard, voice, model or speakers; `makeReadAloud` for its own tests).
func makeServices(_ test: XCTestCase, settings: AppSettings? = nil, history: HistoryStore? = nil, readAloud: ReadAloud? = nil,
                  suggestionCloud: @escaping CorrectionSuggester.Cloud = CorrectionSuggester.cloud) -> AppServices {
    let history = history ?? makeHistory(test)
    let commands = CommandMode(folder: makeTempURL(test, "Commands"), history: history)
    fakeSystem(commands)
    commands.apps = { [:] }  // not this Mac's
    let settings = settings ?? makeSettings(test)
    let readAloud = readAloud ?? ReadAloud(store: ReadingStore(directory: makeTempURL(test, "Readings")), parts: ReadAloud.Parts(
        selection: { .empty }, apiKey: { [weak settings] in settings?.openRouterKey }, frontApp: { nil },
        voice: { _, _ in FakeVoice() }, cleaner: { _ in FakeCleaner() }, output: FakeOutput()), log: CloudLog { _, _ in })
    return AppServices(settings: settings, history: history, insights: Insights(defaults: makeDefaults(test)),
                       archive: RecordingArchive(directory: makeTempURL(test, "Recordings")), commands: commands,
                       vocabulary: makeVocabulary(test), editStats: EditWatchStats(fileURL: makeTempURL(test, "edit-watch.json")),
                       readAloud: readAloud, updates: Updates(backend: FakeUpdater()), general: [],  // as in the installed app
                       suggestionCloud: suggestionCloud)
}

/// A settings store with throwaway defaults, no saved key, no custom setups and no learned prompts.
/// The on-device speech model is `localModel`, or one per id that never downloads (not yet
/// downloaded): never this Mac's own, so tests don't depend on whether it has the model.
func makeSettings(_ test: XCTestCase, defaults: UserDefaults? = nil,
                  secrets: SecretStore = InMemorySecretStore(), learned: LearnedPromptStore? = nil,
                  localModel: LocalSpeechModel? = nil) -> AppSettings {
    var models: [String: LocalSpeechModel] = [:]
    let defaults = defaults ?? makeDefaults(test)
    // Muting is on by default, and it mutes this Mac's real output: tests that want it turn it on.
    if defaults.object(forKey: "muteWhileDictating") == nil { defaults.set(false, forKey: "muteWhileDictating") }
    return AppSettings(defaults: defaults, secrets: secrets, customSetupsFile: noCustomSetups,
                       learned: learned ?? noLearnedPrompts(test), localModel: { id in
        if let localModel { return localModel }
        if let model = models[id] { return model }
        let model = LocalSpeechModel(repo: id, runtime: FakeSpeechRuntime())
        models[id] = model
        return model
    })
}

// MARK: - Fakes for the network and models

/// A model that's never on a GPU: downloads, loads and transcribes as told, and logs each step.
final class FakeSpeechRuntime: SpeechRuntime {
    var directory: URL?
    var text = " 帮我 build 一下 "
    var error: Error?
    var log: [String] = []
    var maxTokens: [Int] = []
    /// Set: the download waits until `finishDownload()`.
    var holdDownload = false
    private var held: CheckedContinuation<Void, Never>?

    func downloaded(_ repo: String) -> URL? { directory }

    func download(_ repo: String, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        log.append("download")
        await progress(0.5)
        if holdDownload { await withCheckedContinuation { held = $0 } }
        if let error { throw error }
        directory = URL(fileURLWithPath: "/tmp/fake-model")
        await progress(1)
        return directory!
    }

    func finishDownload() { held?.resume(); held = nil }

    func load(_ directory: URL) async throws { log.append("load") }

    /// The context each transcription was given.
    var contexts: [String] = []

    /// An answer that depends on the context (nil: `text`).
    var answer: ((String) -> String?)?
    /// Answers for the next transcriptions, in order (then `text`, or `error`).
    var answers: [Result<String, Error>] = []

    func transcribe(_ samples: [Float], maxTokens: Int, context: String) async throws -> String {
        log.append("transcribe")
        self.maxTokens.append(maxTokens)
        contexts.append(context)
        if !answers.isEmpty { return try answers.removeFirst().get() }
        if let error { throw error }
        return answer?(context) ?? text
    }

    func unload() async { log.append("unload") }
}


/// A History entry with its intake worked out as the idle pass would (`FixIntake`, from `fixTarget`).
func entryWithIntake(_ text: String, correction: String? = nil, capture: Capture? = nil, date: Date = Date()) -> HistoryEntry {
    var entry = HistoryEntry(date: date, text: text, duration: 1, correction: correction, capture: capture)
    entry.intake = entry.fixTarget.map { FixIntake.intake(of: text, target: $0) }
    return entry
}

/// What the idle pass (`VocabularyIntake`) is handed in tests: a fake "busy", the timers it asks for
/// (kept, to fire by hand), and its work run at once, unless `held` is set (then kept there until the
/// test runs it). Each test keeps its own `toMain`.
final class IdlePassFakes {
    var timers: [(delay: TimeInterval, fire: () -> Void)] = []
    var busy = false
    var held: [() -> Void]?

    init(_ intake: VocabularyIntake) {
        intake.isBusy = { [unowned self] in busy }
        intake.after = { [unowned self] delay, fire in timers.append((delay, fire)) }
        intake.background = { [unowned self] work in if held != nil { held!.append(work) } else { work() } }
    }
}

/// Records what happened, in order, across the fakes.
final class EventLog {
    private(set) var events: [String] = []
    private let lock = NSLock()
    func add(_ event: String) { lock.lock(); events.append(event); lock.unlock() }
}

/// Stands in for OpenRouter's transcription endpoint. Each model answers per its script (or
/// `answer`), on the main queue after the script's delay; with neither, it never answers.
final class FakeTranscriptionClient: TranscriptionClient {
    struct Script {
        var delay: TimeInterval = 0
        /// nil: never answers.
        var result: Result<String, Error>?
        static let never = Script(result: nil)
    }
    var scripts: [String: Script] = [:]
    /// For models without a script.
    var answer: Script?
    var log: EventLog?
    private(set) var asked: [(model: String, at: TimeInterval)] = []
    /// The last upload: its file, and the bytes it held at that moment (as a real upload reads them).
    private(set) var uploaded: URL?
    private(set) var uploadedData: Data?
    private let started = ProcessInfo.processInfo.systemUptime

    init(answer: Script? = nil) { self.answer = answer }
    convenience init(text: String, delay: TimeInterval = 0) {
        self.init(answer: Script(delay: delay, result: .success(text)))
    }

    /// Keyed and recorded by the model's stored name ("<id>[@hosts]"), as History and the log name it.
    func transcribe(wav: URL, model route: SpeechRoute, apiKey: String,
                    completion: @escaping (Result<String, Error>) -> Void) -> URLSessionTask? {
        let model = route.name
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the WAV is still there for \(model)")
        asked.append((model, ProcessInfo.processInfo.systemUptime - started))
        uploaded = wav
        uploadedData = try? Data(contentsOf: wav)
        log?.add("upload")
        if let script = scripts[model] ?? answer, let result = script.result {
            DispatchQueue.main.asyncAfter(deadline: .now() + script.delay) { completion(result) }
        }
        return nil
    }

    static func text(_ t: String) -> Result<String, Error> { .success(t) }
    static func error(_ message: String) -> Result<String, Error> { .failure(TranscriptionError.message(message)) }
}

/// A polish model: after `delay`, `output` (default: the text plus "。"), or `error`.
final class FakePolish: PolishBackend {
    let delay: TimeInterval
    let output: String?
    let error: PolishError?
    let log: EventLog?
    var name = "FakePolish"
    var guardsTranslation = false

    init(delay: TimeInterval = 0, output: String? = nil, error: PolishError? = nil, log: EventLog? = nil) {
        self.delay = delay
        self.output = output
        self.error = error
        self.log = log
    }

    func prepare() { log?.add("prepare") }

    func polish(_ text: String) async throws -> String {
        log?.add("polish")
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        if let error { throw error }
        return output ?? text + "。"
    }
}

/// One mic buffer as CoreAudio delivers them (48 kHz mono, 1024 frames): a 440 Hz tone at `amplitude`.
func makeBuffer(amplitude: Float, frames: Int = 1024) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    let samples = buffer.floatChannelData![0]
    for i in 0..<frames { samples[i] = amplitude * sin(Float(i) * 2 * .pi * 440 / 48_000) }
    return buffer
}

/// Records `seconds` of speech-level audio into `engine`, buffer by buffer as the mic tap would.
func feedSpeech(_ engine: RecordingEngine, seconds: Double = 1) {
    for _ in 0..<Int((seconds * 48_000 / 1024).rounded(.up)) { engine.record(makeBuffer(amplitude: 0.2)) }
}

extension XCTestCase {
    /// The engine's real `stop`, waited for: the text it gave, or the error it reported.
    func stopAndWait(_ engine: DictationEngine, timeout: TimeInterval = 3) -> (text: String?, error: String?) {
        let done = expectation(description: "stopped")
        var text: String?, error: String?
        engine.stop(completion: { text = $0; done.fulfill() }, failure: { error = $0; done.fulfill() })
        wait(for: [done], timeout: timeout)
        return (text, error)
    }
}

/// Spins the main run loop until `done` (fails after `timeout`).
func waitUntil(timeout: TimeInterval = 2, file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) {
    let end = Date().addingTimeInterval(timeout)
    while !done() && Date() < end { spinRunLoop(0.01) }
    XCTAssertTrue(done(), "timed out", file: file, line: line)
}

/// Runs the main run loop briefly so SwiftUI / AppKit can lay out and animate.
func spinRunLoop(_ seconds: TimeInterval = 0.05) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

// MARK: - Hosting SwiftUI views for UI tests

/// Puts a SwiftUI view in a real (offscreen) window so it lays out and builds its
/// accessibility tree, which tests then query and drive like a user would.
final class HostedView<Content: View> {
    let window: NSWindow
    let hostingView: NSHostingView<AnyView>

    init(_ view: Content, size: NSSize, appearance: NSAppearance.Name = .aqua) {
        // SwiftUI only builds its accessibility tree once an assistive client asks for it;
        // this is the same switch VoiceOver/automation tools flip.
        NSApplication.shared.accessibilitySetValue(
            true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        // The Mac's own settings stay out of what's drawn: date format, time zone, accent color.
        hostingView = NSHostingView(rootView: AnyView(view
            .environment(\.dateContext, testDates)
            .environment(\.locale, testDates.locale)
            .environment(\.timeZone, testDates.timeZone)
            .accentColor(.blue)))
        hostingView.frame = NSRect(origin: .zero, size: size)
        window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFront(nil)
        settle()
    }

    func settle() {
        for _ in 0..<5 {
            fitOverlayScrollers(in: hostingView)
            hostingView.layoutSubtreeIfNeeded()
            hostingView.display()  // lists only build rows once drawn
            spinRunLoop(0.03)
        }
    }

    /// Clicks the center of an element with real mouse events, like a user would.
    @discardableResult
    func click(_ node: AXNode) -> Bool {
        guard let frame = node.frame else { return false }
        let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else { return false }
            window.sendEvent(event)
        }
        settle()
        return true
    }

    /// Depth-first search of the accessibility tree.
    func elements(where match: (AXNode) -> Bool) -> [AXNode] {
        var found: [AXNode] = []
        var stack: [AXNode] = [AXNode(hostingView)]
        var visited = Set<ObjectIdentifier>()
        while let node = stack.popLast(), visited.count < 5_000 {
            guard visited.insert(ObjectIdentifier(node.object)).inserted else { continue }
            if match(node) { found.append(node) }
            stack.append(contentsOf: node.children.reversed())
        }
        return found
    }

    func element(id: String) -> AXNode? { elements(id: id).first }

    func elements(id: String) -> [AXNode] { elements { $0.identifier == id } }

    /// Text of every node (label + value), for "is this string on screen" checks.
    var allText: String {
        elements { _ in true }.map(\.text).joined(separator: "\n")
    }

    func close() { window.close() }
}

extension XCTestCase {
    /// A `HostedView` of `view`, closed when the test ends.
    func host<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name = .aqua) -> HostedView<V> {
        let hosted = HostedView(view, size: size, appearance: appearance)
        addTeardownBlock { hosted.close() }
        return hosted
    }

    /// The Settings page for `services`, hosted at its real width and tall enough to show every section.
    func hostSettings(_ services: AppServices, height: CGFloat = 3000) -> HostedView<SettingsView> {
        host(SettingsView(services: services), size: NSSize(width: 640, height: height))
    }

    /// The pill's window, hidden when the test ends. `fixedScale`: its panel is an `OffscreenPanel`,
    /// so a snapshot of it doesn't depend on the display the mouse is on.
    func makeOverlay(fixedScale: Bool = false) -> OverlayWindow {
        let overlay = OverlayWindow()
        if fixedScale {
            overlay.makePanel = { OffscreenPanel(contentRect: $0, styleMask: [.borderless, .nonactivatingPanel],
                                                 backing: .buffered, defer: false) }
        }
        addTeardownBlock { overlay.hide() }
        return overlay
    }
}

/// The accent and highlight colours AppKit draws with in this test process are pinned to blue,
/// whatever this Mac's System Settings say, by TestColorPin (a load-time constructor: AppKit reads
/// the accent once, when the app object is made, which can be before any test code runs). A switch,
/// a selected segment or a default button takes the system accent, not SwiftUI's `accentColor`
/// (and a `tint` would also recolour every plain button, which the app doesn't do).
/// The system blue that pinned accent draws as (sRGB 0, 122, 255).
let pinnedAccent = (red: 0.0, green: 0.478, blue: 1.0)

/// Whether AppKit is drawing with the pinned accent; false if TestColorPin's pin didn't take (then
/// this Mac's own accent would show in snapshots).
func systemColorsArePinned() -> Bool {
    guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return false }
    return abs(accent.redComponent - pinnedAccent.red) < 0.01 && abs(accent.greenComponent - pinnedAccent.green) < 0.01
        && abs(accent.blueComponent - pinnedAccent.blue) < 0.01
}

/// A window whose drawing doesn't depend on the display it's on; `assertSnapshot` only takes these.
protocol FixedScaleWindow: NSWindow {}

/// Stays where it's put (offscreen) instead of being pulled onto a display.
final class OffscreenWindow: NSWindow, FixedScaleWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    /// Snapshots draw text at this scale whatever display the window would be on (see assertSnapshot).
    override var backingScaleFactor: CGFloat { snapshotScale }
    /// Draws as the window you're using, as the app's windows do when you look at them. The test
    /// process is never the active app and this window is never key, so AppKit drew every control
    /// in its inactive look (an "on" switch grey) and SwiftUI's `controlActiveState` was `.inactive`.
    /// AppKit asks the window `hasKeyAppearance` (not public API) for that look; answering yes is the
    /// one override that changes it. `isKeyWindow` stays false, so focus and the responder chain
    /// are untouched. `testHostedWindowsDrawActive` fails if a macOS update stops asking this.
    @objc func hasKeyAppearance() -> Bool { true }
}

/// The overlay pill's panel for snapshots: same as the app's, at `snapshotScale`.
final class OffscreenPanel: NSPanel, FixedScaleWindow {
    override var backingScaleFactor: CGFloat { snapshotScale }
}

/// One accessibility element. SwiftUI's nodes are plain Objective-C objects that don't
/// bridge to the Swift NSAccessibilityProtocol type, so attributes are read dynamically.
struct AXNode {
    let object: NSObject
    init(_ object: NSObject) { self.object = object }

    private func attr(_ key: String) -> Any? {
        object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
    }

    var identifier: String? { attr("accessibilityIdentifier") as? String }
    var role: String? { (attr("accessibilityRole") as? NSAccessibility.Role)?.rawValue ?? attr("accessibilityRole") as? String }
    var label: String? { attr("accessibilityLabel") as? String }
    var value: String? { attr("accessibilityValue").map { "\($0)" } }
    /// The help VoiceOver reads (`.accessibilityHint`, or a `.help` tooltip).
    var help: String? { attr("accessibilityHelp") as? String }
    var frame: NSRect? { (attr("accessibilityFrame") as? NSValue)?.rectValue }
    /// Whether the control takes input; nil when the node isn't a control.
    var isEnabled: Bool? { object.value(forKey: "accessibilityEnabled") as? Bool }
    /// Label and value together, for "does this node say X" checks.
    var text: String { "\(label ?? "") \(value ?? "")" }
    var children: [AXNode] {
        var objects = ((attr("accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
        // List rows host their content in separate views that aren't always linked into the
        // accessibility tree of an offscreen window, so walk real subviews too.
        if let view = object as? NSView {
            objects += view.subviews.filter { sub in !objects.contains { $0 === sub } }
        }
        return objects.map(AXNode.init)
    }

    /// Same as a click from VoiceOver / UI automation.
    @discardableResult
    func press() -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        _ = object.perform(selector)
        return true
    }
}

// MARK: - Snapshot testing

/// Compares a view's rendering to a reference PNG in __Snapshots__/.
/// Record or re-record with: RECORD_SNAPSHOTS=1 ./test.sh --filter SnapshotTests
///
/// Views render into an sRGB bitmap at a fixed 2× scale, not at the scale and color profile of the
/// display the window happens to be on: the overlay pill opens on the screen with the mouse, so the
/// same test used to produce different pixels from run to run (1× vs 2×, and grays shifted by the
/// display's profile). The bitmap's scale alone isn't enough: SwiftUI rasterizes text at its
/// window's backingScaleFactor, so references recorded with an external 1× monitor attached had
/// blurry text that a laptop screen (2×) didn't match. Test windows (`OffscreenWindow`) are pinned
/// to `snapshotScale` too.
let snapshotScale: CGFloat = 2

/// Overlay scroll bars whatever this Mac's setting (a plugged-in mouse switches macOS to legacy
/// bars, which take a gutter and shift every scrolling snapshot by their width).
/// Returns whether any changed. SwiftUI sized the scrolling content for the gutter it saw, so
/// `view` (the hosting view) is then resized and back, which makes it measure again.
@discardableResult
func fitOverlayScrollers(in view: NSView) -> Bool {
    func overlay(_ v: NSView) -> Bool {
        var changed = false
        if let scroll = v as? NSScrollView, scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay; changed = true }
        for sub in v.subviews where overlay(sub) { changed = true }
        return changed
    }
    guard overlay(view) else { return false }
    let frame = view.frame
    view.frame.size.width += 1
    view.layoutSubtreeIfNeeded()
    view.frame = frame
    view.layoutSubtreeIfNeeded()
    return true
}

func assertSnapshot(of view: NSView, named name: String, tolerance: Double = 0.000_5,
                    file: StaticString = #filePath, line: UInt = #line) {
    guard view.window is FixedScaleWindow else {
        return XCTFail("\(name): snapshot a view in an OffscreenWindow/OffscreenPanel (HostedView does this), "
                       + "or it changes with the display it's on", file: file, line: line)
    }
    guard systemColorsArePinned() else {
        return XCTFail("\(name): AppKit's accent is \(NSColor.controlAccentColor), not the blue TestColorPin pins at "
                       + "load, so the snapshot would follow this Mac's System Settings", file: file, line: line)
    }
    for _ in 0..<5 where fitOverlayScrollers(in: view) {
        view.display()
        spinRunLoop(0.03)
    }
    view.layoutSubtreeIfNeeded()
    guard let rep = snapshotBitmap(of: view) else {
        return XCTFail("could not render \(name)", file: file, line: line)
    }
    guard let png = rep.representation(using: .png, properties: [:]) else {
        return XCTFail("could not encode \(name)", file: file, line: line)
    }
    let dir = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().appendingPathComponent("__Snapshots__")
    let reference = dir.appendingPathComponent("\(name).png")
    let record = ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "1"
    if record || !FileManager.default.fileExists(atPath: reference.path) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? png.write(to: reference)
        if !record {
            XCTFail("recorded new snapshot \(reference.lastPathComponent) — review it and re-run", file: file, line: line)
        }
        return
    }
    guard let expected = NSBitmapImageRep(data: (try? Data(contentsOf: reference)) ?? Data()) else {
        return XCTFail("unreadable reference \(name).png", file: file, line: line)
    }
    let failures = dir.appendingPathComponent("failures")
    guard expected.pixelsWide == rep.pixelsWide, expected.pixelsHigh == rep.pixelsHigh else {
        saveSnapshotFailure(png, diff: nil, named: name, in: failures)
        return XCTFail("\(name): size \(rep.pixelsWide)x\(rep.pixelsHigh) ≠ reference \(expected.pixelsWide)x\(expected.pixelsHigh) "
                       + "(references are 2×; re-record if this one predates that); actual saved to __Snapshots__/failures/",
                       file: file, line: line)
    }
    let diff = SnapshotDiff(rep, expected)
    // `<name>.alt.png`: a second render the same code produces on this Mac in some setups (the
    // overlay pill's caption and ✕/✓ come out one of two ways depending on attached displays).
    let alternate = dir.appendingPathComponent("\(name).alt.png")
    if diff.fraction > tolerance, let data = try? Data(contentsOf: alternate),
       let other = NSBitmapImageRep(data: data), other.pixelsWide == rep.pixelsWide, other.pixelsHigh == rep.pixelsHigh,
       SnapshotDiff(rep, other).fraction <= tolerance {
        return
    }
    if diff.fraction > tolerance {
        saveSnapshotFailure(png, diff: diff.image, named: name, in: failures)
        XCTFail(String(format: "%@: %.2f%% of pixels differ (limit %.2f%%), largest change %.2f, in x %ld–%ld y %ld–%ld of %ldx%ld; "
                       + "actual and a diff (changed pixels in red) saved to __Snapshots__/failures/",
                       name, diff.fraction * 100, tolerance * 100, diff.maxDelta, diff.box.minX, diff.box.maxX,
                       diff.box.minY, diff.box.maxY, rep.pixelsWide, rep.pixelsHigh), file: file, line: line)
    }
}

/// `view` drawn into an sRGB bitmap at 2× its size in points.
func snapshotBitmap(of view: NSView, scale: CGFloat = snapshotScale) -> NSBitmapImageRep? {
    let size = view.bounds.size
    guard size.width > 0, size.height > 0,
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()),
                                     pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .retagging(with: .sRGB)
    else { return nil }
    rep.size = size
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
}

/// Pixels whose color or alpha moved by more than `threshold` (0–1).
/// Compares raw sRGB bytes in a plain pointer loop: per-pixel `colorAt` logged a colorspace warning
/// for every pixel, and even array-based loops took ~10 s per snapshot in a debug build.
struct SnapshotDiff {
    let differing: Int
    let maxDelta: CGFloat
    let box: (minX: Int, maxX: Int, minY: Int, maxY: Int)
    let fraction: Double
    /// The actual image faded, with changed pixels in red.
    let image: NSBitmapImageRep?

    init(_ actual: NSBitmapImageRep, _ expected: NSBitmapImageRep, threshold: CGFloat = 0.08) {
        let width = actual.pixelsWide, height = actual.pixelsHigh, count = width * height * 4
        let a = Self.rgba(actual, width, height), b = Self.rgba(expected, width, height)
        let m = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        defer { m.deallocate() }
        m.update(from: a, count: count)
        let limit = Int(threshold * 255)
        var differing = 0, maxByte = 0
        var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
        var i = 0
        while i < count {
            var delta = 0
            for c in 0..<4 {
                let d = Int(a[i + c]) - Int(b[i + c])
                let ad = d < 0 ? -d : d
                if ad > delta { delta = ad }
            }
            if delta > maxByte { maxByte = delta }
            if delta > limit {
                differing += 1
                let x = (i / 4) % width, y = (i / 4) / width
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                m[i] = 255; m[i + 1] = 0; m[i + 2] = 0; m[i + 3] = 255
            } else {
                for c in 0..<4 { m[i + c] = UInt8(Int(a[i + c]) * 3 / 10) }  // premultiplied: fade all four
            }
            i += 4
        }
        a.deallocate()
        b.deallocate()
        self.differing = differing
        maxDelta = CGFloat(maxByte) / 255
        box = (minX, maxX, minY, maxY)
        fraction = Double(differing) / Double(max(width * height, 1))
        image = differing > 0 ? Self.bitmap(m, width, height) : nil
    }

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let info = CGImageAlphaInfo.premultipliedLast.rawValue

    /// Top row first, 4 bytes (premultiplied RGBA) per pixel; the caller deallocates.
    private static func rgba(_ rep: NSBitmapImageRep, _ width: Int, _ height: Int) -> UnsafeMutablePointer<UInt8> {
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 4)
        bytes.initialize(repeating: 0, count: width * height * 4)
        if let image = rep.cgImage {
            CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: sRGB, bitmapInfo: info)?
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    private static func bitmap(_ bytes: UnsafeMutablePointer<UInt8>, _ width: Int, _ height: Int) -> NSBitmapImageRep? {
        CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: width * 4, space: sRGB, bitmapInfo: info)?
            .makeImage().map(NSBitmapImageRep.init(cgImage:))
    }
}

private func saveSnapshotFailure(_ png: Data, diff: NSBitmapImageRep?, named name: String, in dir: URL) {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? png.write(to: dir.appendingPathComponent("\(name).png"))
    if let diffPNG = diff?.representation(using: .png, properties: [:]) {
        try? diffPNG.write(to: dir.appendingPathComponent("\(name).diff.png"))
    }
}

// MARK: - Performance budgets

/// Average wall time per iteration must stay under `budget` seconds.
/// XCTest's measure{} has no pass/fail outside Xcode baselines, so budgets are explicit.
func assertFaster(than budget: TimeInterval, iterations: Int = 1, _ label: String,
                  file: StaticString = #filePath, line: UInt = #line, _ block: () -> Void) {
    block()  // warm up
    let start = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<iterations { block() }
    let average = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 / Double(iterations)
    print(String(format: "[perf] %@: %.3f ms avg (budget %.3f ms)", label, average * 1000, budget * 1000))
    XCTAssertLessThan(average, budget, "\(label) too slow", file: file, line: line)
}

/// A secret store that forgets on exit: tests' key, never the app's secrets.json.
final class InMemorySecretStore: SecretStore {
    private var values: [String: String] = [:]
    func get(_ account: String) -> String? { values[account] }
    func set(_ value: String?, for account: String) { values[account] = (value?.isEmpty ?? true) ? nil : value }
}
