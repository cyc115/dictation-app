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

    func testOffByDefaultAndRemembered() {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        XCTAssertFalse(settings.cohereNano)
        settings.cohereNano = true
        XCTAssertTrue(makeSettings(self, defaults: defaults).cohereNano)
        XCTAssertTrue(settings.entries.contains { $0.name == "cohereNano" && $0.isOnOff }, "`DictationApp settings set cohereNano on`")
    }

    func testOffTheOnDeviceSetupKeepsQwen() {
        let settings = makeSettings(self)
        XCTAssertEqual(settings.localModel(qwen).repo, qwen)
        XCTAssertEqual(CohereNano.repo(for: qwen, on: false), qwen)
    }

    func testOnTheOnDeviceSetupGetsNano() {
        let settings = makeSettings(self)
        settings.cohereNano = true
        XCTAssertEqual(settings.localModel(qwen).repo, "mlx-community/cohere-transcribe-2.0-nano-8bit")
        XCTAssertEqual(settings.localModel(qwen).name, "local:mlx-community/cohere-transcribe-2.0-nano-8bit", "History names it")
    }

    func testOnACustomSetupsModelIsKept() {
        let settings = makeSettings(self)
        settings.cohereNano = true
        XCTAssertEqual(settings.localModel("mlx-community/Qwen3-ASR-0.6B-8bit").repo, "mlx-community/Qwen3-ASR-0.6B-8bit")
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
        let switcher = CohereNanoSwitch(settings: settings)
        let qwenModel = settings.localModelNamed(qwen)
        try await qwenModel.prepare().value
        XCTAssertEqual(qwenModel.state, .ready)

        settings.cohereNano = true
        switcher.settingsChanged()
        XCTAssertEqual(qwenModel.state, .onDisk, "Qwen's 2.6 GB given back")
        let nano = settings.localModelNamed(CohereNano.repo)
        try await nano.prepare().value  // joins what the switch started
        XCTAssertEqual(runtimes[CohereNano.repo]?.log, ["download", "load"], "Nano downloaded at once, with the Settings row's progress")
        XCTAssertEqual(nano.state, .ready)
        XCTAssertEqual(runtimes[qwen]?.log, ["load", "unload"])

        switcher.settingsChanged()  // another setting changed: nothing happens
        XCTAssertEqual(nano.state, .ready)

        settings.cohereNano = false
        switcher.settingsChanged()
        XCTAssertEqual(nano.state, .onDisk, "Nano unloaded when switched back")
        try await qwenModel.prepare().value
        XCTAssertEqual(qwenModel.state, .ready, "and Qwen loaded again")
        XCTAssertEqual(runtimes[qwen]?.log, ["load", "unload", "load"])
        XCTAssertEqual(runtimes[CohereNano.repo]?.log.last, "unload")
    }

    func testOnACloudSetupOnlyNanoIsFreed() async throws {
        let settings = settingsWithModels()
        settings.setup = try XCTUnwrap(settings.setups.first { $0.localModelID == nil })
        let switcher = CohereNanoSwitch(settings: settings)
        let qwenModel = settings.localModelNamed(qwen)
        try await qwenModel.prepare().value
        settings.cohereNano = true
        switcher.settingsChanged()
        XCTAssertEqual(qwenModel.state, .ready, "not the setup in use: left as it was")
        let nano = settings.localModelNamed(CohereNano.repo)
        XCTAssertEqual(nano.state, .notDownloaded, "nothing downloaded for a setup not in use")
        try await nano.prepare().value
        settings.cohereNano = false
        switcher.settingsChanged()
        XCTAssertEqual(nano.state, .onDisk, "turning it off always frees Nano")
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
        let switcher = CohereNanoSwitch(settings: settings, isBusy: { busy })
        let qwenModel = settings.localModelNamed(qwen)
        try await qwenModel.prepare().value
        settings.cohereNano = true
        switcher.settingsChanged()
        XCTAssertEqual(qwenModel.state, .ready, "the dictation keeps Qwen")
        busy = false
        switcher.settingsChanged()  // the dictation is done (onIdle)
        XCTAssertEqual(qwenModel.state, .onDisk)
        try await settings.localModelNamed(CohereNano.repo).prepare().value
        XCTAssertEqual(settings.localModelNamed(CohereNano.repo).state, .ready)
    }

    // MARK: Settings

    func testExperimentalToggleSwitchesTheModelAndItsSizes() throws {
        let defaults = makeDefaults(self)
        let settings = makeSettings(self, defaults: defaults)
        let hosted = hostSettings(makeServices(self, settings: settings))
        XCTAssertTrue(hosted.allText.contains("Faster, worse on Chinese and mixed speech; no context words."), hosted.allText)
        XCTAssertTrue(hosted.allText.contains("2.5 GB from Hugging Face"))
        let toggle = try XCTUnwrap(hosted.element(id: "setting.Cohere Transcribe Nano for On-device"))
        XCTAssertTrue(hosted.click(toggle))
        hosted.settle()
        XCTAssertTrue(settings.cohereNano)
        XCTAssertTrue(makeSettings(self, defaults: defaults).cohereNano, "remembered")
        XCTAssertTrue(hosted.allText.contains("570 MB from Hugging Face"), "the Speech model row shows Nano: \(hosted.allText)")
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
