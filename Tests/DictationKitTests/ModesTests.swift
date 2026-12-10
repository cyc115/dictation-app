import XCTest
@testable import DictationKit

/// The three modes (Online, Max Speed, Offline), the Offline fallback without internet, and which
/// on-device speech models stay loaded for each.
@MainActor
final class ModesTests: XCTestCase {
    private let qwen = DictationSetup.onDevice.localModelID!

    // MARK: The modes

    func testThreeModesInMenuOrderWithTheirStoredIds() {
        XCTAssertEqual(DictationSetup.builtIns.map(\.title), ["Online", "Max Speed", "Offline"])
        XCTAssertEqual(DictationSetup.cloudFlash.title, "Online")
        XCTAssertEqual(DictationSetup.onDevice.title, "Offline")
        XCTAssertEqual(DictationSetup.maxSpeed.id, "max-speed")
        XCTAssertTrue(DictationSetup.cloudFlash.summary.hasPrefix("Lowest memory and battery use; needs internet."))
        XCTAssertTrue(DictationSetup.maxSpeed.summary.hasPrefix("Fastest: speech on this Mac, cleanup in the cloud; needs internet."))
        XCTAssertTrue(DictationSetup.onDevice.summary.hasPrefix("Everything stays on this Mac; works without internet."))
        for setup in DictationSetup.builtIns { XCTAssertNoThrow(try setup.validate(), setup.id) }
    }

    func testSavedChoicesKeepTheirMode() {
        for (id, title) in [("cloud-flash", "Online"), ("on-device", "Offline"), ("cloud-big", "Online"), ("max-speed", "Max Speed")] {
            let defaults = makeDefaults(self)
            defaults.set(id, forKey: "transcriptionModel")
            XCTAssertEqual(makeSettings(self, defaults: defaults).setup.title, title, id)
        }
        XCTAssertEqual(makeSettings(self).setup.id, "on-device", "first launch: Offline, as before")
    }

    func testMaxSpeedIsNanoOnThisMacWithOnlinesCloudPolish() throws {
        let max = DictationSetup.maxSpeed, online = DictationSetup.cloudFlash
        XCTAssertEqual(max.speech, "local:mlx-community/cohere-transcribe-2.0-nano-8bit")
        XCTAssertEqual(max.localModelID, CohereNano.repo)
        XCTAssertEqual([max.polish, max.polishBackup, max.prompt], [online.polish, online.polishBackup, online.prompt])
        XCTAssertEqual(max.polishBackupWait, online.polishBackupWait)
        XCTAssertTrue(max.wrap)
        XCTAssertNil(max.backup, "a speech backup is for cloud speech")
        XCTAssertTrue(max.needsNetwork)
        let polish = max.polishService(apiKey: "sk-test", vocabulary: .none, onDevice: { _, _ in FakePolish() })
        XCTAssertTrue(polish.backend is OpenRouterPolish)
        XCTAssertEqual((polish.backup as? OpenRouterPolish)?.instructions, PolishPrompt.v7)
        let settings = makeSettings(self)
        settings.setup = max
        XCTAssertEqual(settings.localModel(max.localModelID!).repo, CohereNano.repo)
        XCTAssertNil(settings.routeModel(max.localModelID!), "Auto route is Offline's; Max Speed is Nano alone")
        XCTAssertTrue(LocalSpeechModel.named(CohereNano.repo).runtime is CohereNanoRuntime)
    }

