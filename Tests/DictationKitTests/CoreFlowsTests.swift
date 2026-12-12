import XCTest
@testable import DictationKit

/// What each mode really runs, through the controller's own engine and polish choice (no
/// `makeEngine` / `makePolish` swapped in): the speech engine and its model, the backup, the polish
/// models with their hosts, backup and deadline, and who decides commands. A guard for refactoring:
/// the flow tests (`DictationControllerTests`) fake the engine, so a change to how a mode is wired
/// shows up here. Nothing reaches the network or a GPU.
@MainActor
final class CoreFlowsTests: XCTestCase {
    private let qwen = "mlx-community/Qwen3-ASR-1.7B-8bit"
    private let nano = "mlx-community/cohere-transcribe-2.0-nano-8bit"
    private let cloudPolish = "openrouter:~deepseek/deepseek-flash-latest@Together,DeepInfra"
    private let cloudPolishBackup = "openrouter:~deepseek/deepseek-flash-latest@DeepInfra,Together"

    /// Every on-device model is on disk (so Offline can stand in without internet), and none loads.
    private func makeController(key: String? = "sk-test", onDeviceSpeech: OnDeviceSpeech = .qwen)
        -> (DictationController, AppSettings) {
        var models: [String: LocalSpeechModel] = [:]
        let secrets = InMemorySecretStore()
        secrets.set(key, for: AppSettings.openRouterAccount)
        let defaults = makeDefaults(self)
        defaults.set(false, forKey: "muteWhileDictating")
        let settings = AppSettings(defaults: defaults, secrets: secrets, customSetupsFile: noCustomSetups,
                                   learned: noLearnedPrompts(self), localModel: { id in
            if let model = models[id] { return model }
            let runtime = FakeSpeechRuntime()
            runtime.directory = URL(fileURLWithPath: "/tmp/fake-model")
            let model = LocalSpeechModel(repo: id, runtime: runtime)
            models[id] = model
            return model
        })
        settings.onDeviceSpeech = onDeviceSpeech
        let history = makeHistory(self)
        let controller = DictationController(
            settings: settings, overlay: makeOverlay(fixedScale: true), injector: TextInjector(), history: history,
            insights: Insights(defaults: makeDefaults(self)), archive: RecordingArchive(directory: makeTempURL(self, "Recordings")),
            muter: OutputMuter(defaults: makeDefaults(self)), commandMode: CommandMode(folder: makeTempURL(self, "Commands"), history: history),
            vocabulary: makeVocabulary(self))
        return (controller, settings)
    }

    /// The engine and polish a dictation started now would get.
    private func wiring(_ controller: DictationController, _ settings: AppSettings)
        -> (setup: DictationSetup, engine: DictationEngine?, polish: PolishService) {
        let setup = settings.effectiveSetup
        return (setup, controller.makeEngine(setup), controller.makePolish(setup, .none))
    }

    private func assertCloudPolish(_ polish: PolishService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(polish.backend.name, cloudPolish, file: file, line: line)
        XCTAssertEqual(polish.backup?.name, cloudPolishBackup, file: file, line: line)
        XCTAssertEqual(polish.backupAfter, 0.8, file: file, line: line)
        XCTAssertEqual(polish.deadline, 6, file: file, line: line)
    }

    private func assertOfflinePolish(_ polish: PolishService, prompt: String = PolishPrompt.v3,
                                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(polish.backend.name, "apple:on-device", file: file, line: line)
        XCTAssertEqual((polish.backend as? OnDevicePolish)?.instructions, prompt, file: file, line: line)
        XCTAssertNil(polish.backup, file: file, line: line)
        XCTAssertNil(polish.deadline, "on-device polish is waited for", file: file, line: line)
    }

    private func local(_ engine: DictationEngine?, file: StaticString = #filePath, line: UInt = #line) throws -> LocalEngine {
        try XCTUnwrap(engine as? LocalEngine, "an on-device engine", file: file, line: line)
    }

    func testOnlineIsCloudSpeechWithItsBackupAndCloudPolish() throws {
        let (controller, settings) = makeController()
        settings.setup = .cloudFlash
        let (setup, engine, polish) = wiring(controller, settings)
        XCTAssertEqual(setup.id, "cloud-flash")
        let cloud = try XCTUnwrap(engine as? CloudEngine)
        XCTAssertEqual(cloud.model.name, "qwen/qwen3-asr-1.7b@PrimeIntellect")
        XCTAssertEqual(cloud.backupModel?.name, "mistralai/voxtral-mini-transcribe")
        XCTAssertEqual(cloud.backupWait, 2)
        XCTAssertEqual(cloud.apiKey, "sk-test")
        assertCloudPolish(polish)
        XCTAssertEqual(settings.commandDecider, "jev")
        XCTAssertTrue(settings.canDecideCommands)
    }

