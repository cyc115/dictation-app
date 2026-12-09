import AVFoundation
import XCTest
@testable import DictationKit

/// Settings › Experimental's Cohere Transcribe Nano: the setting, which model the On-device setup
/// gets, switching, the 35 s splitter, the join, the token decoder; and (`./test.sh --local`) the
/// real model through the app's own `LocalEngine.stop()`.
@MainActor
final class CohereNanoTests: XCTestCase {
    private let qwen = DictationSetup.onDevice.localModelID!

    // MARK: Setting and model choice

    func testQwenByDefaultAndRemembered() {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        XCTAssertEqual(settings.onDeviceSpeech, .qwen)
        settings.onDeviceSpeech = .auto
        XCTAssertEqual(makeSettings(self, defaults: defaults).onDeviceSpeech, .auto)
        let entry = settings.entries.first { $0.name == "onDeviceSpeech" }
        XCTAssertEqual(entry?.choices, ["qwen", "nano", "auto"], "`DictationApp settings set onDeviceSpeech auto`")
    }

    func testTheOldNanoSwitchOnBecomesNanoOnly() {
        let on = makeDefaults(self)
        on.set(true, forKey: "cohereNano")
        XCTAssertEqual(makeSettings(self, defaults: on).onDeviceSpeech, .nano)
        XCTAssertNil(on.object(forKey: "cohereNano"), "migrated once")

        let off = makeDefaults(self)
        off.set(false, forKey: "cohereNano")
        XCTAssertEqual(makeSettings(self, defaults: off).onDeviceSpeech, .qwen)
        XCTAssertNil(off.object(forKey: "cohereNano"))
    }

    func testQwenOnlyKeepsQwen() {
        let settings = makeSettings(self)
        XCTAssertEqual(settings.localModel(qwen).repo, qwen)
        XCTAssertNil(settings.routeModel(qwen))
    }

    func testNanoOnlyGetsNanoAndNoRoute() {
        let settings = makeSettings(self)
        settings.onDeviceSpeech = .nano
        XCTAssertEqual(settings.localModel(qwen).repo, "mlx-community/cohere-transcribe-2.0-nano-8bit")
        XCTAssertEqual(settings.localModel(qwen).name, "local:mlx-community/cohere-transcribe-2.0-nano-8bit", "History names it")
        XCTAssertNil(settings.routeModel(qwen))
    }

    func testAutoRouteHearsWithNanoAndRoutesToQwen() {
        let settings = makeSettings(self)
        settings.onDeviceSpeech = .auto
        XCTAssertEqual(settings.localModel(qwen).repo, CohereNano.repo)
        XCTAssertEqual(settings.routeModel(qwen)?.repo, qwen)
    }

    func testACustomSetupsModelIsKept() {
        let settings = makeSettings(self)
        for choice in [OnDeviceSpeech.nano, .auto] {
            settings.onDeviceSpeech = choice
            XCTAssertEqual(settings.localModel("mlx-community/Qwen3-ASR-0.6B-8bit").repo, "mlx-community/Qwen3-ASR-0.6B-8bit")
            XCTAssertNil(settings.routeModel("mlx-community/Qwen3-ASR-0.6B-8bit"))
        }
    }

    func testTheAppMakesNanoWithItsOwnRuntime() {
        XCTAssertTrue(LocalSpeechModel.named(CohereNano.repo).runtime is CohereNanoRuntime)
        XCTAssertTrue(LocalSpeechModel.named(qwen).runtime is MLXSpeechRuntime, "Qwen as before")
        XCTAssertFalse(CohereNanoRuntime().takesContext, "no context words")
        XCTAssertTrue(MLXSpeechRuntime().takesContext, "Qwen takes them")
    }

    // MARK: Context words

    /// A runtime like Nano's: takes no context.
    private final class NoContextRuntime: SpeechRuntime {
        let fake = FakeSpeechRuntime()
        var takesContext: Bool { false }
        func downloaded(_ repo: String) -> URL? { fake.downloaded(repo) }
        func download(_ repo: String, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
            try await fake.download(repo, progress: progress)
        }
        func load(_ directory: URL) async throws { try await fake.load(directory) }
        func transcribe(_ samples: [Float], maxTokens: Int, context: String) async throws -> String {
            try await fake.transcribe(samples, maxTokens: maxTokens, context: context)
        }
        func unload() async { await fake.unload() }
    }

