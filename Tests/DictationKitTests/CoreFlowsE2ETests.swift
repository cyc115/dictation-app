import AVFoundation
import XCTest
@testable import DictationKit

/// The app's real engine for a dictation, minus the mic: `start` opens its recording and feeds it a
/// second of tone, as `CloudEngineTests` does; everything else (the WAV, the upload or the on-device
/// model, the answer for History) is the real engine's.
private final class WithoutMic: DictationEngine {
    let real: RecordingEngine & DictationEngine
    init(_ real: RecordingEngine & DictationEngine) { self.real = real }

    var archive: RecordingArchive? { get { real.archive } set { real.archive = newValue } }
    var note: RecordingNote? { get { real.note } set { real.note = newValue } }
    var lastAnswer: ModelAnswer? { real.lastAnswer }
    var context: SpeechContext { get { real.context } set { real.context = newValue } }

    func start(mics: MicPick?, onLevel: @escaping (Float) -> Void, onMic: @escaping (MicEvent) -> Void,
               onError: @escaping (String) -> Void) {
        XCTAssertTrue(real.beginRecording())
        feedSpeech(real)
    }
    func stop(completion: @escaping (String) -> Void, failure: @escaping (String) -> Void) { real.stop(completion: completion, failure: failure) }
    func cancel() { real.cancel() }
}

/// Start → stop → transcribe → polish → paste → History, in each mode, through the controller's own
/// engine and polish choice: the real `CloudEngine` (its upload answered by a fake client), the real
/// `LocalEngine` (a fake model runtime), the real cloud polish (its HTTP answered by a stub). Only
/// the mic, the paste and Apple's on-device polish are faked. `CoreFlowsTests` pins what each mode
/// is wired to; these check that a dictation actually goes through it.
@MainActor
final class CoreFlowsE2ETests: XCTestCase {
    private let qwen = "mlx-community/Qwen3-ASR-1.7B-8bit"
    private let nano = "mlx-community/cohere-transcribe-2.0-nano-8bit"
    private var settings: AppSettings!
    private var history: HistoryStore!
    private var runtimes: [String: FakeSpeechRuntime] = [:]
    private var models: [String: LocalSpeechModel] = [:]
    private var pasted: [String] = []
    private var keys: [String] = []
    private var ran: [String] = []
    private let transcription = FakeTranscriptionClient(text: "send it to the docs folder")
    /// What the on-device models hear, when not the fake runtime's " 帮我 build 一下 ".
    private var localText: String?

    private func makeController(key: String? = "sk-test") -> DictationController {
        let secrets = InMemorySecretStore()
        secrets.set(key, for: AppSettings.openRouterAccount)
        let defaults = makeDefaults(self)
        defaults.set(false, forKey: "muteWhileDictating")
        settings = AppSettings(defaults: defaults, secrets: secrets, customSetupsFile: noCustomSetups,
                               learned: noLearnedPrompts(self), localModel: { [unowned self] id in
            if let model = models[id] { return model }
            let runtime = FakeSpeechRuntime()
            runtime.directory = URL(fileURLWithPath: "/tmp/fake-model")
            if let localText { runtime.text = localText }
            runtimes[id] = runtime
            let model = LocalSpeechModel(repo: id, runtime: runtime)
            model.onBattery = { false }
            models[id] = model
            return model
        })
        settings.interactionSounds = false
        settings.polishEnabled = true  // AI polish is on in every mode Mike uses (off by default)
        history = makeHistory(self)
        let pasteboard = makePasteboard(self)
        let injector = TextInjector()
        injector.pasteboard = pasteboard
        injector.restoreDelay = 0.01
        injector.canPaste = { true }
        injector.charBeforeCursor = { _ in nil }
        injector.paste = { [unowned self] in
            pasted.append(pasteboard.string(forType: .string) ?? "")
            keys.append("paste:" + (pasted.last ?? ""))
        }
        injector.postReturn = { [unowned self] in keys.append("return") }
        let commands = CommandMode(folder: makeTempURL(self, "Commands"), history: history)
        fakeSystem(commands, message: "Volume 40%") { [unowned self] in ran.append($0) }
        commands.makeDecider = { _, _ in FakeDecider(decision: CommandDecision(command: "volume", choice: "-10", confidence: 0.99)) }
        let controller = DictationController(
            settings: settings, overlay: makeOverlay(fixedScale: true), injector: injector, history: history,
            insights: Insights(defaults: makeDefaults(self)), archive: RecordingArchive(directory: makeTempURL(self, "Recordings")),
            muter: OutputMuter(defaults: makeDefaults(self)), commandMode: commands, vocabulary: makeVocabulary(self))
        let appEngine = controller.makeEngine
        controller.makeEngine = { [unowned self] setup in
            guard let engine = appEngine(setup) else { return nil }
            (engine as? CloudEngine)?.client = transcription
            return WithoutMic(try! XCTUnwrap(engine as? RecordingEngine & DictationEngine))
        }
        // Apple's model can't run in a test: on-device polish (Offline) is a fake; cloud polish is real.
        let appPolish = controller.makePolish
        controller.makePolish = { setup, terms in
            setup.polishesOnDevice ? PolishService(backend: FakePolish(output: "Offline polished.")) : appPolish(setup, terms)
        }
        controller.polishSession = stubPolish(answer: "Send it to the docs folder.")
        controller.pickMics = { _, _ in MicPick(chosen: FakeMics.wired) }
        controller.sendDelay = 0.01
        controller.doublePressWindow = 0
        return controller
    }