    func testMaxSpeedIsNanoHereAndCloudPolish() throws {
        let (controller, settings) = makeController()
        settings.setup = .maxSpeed
        let (setup, engine, polish) = wiring(controller, settings)
        XCTAssertEqual(setup.id, "max-speed")
        let local = try local(engine)
        XCTAssertEqual(MainActor.assumeIsolated { local.model.repo }, nano)
        XCTAssertEqual(MainActor.assumeIsolated { local.routeTo?.repo }, qwen, "Chinese goes to Qwen (downloaded here)")
        assertCloudPolish(polish)
        XCTAssertEqual(settings.commandDecider, "jev")
    }

    func testOfflineIsQwenHereAppleOnDevicePolishAndTheLocalDecider() throws {
        let (controller, settings) = makeController(key: nil)
        settings.setup = .onDevice
        let (setup, engine, polish) = wiring(controller, settings)
        XCTAssertEqual(setup.id, "on-device")
        let local = try local(engine)
        XCTAssertEqual(MainActor.assumeIsolated { local.model.repo }, qwen)
        XCTAssertNil(local.routeTo)
        assertOfflinePolish(polish)
        XCTAssertEqual(settings.commandDecider, LocalDecider.name)
        XCTAssertTrue(settings.canDecideCommands, "Offline decides commands without a key")
    }

    func testOfflinesSpeechChoice() throws {
        for (choice, first, route) in [(OnDeviceSpeech.qwen, qwen, nil), (.nano, nano, nil), (.auto, nano, qwen)] {
            let (controller, settings) = makeController(onDeviceSpeech: choice)
            settings.setup = .onDevice
            let local = try local(wiring(controller, settings).engine)
            XCTAssertEqual(MainActor.assumeIsolated { local.model.repo }, first, "\(choice)")
            XCTAssertEqual(MainActor.assumeIsolated { local.routeTo?.repo }, route, "\(choice)")
        }
    }

    func testWithoutInternetOnlineAndMaxSpeedDictateWithOffline() throws {
        for chosen in [DictationSetup.cloudFlash, .maxSpeed] {
            let (controller, settings) = makeController()
            settings.setup = chosen
            settings.networkAvailable = false
            let (setup, engine, polish) = wiring(controller, settings)
            XCTAssertEqual(setup.id, "on-device", chosen.id)
            XCTAssertEqual(settings.setup.id, chosen.id, "the choice itself stays")
            XCTAssertEqual(MainActor.assumeIsolated { try? local(engine).model.repo }, qwen, chosen.id)
            assertOfflinePolish(polish)
            XCTAssertEqual(settings.commandDecider, LocalDecider.name, chosen.id)
        }
    }

    func testWithoutAKeyOnlineCantStartAndMaxSpeedPolishesHereWithItsPrompt() throws {
        let (controller, settings) = makeController(key: nil)
        settings.setup = .cloudFlash
        XCTAssertNil(wiring(controller, settings).engine, "cloud speech needs the key")
        XCTAssertFalse(settings.canDecideCommands)
        settings.setup = .maxSpeed
        let (_, engine, polish) = wiring(controller, settings)
        XCTAssertEqual(MainActor.assumeIsolated { try? local(engine).model.repo }, nano)
        assertOfflinePolish(polish, prompt: PolishPrompt.v7)
    }

    /// The controller keeps one engine of each kind across dictations (the cloud one carries a slow
    /// spell over; the on-device one its loaded model), re-set for each mode.
    func testEnginesAreKeptAcrossModes() throws {
        let (controller, settings) = makeController()
        settings.setup = .cloudFlash
        let cloud = try XCTUnwrap(wiring(controller, settings).engine as? CloudEngine)
        settings.setup = .maxSpeed
        let first = try local(wiring(controller, settings).engine)
        settings.setup = .onDevice
        let second = try local(wiring(controller, settings).engine)
        XCTAssertTrue(first === second)
        XCTAssertEqual(MainActor.assumeIsolated { second.model.repo }, qwen)
        settings.setup = .cloudFlash
        XCTAssertTrue(wiring(controller, settings).engine === cloud)
    }
}