    private func wav() throws -> URL {
        let url = makeTempURL(self, "clip.wav")
        let recorder = try WAVRecorder(url: url)
        for _ in 0..<47 { recorder.append(makeBuffer(amplitude: 0.2)) }
        recorder.finish()
        return url
    }

    func testContextWordsReachQwenButNotNano() async throws {
        let context = SpeechContext(words: ["Kubernetes", "PostgreSQL"])
        let qwenRuntime = FakeSpeechRuntime()
        qwenRuntime.directory = URL(fileURLWithPath: "/tmp/fake-model")
        let qwenModel = LocalSpeechModel(repo: qwen, runtime: qwenRuntime)
        _ = try await qwenModel.transcribe(wav: wav(), context: context)
        XCTAssertEqual(qwenRuntime.contexts, [context.prompt], "unchanged for Qwen")

        let nano = NoContextRuntime()
        nano.fake.directory = URL(fileURLWithPath: "/tmp/fake-model")
        // Even an answer that is the context words back isn't taken for an echo: there's no second pass.
        nano.fake.text = "Kubernetes, PostgreSQL"
        let nanoModel = LocalSpeechModel(repo: CohereNano.repo, runtime: nano)
        let (text, echoed) = try await nanoModel.transcribe(wav: wav(), context: context)
        XCTAssertEqual(nano.fake.contexts, [""])
        XCTAssertEqual(text, "Kubernetes, PostgreSQL")
        XCTAssertFalse(echoed)
    }

    // MARK: Switching

    /// Settings whose models never download: Qwen is on disk, Nano not yet; `runtimes` by repo.
    private var runtimes: [String: FakeSpeechRuntime] = [:]
    private func settingsWithModels() -> AppSettings {
        var models: [String: LocalSpeechModel] = [:]
        return AppSettings(defaults: makeDefaults(self), secrets: InMemorySecretStore(), customSetupsFile: noCustomSetups,
                           learned: noLearnedPrompts(self), localModel: { [unowned self] id in
            if let model = models[id] { return model }
            let runtime = FakeSpeechRuntime()
            if !CohereNano.isNano(id) { runtime.directory = URL(fileURLWithPath: "/tmp/fake-model") }
            runtimes[id] = runtime
            let model = LocalSpeechModel(repo: id, runtime: runtime)
            models[id] = model
            return model
        })
    }

    func testTurningOnUnloadsQwenAndGetsNanoReady() async throws {
        let settings = settingsWithModels()
        let switcher = OnDeviceSpeechSwitch(settings: settings)
        let qwenModel = settings.localModelNamed(qwen)
        try await qwenModel.prepare().value
        XCTAssertEqual(qwenModel.state, .ready)

        settings.onDeviceSpeech = .nano
        switcher.settingsChanged()
        XCTAssertEqual(qwenModel.state, .onDisk, "Qwen's 2.6 GB given back")
        let nano = settings.localModelNamed(CohereNano.repo)
        try await nano.prepare().value  // joins what the switch started
        XCTAssertEqual(runtimes[CohereNano.repo]?.log, ["download", "load"], "Nano downloaded at once, with the Settings row's progress")
        XCTAssertEqual(nano.state, .ready)
        XCTAssertEqual(runtimes[qwen]?.log, ["load", "unload"])

        switcher.settingsChanged()  // another setting changed: nothing happens
        XCTAssertEqual(nano.state, .ready)

        settings.onDeviceSpeech = .qwen
        switcher.settingsChanged()
        XCTAssertEqual(nano.state, .onDisk, "Nano unloaded when switched back")
        try await qwenModel.prepare().value
        XCTAssertEqual(qwenModel.state, .ready, "and Qwen loaded again")
        XCTAssertEqual(runtimes[qwen]?.log, ["load", "unload", "load"])
        XCTAssertEqual(runtimes[CohereNano.repo]?.log.last, "unload")
    }