    /// Answers every polish request with `answer`, and keeps which models were asked.
    private func stubPolish(answer: String) -> URLSession {
        let session = StubURLProtocol.session()
        StubURLProtocol.respond = { _ in
            let reply: [String: Any] = ["choices": [["message": ["role": "assistant", "content": answer]]]]
            return .success((200, String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self)))
        }
        return session
    }

    private var polishModelsAsked: [String] {
        StubURLProtocol.sent.compactMap { StubURLProtocol.body($0)?["model"] as? String }
    }

    private func dictate(_ controller: DictationController, send: Bool = false) {
        controller.start()
        XCTAssertTrue(controller.dictating)
        controller.stop(send: send)
        waitUntil(timeout: 5) { !controller.isBusy }
    }

    func testOnlineUploadsPolishesInTheCloudPastesAndKeepsIt() throws {
        let controller = makeController()
        settings.setup = .cloudFlash
        dictate(controller)
        XCTAssertEqual(transcription.asked.map(\.model), ["qwen/qwen3-asr-1.7b@PrimeIntellect"])
        XCTAssertEqual(polishModelsAsked, ["~deepseek/deepseek-flash-latest"])
        XCTAssertEqual(pasted, ["Send it to the docs folder."])
        let entry = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(entry.setup, "cloud-flash")
        XCTAssertEqual(entry.raw, "send it to the docs folder")
        XCTAssertEqual(entry.transcribedBy?.main, "qwen/qwen3-asr-1.7b@PrimeIntellect")
        XCTAssertEqual(entry.polishedBy?.main, "openrouter:~deepseek/deepseek-flash-latest@Together,DeepInfra")
    }

    func testMaxSpeedHearsWithNanoHereAndPolishesInTheCloud() throws {
        let controller = makeController()
        settings.setup = .maxSpeed
        dictate(controller)
        XCTAssertTrue(transcription.asked.isEmpty, "no upload")
        XCTAssertEqual(polishModelsAsked, ["~deepseek/deepseek-flash-latest"])
        XCTAssertEqual(pasted, ["Send it to the docs folder."])
        let entry = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(entry.setup, "max-speed")
        XCTAssertEqual(entry.raw, "帮我 build 一下")
        XCTAssertEqual(runtimes[nano]?.log.filter { $0 == "transcribe" }.count, 1)
    }

    /// Nano writes Traditional characters and polish didn't always convert them (Dec 9: 說, 裡, 沒, 嗎
    /// came through in Max Speed): both the transcript and the polished text come out Simplified.
    func testMaxSpeedPastesSimplifiedChinese() throws {
        localText = " 我也雖說在裡面，沒有 backup 嗎 "
        let controller = makeController()
        controller.polishSession = stubPolish(answer: "我也虽说在裡面，沒有 backup model 嗎？")
        settings.setup = .maxSpeed
        dictate(controller)
        XCTAssertEqual(pasted, ["我也虽说在里面，没有 backup model 吗？"])
        XCTAssertEqual(try XCTUnwrap(history.entries.first).raw, "我也虽说在里面，没有 backup 吗")

        settings.polishEnabled = false
        dictate(controller)
        XCTAssertEqual(pasted.last, "我也虽说在里面，没有 backup 吗", "without polish too")
    }

    func testOfflineStaysOnThisMac() throws {
        let controller = makeController(key: nil)
        settings.setup = .onDevice
        dictate(controller)
        XCTAssertTrue(transcription.asked.isEmpty)
        XCTAssertTrue(StubURLProtocol.sent.isEmpty, "nothing goes to the cloud")
        XCTAssertEqual(pasted, ["Offline polished."])
        let entry = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(entry.setup, "on-device")
        XCTAssertEqual(entry.raw, "帮我 build 一下")
        XCTAssertEqual(runtimes[qwen]?.log.filter { $0 == "transcribe" }.count, 1)
    }

    func testWithoutInternetOnlineDictatesOffline() throws {
        let controller = makeController()
        settings.setup = .cloudFlash
        settings.networkAvailable = false
        dictate(controller)
        XCTAssertTrue(transcription.asked.isEmpty)
        XCTAssertTrue(StubURLProtocol.sent.isEmpty)
        XCTAssertEqual(pasted, ["Offline polished."])
        XCTAssertEqual(history.entries.first?.setup, "on-device")
    }

    func testEnterSendsTheOnlineDictationAfterThePolishedText() {
        let controller = makeController()
        settings.setup = .cloudFlash
        controller.start()
        controller.enter()
        waitUntil(timeout: 5) { !controller.isBusy && keys.count == 2 }
        XCTAssertEqual(keys, ["paste:Send it to the docs folder.", "return"])
    }

    func testEnterWhileIdleRunsACommandHeardByTheCloudModel() {
        let controller = makeController()
        settings.setup = .cloudFlash
        controller.enter()
        XCTAssertEqual(controller.kind, .command)
        controller.enter()
        waitUntil(timeout: 5) { !controller.isBusy && !ran.isEmpty }
        XCTAssertEqual(ran, ["volume -10"])
        XCTAssertEqual(transcription.asked.count, 1)
        XCTAssertTrue(pasted.isEmpty, "a command isn't typed")
        XCTAssertTrue(StubURLProtocol.sent.isEmpty, "nor polished")
        XCTAssertTrue(history.entries.isEmpty, "commands have their own list")
    }
}