    func testWhichModesNeedTheInternet() throws {
        XCTAssertTrue(DictationSetup.cloudFlash.needsNetwork)
        XCTAssertTrue(DictationSetup.maxSpeed.needsNetwork)
        XCTAssertFalse(DictationSetup.onDevice.needsNetwork)
        let cloudPolish = try JSONFile.decoder.decode(DictationSetup.self, from: Data(
            #"{"id": "mine", "title": "Mine", "speech": "local:x/y", "polish": "openrouter:a/b", "prompt": "v7"}"#.utf8))
        XCTAssertTrue(cloudPolish.needsNetwork, "a custom setup with a cloud model")
        let local = try JSONFile.decoder.decode(DictationSetup.self, from: Data(
            #"{"id": "mine", "title": "Mine", "speech": "local:test/qwen", "polish": "apple", "prompt": "v3"}"#.utf8))
        XCTAssertFalse(local.needsNetwork)
    }

    // MARK: No internet

    /// A network that goes up and down when told.
    private final class FakeNetworkPath: NetworkPathSource {
        private var update: ((Bool) -> Void)?
        func start(_ update: @escaping (Bool) -> Void) { self.update = update; update(true) }
        func send(_ online: Bool) { update?(online) }
    }

    func testWithoutInternetOnlineDictatesWithOfflineAndBackAgain() {
        let settings = settingsWithModels()
        settings.setup = .cloudFlash
        let path = FakeNetworkPath()
        var lines: [String] = []
        let watch = NetworkWatch(settings: settings, source: path, log: CloudLog { _, line in lines.append(line) })
        watch.offlineAfter = 0.05
        var changes = 0
        watch.onChange = { changes += 1 }
        watch.start()
        XCTAssertEqual(settings.effectiveSetup.id, "cloud-flash")
        XCTAssertNil(settings.fallbackStatus)
        XCTAssertEqual(changes, 0, "online, as assumed")

        path.send(false)
        XCTAssertTrue(settings.networkAvailable, "not at once: a moment's drop isn't counted")
        waitUntil { !settings.networkAvailable }
        XCTAssertEqual(settings.effectiveSetup.id, "on-device")
        XCTAssertEqual(settings.setup.id, "cloud-flash", "the choice is kept")
        XCTAssertEqual(settings.fallbackStatus, "Online — using Offline (no internet)")
        XCTAssertEqual(changes, 1)

        path.send(false)  // the same again: nothing new
        spinRunLoop(0.1)
        XCTAssertEqual(changes, 1)

        path.send(true)
        XCTAssertEqual(settings.effectiveSetup.id, "cloud-flash")
        XCTAssertNil(settings.fallbackStatus)
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(lines, ["network: none; Online dictations use Offline until it's back", "network: back; dictations use Online again"])
    }

    func testAMomentsDropChangesNothing() {
        let settings = settingsWithModels()
        settings.setup = .cloudFlash
        let path = FakeNetworkPath()
        let watch = NetworkWatch(settings: settings, source: path, log: CloudLog { _, _ in })
        watch.offlineAfter = 0.1
        var changes = 0
        watch.onChange = { changes += 1 }
        watch.start()
        path.send(false)
        spinRunLoop(0.02)
        path.send(true)  // Wi-Fi switched networks, or the Mac woke
        spinRunLoop(0.2)
        XCTAssertTrue(settings.networkAvailable)
        XCTAssertEqual(changes, 0, "no model loaded and dropped for it")
    }

    func testWithoutOfflinesModelOnDiskTheChosenModeStays() {
        let settings = settingsWithModels(qwenOnDisk: false)
        settings.setup = .maxSpeed
        settings.networkAvailable = false
        XCTAssertEqual(settings.effectiveSetup.id, "max-speed", "Offline can't stand in: its model can't be downloaded now")
        XCTAssertEqual(settings.fallbackStatus, "Max Speed — no internet, and Offline's model isn't downloaded")
        settings.setup = .cloudFlash
        XCTAssertEqual(settings.effectiveSetup.id, "cloud-flash")
    }

    func testOfflineAndMaxSpeedWithoutInternet() {
        let settings = settingsWithModels()
        settings.networkAvailable = false
        settings.setup = .onDevice
        XCTAssertEqual(settings.effectiveSetup.id, "on-device")
        XCTAssertNil(settings.fallbackStatus, "Offline needs nothing")
        settings.setup = .maxSpeed
        XCTAssertEqual(settings.effectiveSetup.id, "on-device", "Max Speed's cleanup needs the internet")
        XCTAssertEqual(settings.fallbackStatus, "Max Speed — using Offline (no internet)")
    }

    func testTheFallbackUsesOfflinesLearnedPrompt() throws {
        let settings = settingsWithModels()
        settings.setup = .cloudFlash
        settings.networkAvailable = false
        XCTAssertEqual(settings.effectiveSetup, try XCTUnwrap(settings.setups.first { $0.id == "on-device" }),
                       "as listed, with any learned prompt applied")
    }

    func testSettingsShowsTheFallback() {
        let settings = settingsWithModels()
        settings.setOpenRouterKey("sk-or-v1-test")
        settings.setup = .cloudFlash
        let hosted = hostSettings(makeServices(self, settings: settings))
        XCTAssertFalse(hosted.allText.contains("using Offline"))
        settings.networkAvailable = false
        hosted.settle()
        XCTAssertTrue(hosted.allText.contains("Online — using Offline (no internet)"), hosted.allText)
    }

    // MARK: Which models stay loaded

    /// Settings whose models never download: both on disk unless `nanoOnDisk` is false; `runtimes` by repo.
    private var runtimes: [String: FakeSpeechRuntime] = [:]
    private func settingsWithModels(qwenOnDisk: Bool = true) -> AppSettings {
        var models: [String: LocalSpeechModel] = [:]
        return AppSettings(defaults: makeDefaults(self), secrets: InMemorySecretStore(), customSetupsFile: noCustomSetups,
                           learned: noLearnedPrompts(self), localModel: { [unowned self] id in
            if let model = models[id] { return model }
            let runtime = FakeSpeechRuntime()
            if qwenOnDisk || CohereNano.isNano(id) { runtime.directory = URL(fileURLWithPath: "/tmp/fake-model") }
            runtimes[id] = runtime
            let model = LocalSpeechModel(repo: id, runtime: runtime)
            models[id] = model
            return model
        })
    }

    func testOnlineFreesEveryOnDeviceModel() async throws {
        let settings = settingsWithModels()
        settings.onDeviceSpeech = .auto
        let keeper = LocalModelKeeper(settings: settings)
        let nano = settings.localModelNamed(CohereNano.repo), qwenModel = settings.localModelNamed(qwen)
        try await nano.prepare().value
        try await qwenModel.prepare().value

        settings.setup = .cloudFlash
        keeper.update()
        XCTAssertEqual([nano.state, qwenModel.state], [.onDisk, .onDisk], "Online: nothing in memory")
        for _ in 0..<200 where runtimes[qwen]?.log.count != 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(runtimes[qwen]?.log, ["load", "unload"], "and nothing loaded again")
    }

    /// Max Speed sends what has Chinese in it to Qwen once it's downloaded, so it keeps both ready.
    func testMaxSpeedKeepsNanoAndQwen() async throws {
        let settings = settingsWithModels()
        let keeper = LocalModelKeeper(settings: settings)
        let qwenModel = settings.localModelNamed(qwen)
        try await qwenModel.prepare().value
        settings.setup = .maxSpeed
        keeper.update()
        let nano = settings.localModelNamed(CohereNano.repo)
        try await nano.prepare().value
        XCTAssertEqual([nano.state, qwenModel.state], [.ready, .ready])

        settings.onDeviceSpeech = .qwen  // Offline's choice: Max Speed keeps its Nano
        keeper.update()
        XCTAssertEqual(nano.state, .ready)
    }

    func testNoInternetGetsOfflinesModelReadyAndFreesItWhenBack() async throws {
        let settings = settingsWithModels()
        settings.setup = .cloudFlash
        let keeper = LocalModelKeeper(settings: settings)
        let qwenModel = settings.localModelNamed(qwen)
        settings.networkAvailable = false
        keeper.update()
        try await qwenModel.prepare().value  // joins what the keeper started
        XCTAssertEqual(runtimes[qwen]?.log, ["load"], "loaded before the first offline dictation")
        settings.networkAvailable = true
        keeper.update()
        XCTAssertEqual(qwenModel.state, .onDisk, "back online: Online needs no model")
    }

    func testNoInternetAndNoModelDownloadsNothing() {
        let settings = settingsWithModels(qwenOnDisk: false)
        settings.setup = .cloudFlash
        let keeper = LocalModelKeeper(settings: settings)
        settings.networkAvailable = false
        keeper.update()
        XCTAssertEqual(settings.localModelNamed(qwen).state, .notDownloaded)
        XCTAssertEqual(runtimes[qwen]?.log, [], "no download tried without internet")
    }

    func testMidDictationTheKeeperWaits() async throws {
        let settings = settingsWithModels()
        var busy = true
        let keeper = LocalModelKeeper(settings: settings, isBusy: { busy })
        let qwenModel = settings.localModelNamed(qwen)
        try await qwenModel.prepare().value
        settings.setup = .cloudFlash
        keeper.update()
        XCTAssertEqual(qwenModel.state, .ready, "the dictation keeps its model")
        busy = false
        keeper.update()
        XCTAssertEqual(qwenModel.state, .onDisk)
    }
}