    func testAutoKeepsBothReadyAndLeavingItFreesTheOneNotUsed() async throws {
        let settings = settingsWithModels()
        let switcher = OnDeviceSpeechSwitch(settings: settings)
        let qwenModel = settings.localModelNamed(qwen), nano = settings.localModelNamed(CohereNano.repo)
        try await qwenModel.prepare().value

        settings.onDeviceSpeech = .auto
        switcher.settingsChanged()
        try await nano.prepare().value
        try await qwenModel.prepare().value
        XCTAssertEqual([nano.state, qwenModel.state], [.ready, .ready], "both loaded and warm")
        XCTAssertEqual(runtimes[qwen]?.log, ["load"], "Qwen kept, not reloaded")

        settings.onDeviceSpeech = .nano
        switcher.settingsChanged()
        XCTAssertEqual([nano.state, qwenModel.state], [.ready, .onDisk], "Nano only: Qwen freed")

        settings.onDeviceSpeech = .auto
        switcher.settingsChanged()
        try await qwenModel.prepare().value
        settings.onDeviceSpeech = .qwen
        switcher.settingsChanged()
        XCTAssertEqual([nano.state, qwenModel.state], [.onDisk, .ready], "Qwen only: Nano freed")
    }

    func testOnACloudSetupOnlyNanoIsFreed() async throws {
        let settings = settingsWithModels()
        settings.setup = try XCTUnwrap(settings.setups.first { $0.localModelID == nil })
        let switcher = OnDeviceSpeechSwitch(settings: settings)
        let qwenModel = settings.localModelNamed(qwen)
        try await qwenModel.prepare().value
        settings.onDeviceSpeech = .nano
        switcher.settingsChanged()
        XCTAssertEqual(qwenModel.state, .ready, "not the setup in use: left as it was")
        let nano = settings.localModelNamed(CohereNano.repo)
        XCTAssertEqual(nano.state, .notDownloaded, "nothing downloaded for a setup not in use")
        try await nano.prepare().value
        settings.onDeviceSpeech = .qwen
        switcher.settingsChanged()
        XCTAssertEqual(nano.state, .onDisk, "a choice without Nano always frees it")
    }

    /// Waits (briefly) until the model is downloading.
    private func untilDownloading(_ model: LocalSpeechModel) async throws {
        for _ in 0..<200 where !model.isDownloading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(model.isDownloading)
    }

    func testUnloadWhileLoadingUnloadsOnceLoaded() async throws {
        let runtime = FakeSpeechRuntime()
        runtime.holdDownload = true
        let model = LocalSpeechModel(repo: CohereNano.repo, runtime: runtime)
        model.prepare()
        try await untilDownloading(model)
        let unloading = try XCTUnwrap(model.unload())
        runtime.finishDownload()
        await unloading.value
        XCTAssertEqual(model.state, .onDisk)
        XCTAssertEqual(runtime.log, ["download", "load", "unload"])
    }

    /// Switched on and back off while it loads: the model is wanted again, so it stays.
    func testWantedAgainWhileLoadingIsKept() async throws {
        let runtime = FakeSpeechRuntime()
        runtime.holdDownload = true
        let model = LocalSpeechModel(repo: CohereNano.repo, runtime: runtime)
        model.prepare()
        try await untilDownloading(model)
        let unloading = try XCTUnwrap(model.unload())
        let preparing = model.prepare()
        runtime.finishDownload()
        try await preparing.value
        await unloading.value
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(runtime.log, ["download", "load"])
    }

    /// Switched mid-dictation: nothing happens until the dictation is done.
    func testASwitchMidDictationWaitsUntilItsDone() async throws {
        let settings = settingsWithModels()
        var busy = true
        let switcher = OnDeviceSpeechSwitch(settings: settings, isBusy: { busy })
        let qwenModel = settings.localModelNamed(qwen)
        try await qwenModel.prepare().value
        settings.onDeviceSpeech = .nano
        switcher.settingsChanged()
        XCTAssertEqual(qwenModel.state, .ready, "the dictation keeps Qwen")
        busy = false
        switcher.settingsChanged()  // the dictation is done (onIdle)
        XCTAssertEqual(qwenModel.state, .onDisk)
        try await settings.localModelNamed(CohereNano.repo).prepare().value
        XCTAssertEqual(settings.localModelNamed(CohereNano.repo).state, .ready)
    }

    // MARK: Settings

    func testExperimentalPickerSwitchesTheModelRows() throws {
        let settings = makeSettings(self)
        let hosted = hostSettings(makeServices(self, settings: settings))
        XCTAssertTrue(hosted.allText.contains("Nano: faster, worse on Chinese and mixed speech; no context words."), hosted.allText)
        let picker = try XCTUnwrap(hosted.element(id: "setting.On-device speech"))
        XCTAssertTrue(picker.text.contains("Qwen only"), picker.text)
        XCTAssertTrue(hosted.allText.contains("2.5 GB from Hugging Face"))
        XCTAssertFalse(hosted.allText.contains("On-device model for Chinese"))

        // SwiftUI draws the menu picker itself (no NSPopUpButton to drive offscreen): set the
        // choice as the menu would, and check the picker and the rows follow it.
        settings.onDeviceSpeech = .nano
        hosted.settle()
        XCTAssertTrue(try XCTUnwrap(hosted.element(id: "setting.On-device speech")).text.contains("Nano only"))
        XCTAssertTrue(hosted.allText.contains("570 MB from Hugging Face"), "the Speech model row shows Nano: \(hosted.allText)")
        XCTAssertFalse(hosted.allText.contains("On-device model for Chinese"))

        settings.onDeviceSpeech = .auto
        hosted.settle()
        XCTAssertTrue(try XCTUnwrap(hosted.element(id: "setting.On-device speech")).text.contains("Auto route"))
        XCTAssertTrue(hosted.allText.contains("570 MB from Hugging Face"))
        XCTAssertTrue(hosted.allText.contains("On-device model for Chinese"), "Auto: Qwen's row too")
        XCTAssertNotNil(hosted.element(id: "setting.On-device model for Chinese"))
    }

    // MARK: Auto route

    /// Nano (no context, like the real one) and Qwen, both on disk, answering `nanoSays`/`qwenSays`.
    private func routeModels(nanoSays: String, qwenSays: Result<String, Error> = .success("帮我 build 一下"))
        -> (nano: LocalSpeechModel, qwen: LocalSpeechModel, nanoRuntime: NoContextRuntime, qwenRuntime: FakeSpeechRuntime) {
        let nanoRuntime = NoContextRuntime()
        nanoRuntime.fake.directory = URL(fileURLWithPath: "/tmp/fake-model")
        nanoRuntime.fake.text = nanoSays
        let qwenRuntime = FakeSpeechRuntime()
        qwenRuntime.directory = URL(fileURLWithPath: "/tmp/fake-model")
        qwenRuntime.answers = [qwenSays]
        return (LocalSpeechModel(repo: CohereNano.repo, runtime: nanoRuntime), LocalSpeechModel(repo: qwen, runtime: qwenRuntime),
                nanoRuntime, qwenRuntime)
    }

    func testEnglishStaysWithNano() async throws {
        let m = routeModels(nanoSays: "Deploy it to staging.")
        let result = try await OnDeviceRoute.transcribe(wav: wav(), nano: m.nano, qwen: m.qwen, context: SpeechContext(words: ["Kubernetes"]))
        XCTAssertEqual(result.text, "Deploy it to staging.")
        XCTAssertEqual(result.answer, ModelAnswer(main: "local:" + CohereNano.repo))
        XCTAssertEqual(m.qwenRuntime.log, [], "Qwen not asked")
    }

    func testChineseGoesToQwenWithTheContextWords() async throws {
        let m = routeModels(nanoSays: "帮我 build 一夏")
        let context = SpeechContext(words: ["Kubernetes", "PostgreSQL"])
        let result = try await OnDeviceRoute.transcribe(wav: wav(), nano: m.nano, qwen: m.qwen, context: context)
        XCTAssertEqual(result.text, "帮我 build 一下", "Qwen's text")
        XCTAssertEqual(result.answer, ModelAnswer(main: "local:" + qwen, routedFrom: "local:" + CohereNano.repo))
        XCTAssertEqual(m.nanoRuntime.fake.contexts, [""], "no context words for Nano")
        XCTAssertEqual(m.qwenRuntime.contexts, [context.prompt], "context words only to Qwen")
    }

    func testOnlyChineseCharactersRoute() {
        XCTAssertTrue(PolishGuard.hasCJK("ok 好"))
        XCTAssertFalse(PolishGuard.hasCJK("café, naïve — “quotes” ½"), "accents and punctuation stay with Nano")
        XCTAssertFalse(PolishGuard.hasCJK("カタカナ"), "kana alone: U+3400–U+9FFF only, as PolishGuard")
    }

    func testQwenFailingKeepsNanosTextAndLogsIt() async throws {
        struct Broken: LocalizedError { var errorDescription: String? { "model broke" } }
        let m = routeModels(nanoSays: "帮我 build 一夏", qwenSays: .failure(Broken()))
        var lines: [String] = []
        m.qwen.log = CloudLog { _, line in lines.append(line) }
        let result = try await OnDeviceRoute.transcribe(wav: wav(), nano: m.nano, qwen: m.qwen, context: .none)
        XCTAssertEqual(result.text, "帮我 build 一夏", "the dictation isn't lost")
        XCTAssertEqual(result.answer.main, "local:" + CohereNano.repo)
        XCTAssertNil(result.answer.routedFrom)
        XCTAssertEqual(result.answer.failures, [.init(model: "local:" + qwen, message: "model broke")])
        XCTAssertTrue(lines.contains { $0.contains("Qwen failed (model broke); using Nano's text") }, "\(lines)")
    }

    /// Qwen not downloaded yet: Nano's text at once, not after a 2.5 GB download (which goes on).
    func testQwenNotDownloadedKeepsNanosTextWithoutWaiting() async throws {
        let m = routeModels(nanoSays: "帮我 build 一夏")
        let qwenRuntime = FakeSpeechRuntime()  // nothing on disk
        qwenRuntime.holdDownload = true  // a download that would take minutes
        let qwenModel = LocalSpeechModel(repo: qwen, runtime: qwenRuntime)
        let result = try await OnDeviceRoute.transcribe(wav: wav(), nano: m.nano, qwen: qwenModel, context: .none)
        XCTAssertEqual(result.text, "帮我 build 一夏")
        XCTAssertEqual(result.answer.main, "local:" + CohereNano.repo)
        XCTAssertEqual(result.answer.failures?.first?.model, "local:" + qwen)
        XCTAssertFalse(qwenRuntime.log.contains("transcribe"))
        try await untilDownloading(qwenModel)  // the download goes on, for next time
        qwenRuntime.finishDownload()
    }

    func testQwenStillDownloadingKeepsNanosText() async throws {
        let m = routeModels(nanoSays: "帮我 build 一夏")
        let qwenRuntime = FakeSpeechRuntime()
        qwenRuntime.holdDownload = true
        let qwenModel = LocalSpeechModel(repo: qwen, runtime: qwenRuntime)
        qwenModel.prepare()
        try await untilDownloading(qwenModel)
        let result = try await OnDeviceRoute.transcribe(wav: wav(), nano: m.nano, qwen: qwenModel, context: .none)
        XCTAssertEqual(result.text, "帮我 build 一夏")
        XCTAssertEqual(qwenRuntime.log, ["download"])
        qwenRuntime.finishDownload()
    }

    /// Through the app's own engine: what History and the kept recording are told.
    private func autoEngine(nanoSays: String) -> (LocalEngine, RecordingArchive) {
        let m = routeModels(nanoSays: nanoSays)
        let engine = LocalEngine(model: m.nano)
        engine.routeTo = m.qwen
        let archive = RecordingArchive(directory: makeTempURL(self, "Recordings"))
        engine.archive = archive
        XCTAssertTrue(engine.beginRecording())
        feedSpeech(engine)
        return (engine, archive)
    }

    private func keptInfo(_ archive: RecordingArchive) -> RecordingInfo? {
        waitUntil { archive.infos.count == 1 }
        return archive.infos.first
    }

    func testTheEngineLabelsARoutedDictationForHistoryAndTheRecording() throws {
        let (engine, archive) = autoEngine(nanoSays: "帮我 build 一夏")
        XCTAssertEqual(stopAndWait(engine).text, "帮我 build 一下")
        XCTAssertEqual(engine.lastAnswer, ModelAnswer(main: "local:" + qwen, routedFrom: "local:" + CohereNano.repo))
        let info = try XCTUnwrap(keptInfo(archive))
        XCTAssertEqual(info.model, "local:" + qwen)
        XCTAssertEqual(info.routedFrom, "local:" + CohereNano.repo)
        XCTAssertEqual(info.transcript, "帮我 build 一下")
    }

    func testTheEngineLabelsAnEnglishDictationNano() throws {
        let (engine, archive) = autoEngine(nanoSays: "Deploy it.")
        XCTAssertEqual(stopAndWait(engine).text, "Deploy it.")
        XCTAssertEqual(engine.lastAnswer, ModelAnswer(main: "local:" + CohereNano.repo))
        let info = try XCTUnwrap(keptInfo(archive))
        XCTAssertEqual(info.model, "local:" + CohereNano.repo)
        XCTAssertNil(info.routedFrom)
    }

    func testHistorysHoverCardSaysItWasRouted() {
        let row = RecentLatency.Row(id: UUID(), date: Date(), speaking: 4, transcribing: 0.62, polishing: nil,
                                    transcribedBy: ModelAnswer(main: "local:" + qwen, routedFrom: "local:" + CohereNano.repo))
        XCTAssertTrue(row.details.contains("Transcribing 0.6 s, Qwen3-ASR-1.7B-8bit · on this Mac (routed from cohere-transcribe-2.0-nano-8bit · on this Mac: heard Chinese)"),
                      row.details)
        let plain = RecentLatency.Row(id: UUID(), date: Date(), speaking: 4, transcribing: 0.2, polishing: nil,
                                      transcribedBy: ModelAnswer(main: "local:" + CohereNano.repo))
        XCTAssertTrue(plain.details.contains("Transcribing 0.2 s, cohere-transcribe-2.0-nano-8bit · on this Mac\n")
                      || plain.details.hasSuffix("Transcribing 0.2 s, cohere-transcribe-2.0-nano-8bit · on this Mac"), plain.details)
    }

    func testOldHistoryAndRecordingsWithoutTheFieldStillRead() throws {
        let answer = try JSONDecoder().decode(ModelAnswer.self, from: Data(#"{"main":"local:x","byBackup":false}"#.utf8))
        XCTAssertNil(answer.routedFrom)
        let routed = ModelAnswer(main: "local:q", routedFrom: "local:n")
        XCTAssertEqual(try JSONDecoder().decode(ModelAnswer.self, from: JSONEncoder().encode(routed)), routed)
    }

    // MARK: Splitting long audio

    func testUpTo35SecondsIsOnePiece() {
        XCTAssertEqual(CohereNanoChunks.ends([Float](repeating: 0.1, count: 16_000)), [16_000])
        XCTAssertEqual(CohereNanoChunks.ends([Float](repeating: 0.1, count: 35 * 16_000)), [35 * 16_000])
        XCTAssertEqual(CohereNanoChunks.ends([]), [])
    }

    func testLongAudioIsCutAtTheQuietestTenthOfASecondInTheLastFive() {
        var samples = [Float](repeating: 0.3, count: 50 * 16_000)
        let quiet = 33 * 16_000  // a 0.1 s window, on the 0.1 s grid that starts 5 s before 35 s
        for i in quiet..<(quiet + 1_600) { samples[i] = 0.01 }
        XCTAssertEqual(CohereNanoChunks.ends(samples), [quiet, 50 * 16_000])
    }

    func testEvenLoudnessCutsAtTheFirstWindowAndEveryPieceStaysUnder35Seconds() {
        let samples = [Float](repeating: 0.2, count: 100 * 16_000)
        let ends = CohereNanoChunks.ends(samples)
        XCTAssertEqual(ends.first, 30 * 16_000, "a tie: the first window, as Python's min picks")
        XCTAssertEqual(ends.last, samples.count)
        for (start, end) in zip([0] + ends, ends) { XCTAssertLessThanOrEqual(end - start, 35 * 16_000) }
        XCTAssertEqual(ends, [480_000, 960_000, 1_440_000, 1_600_000])
    }

    func testTheQuietestWindowNeverIncludesTheLastTenth() {
        // Python's candidates stop a window short of the 35 s mark.
        var samples = [Float](repeating: 0.3, count: 40 * 16_000)
        for i in (35 * 16_000 - 1_600)..<(35 * 16_000) { samples[i] = 0 }
        XCTAssertEqual(CohereNanoChunks.ends(samples).first, 30 * 16_000)
    }

    // MARK: Joining pieces

    func testChineseIsJoinedWithoutSpacesEnglishAndMixedWithLatinMostlyWithSpaces() {
        XCTAssertEqual(CohereNanoChunks.join(["我们把集群升级了。", "延迟也涨了很多。"]), "我们把集群升级了。延迟也涨了很多。")
        XCTAssertEqual(CohereNanoChunks.join(["Can you ask Priya?", "Let's circle back."]), "Can you ask Priya? Let's circle back.")
        XCTAssertEqual(CohereNanoChunks.join(["帮我build一个", "然后push到repository里"]), "帮我build一个 然后push到repository里",
                       "more Latin letters than Chinese characters")
        XCTAssertEqual(CohereNanoChunks.join(["只有一段"]), "只有一段")
        XCTAssertTrue(CohereNanoChunks.isChineseOrJapanese("ひらがなとカタカナ"))
        XCTAssertFalse(CohereNanoChunks.isChineseOrJapanese("123 ... !"), "no letters")
    }

    // MARK: Tokens

    private func tokenizer() throws -> CohereNanoTokenizer {
        try CohereNanoTokenizer(json: Data("""
            {"added_tokens": [{"id": 3, "content": "<|endoftext|>", "special": true},
                              {"id": 5, "content": "<|pnc|>", "special": true}],
             "model": {"type": "BPE", "vocab": {"<unk>": 0, "▁Hello": 10, "▁world": 11, ",": 12, "<0xE4>": 20, "<0xBD>": 21,
                                                "<0xA0>": 22, "好": 23, "<0xFF>": 24}}}
            """.utf8))
    }

    func testDecodesPiecesBytesAndSkipsSpecialTokens() throws {
        let tokens = try tokenizer()
        XCTAssertEqual(tokens.id("<|pnc|>"), 5)
        XCTAssertNil(tokens.id("<|nope|>"))
        XCTAssertEqual(tokens.decode([5, 10, 12, 11, 3]), "Hello, world", "▁ is a space; the first one dropped")
        XCTAssertEqual(tokens.decode([20, 21, 22, 23]), "你好", "byte pieces are UTF-8")
        XCTAssertEqual(tokens.decode([24, 10]), "\u{FFFD} Hello", "a byte that isn't UTF-8")
    }

    // MARK: The real model (./test.sh --local)

    /// Nano on this Mac's GPU through the app's own `LocalEngine.stop()`: English, Chinese, mixed,
    /// and a 50 s recording (two bench clips back to back) that's cut into two pieces. The first
    /// run downloads it (570 MB) to where the app keeps it.
    func testLiveNanoHearsEnglishChineseMixedAndLongRecordings() throws {
        guard ProcessInfo.processInfo.environment["LIVE_LOCAL_MODEL"] == "1" else {
            throw XCTSkip("set LIVE_LOCAL_MODEL=1 (./test.sh --local) to run")
        }
        let model = LocalSpeechModel.named(CohereNano.repo)
        let loaded = expectation(description: "downloaded and loaded")
        let started = Date()
        Task {
            do { try await model.prepare().value } catch { XCTFail("\(error)") }
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 1800)
        XCTAssertEqual(model.state, .ready)
        print("[local] Nano downloaded (if needed), loaded and warmed up in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        let bench = benchFolder.appendingPathComponent("audio")
        let long = makeTempURL(self, "long.wav")
        try concatenate([bench.appendingPathComponent("long-english-01.wav"), bench.appendingPathComponent("long-mixed-01.wav")], to: long)
        let clips: [(URL, [String])] = [
            (bench.appendingPathComponent("english-01.wav"), ["notes", "meeting"]),
            (bench.appendingPathComponent("chinese-01.wav"), ["天气", "公园"]),
            (bench.appendingPathComponent("mixed-01.wav"), ["帮我", "build", "push", "repository"]),
            (long, ["kubernetes", "dashboard", "postgresql", "retention"]),
        ]
        for (wav, heard) in clips {
            let clip = wav.deletingPathExtension().lastPathComponent
            let engine = LocalEngine(model: model)
            engine.context = SpeechContext(words: ["Priyanka", "Kubernetes"])  // not used: Nano takes none
            XCTAssertTrue(engine.beginRecording())
            XCTAssertTrue(LatencyRunner.read(wav, into: engine.record))
            let started = Date()
            let result = stopAndWait(engine, timeout: 30)
            let seconds = Date().timeIntervalSince(started)
            XCTAssertNil(result.error, clip)
            let text = result.text ?? ""
            print("[local] Nano \(clip): \(String(format: "%.2f", seconds)) s — \(text)")
            for word in heard { XCTAssertTrue(text.lowercased().contains(word), "\(clip): \(text)") }
            XCTAssertLessThan(seconds, clip == "long" ? 4 : 2, "\(clip): stop to text")
            XCTAssertEqual(engine.lastAnswer, ModelAnswer(main: "local:mlx-community/cohere-transcribe-2.0-nano-8bit"))
        }
        // Switching back gives the memory back.
        let unloading = try XCTUnwrap(model.unload())
        let unloaded = expectation(description: "unloaded")
        Task { await unloading.value; unloaded.fulfill() }
        wait(for: [unloaded], timeout: 5)
        XCTAssertEqual(model.state, .onDisk)
    }

    /// Auto route through the app's own `LocalEngine.stop()`, with both real models: English stays
    /// with Nano, mixed goes on to Qwen; and the same clips with Qwen alone, for the stop-to-text.
    func testLiveAutoRouteKeepsEnglishWithNanoAndSendsMixedToQwen() throws {
        guard ProcessInfo.processInfo.environment["LIVE_LOCAL_MODEL"] == "1" else {
            throw XCTSkip("set LIVE_LOCAL_MODEL=1 (./test.sh --local) to run")
        }
        let nano = LocalSpeechModel.named(CohereNano.repo), qwenModel = LocalSpeechModel.named(qwen)
        let loaded = expectation(description: "both downloaded and loaded")
        Task {
            do { try await nano.prepare().value; try await qwenModel.prepare().value } catch { XCTFail("\(error)") }
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 1800)
        XCTAssertEqual([nano.state, qwenModel.state], [.ready, .ready])
        let bench = benchFolder.appendingPathComponent("audio")
        let nanoName = "local:" + CohereNano.repo, qwenName = "local:" + qwen
        let clips: [(String, routed: Bool, heard: [String])] = [
            ("english-01", false, ["notes", "meeting"]),
            ("english-02", false, []),
            ("english-03", false, []),
            ("mixed-01", true, ["帮我", "build", "push"]),
            ("mixed-02", true, []),
            ("mixed-03", true, []),
        ]
        func run(_ clip: String, routeTo: LocalSpeechModel?) -> (text: String, seconds: Double, answer: ModelAnswer?) {
            let engine = LocalEngine(model: routeTo == nil ? qwenModel : nano)
            engine.routeTo = routeTo
            engine.context = SpeechContext(words: ["Priyanka", "Kubernetes"])
            XCTAssertTrue(engine.beginRecording())
            XCTAssertTrue(LatencyRunner.read(bench.appendingPathComponent(clip + ".wav"), into: engine.record))
            let started = Date()
            let result = stopAndWait(engine, timeout: 30)
            XCTAssertNil(result.error, clip)
            return (result.text ?? "", Date().timeIntervalSince(started), engine.lastAnswer)
        }
        for (clip, routed, heard) in clips {
            let auto = run(clip, routeTo: qwenModel)
            let alone = run(clip, routeTo: nil)
            print("[local] Auto \(clip): \(String(format: "%.2f", auto.seconds)) s (\(routed ? "routed to Qwen" : "Nano")) vs Qwen only "
                  + "\(String(format: "%.2f", alone.seconds)) s — \(auto.text)")
            fflush(stdout)
            for word in heard { XCTAssertTrue(auto.text.lowercased().contains(word), "\(clip): \(auto.text)") }
            XCTAssertEqual(auto.answer, routed ? ModelAnswer(main: qwenName, routedFrom: nanoName) : ModelAnswer(main: nanoName), clip)
            if routed { XCTAssertEqual(auto.text, alone.text, "\(clip): routed, Qwen's own text") }
            XCTAssertLessThan(auto.seconds, 3, "\(clip): stop to text")
        }
    }

    /// 16 kHz mono WAVs, one after the other.
    private func concatenate(_ wavs: [URL], to url: URL) throws {
        let samples = try wavs.flatMap(LocalSpeechModel.samples)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                                                               AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16],
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
}
