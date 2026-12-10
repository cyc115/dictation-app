import XCTest
@testable import DictationKit

/// Max Speed hears with Nano and sends what has Chinese in it to Qwen; the early look decides that
/// while you speak, so a Chinese dictation waits for Qwen alone, not Nano then Qwen.
@MainActor
final class MaxSpeedRouteTests: XCTestCase {
    private func model(_ repo: String, text: String) -> (LocalSpeechModel, FakeSpeechRuntime) {
        let runtime = FakeSpeechRuntime()
        runtime.directory = URL(fileURLWithPath: "/tmp/fake-model")
        runtime.text = text
        let model = LocalSpeechModel(repo: repo, runtime: runtime)
        model.onBattery = { false }
        return (model, runtime)
    }

    private func transcribes(_ runtime: FakeSpeechRuntime) -> Int { runtime.log.filter { $0 == "transcribe" }.count }

    /// An engine like Max Speed's: Nano, routing to Qwen, looking every 10 ms.
    private func engine(nanoHears: String) -> (LocalEngine, nano: FakeSpeechRuntime, qwen: FakeSpeechRuntime) {
        let (nano, nanoRuntime) = model(CohereNano.repo, text: nanoHears)
        let (qwen, qwenRuntime) = model(DictationSetup.onDevice.localModelID!, text: " 帮我 build 一下 ")
        let engine = LocalEngine(model: nano)
        engine.routeTo = qwen
        engine.lookInterval = 0.01
        return (engine, nanoRuntime, qwenRuntime)
    }

    func testMaxSpeedRoutesToQwenOnlyOnceItIsDownloaded() {
        let qwen = LocalSpeechModel(repo: DictationSetup.onDevice.localModelID!, runtime: FakeSpeechRuntime())
        let settings = makeSettings(self, localModel: qwen)
        XCTAssertNil(settings.routeModel(CohereNano.repo), "no 2.5 GB download of its own")
        (qwen.runtime as! FakeSpeechRuntime).directory = URL(fileURLWithPath: "/tmp/fake-model")
        XCTAssertEqual(settings.routeModel(CohereNano.repo)?.repo, DictationSetup.onDevice.localModelID)
        XCTAssertNil(settings.routeModel(DictationSetup.onDevice.localModelID!), "Offline: only with Auto chosen")
    }

    func testChineseHeardWhileSpeakingGoesStraightToQwen() throws {
        let (engine, nano, qwen) = engine(nanoHears: "我也碎說在")
        XCTAssertTrue(engine.beginRecording())
        engine.startLooking()
        feedSpeech(engine, seconds: 4)  // one 3 s window
        waitUntil { self.transcribes(nano) == 1 }
        spinRunLoop(0.05)
        let result = stopAndWait(engine)
        XCTAssertEqual(result.text, "帮我 build 一下")
        XCTAssertEqual(transcribes(nano), 1, "only the early look: no full pass by Nano")
        XCTAssertEqual(transcribes(qwen), 1)
        XCTAssertEqual(engine.lastAnswer, ModelAnswer(main: "local:" + DictationSetup.onDevice.localModelID!,
                                                      routedFrom: "local:" + CohereNano.repo))
    }

    func testEnglishStaysWithNano() throws {
        let (engine, nano, qwen) = engine(nanoHears: "hello there")
        XCTAssertTrue(engine.beginRecording())
        engine.startLooking()
        feedSpeech(engine, seconds: 6)  // two windows
        waitUntil { self.transcribes(nano) == 2 }
        let result = stopAndWait(engine)
        XCTAssertEqual(result.text, "hello there")
        XCTAssertEqual(transcribes(nano), 3, "two looks, then the whole dictation")
        XCTAssertEqual(transcribes(qwen), 0)
        XCTAssertEqual(engine.lastAnswer, ModelAnswer(main: "local:" + CohereNano.repo))
    }

    func testAShortDictationIsRoutedAfterNanosPass() throws {
        let (engine, nano, qwen) = engine(nanoHears: "你好")
        XCTAssertTrue(engine.beginRecording())
        engine.startLooking()
        feedSpeech(engine, seconds: 1)  // under one window: no look
        spinRunLoop(0.05)
        XCTAssertEqual(stopAndWait(engine).text, "帮我 build 一下")
        XCTAssertEqual(transcribes(nano), 1, "the whole dictation, which has Chinese")
        XCTAssertEqual(transcribes(qwen), 1)
    }

    func testQwenFailingAfterTheEarlyLookFallsBackToNano() throws {
        let (engine, nano, qwen) = engine(nanoHears: "你好")
        qwen.error = LocalSpeechError.notLoaded
        XCTAssertTrue(engine.beginRecording())
        engine.startLooking()
        feedSpeech(engine, seconds: 4)
        waitUntil { self.transcribes(nano) == 1 }
        spinRunLoop(0.05)
        let result = stopAndWait(engine)
        XCTAssertEqual(result.text, "你好", "Nano's own text")
        XCTAssertEqual(transcribes(nano), 2, "the look, then the whole dictation once Qwen failed")
        XCTAssertEqual(engine.lastAnswer?.main, "local:" + CohereNano.repo)
        XCTAssertEqual(engine.lastAnswer?.failures?.map(\.model), ["local:" + DictationSetup.onDevice.localModelID!])
    }

    func testCancelStopsLooking() {
        let (engine, nano, _) = engine(nanoHears: "hello")
        XCTAssertTrue(engine.beginRecording())
        engine.startLooking()
        engine.cancel()
        feedSpeech(engine, seconds: 4)
        spinRunLoop(0.1)
        XCTAssertEqual(transcribes(nano), 0)
    }

    func testOnlyARoutingEngineKeepsTheAudioInMemory() {
        let (engine, _, _) = engine(nanoHears: "hello")
        XCTAssertTrue(engine.keepsSamples)
        engine.routeTo = nil
        XCTAssertFalse(engine.keepsSamples)
        XCTAssertTrue(engine.beginRecording())
        feedSpeech(engine, seconds: 1)
        XCTAssertEqual(engine.recordings.current?.samples(from: 0, count: 100).total, 0)
        engine.cancel()
    }
}
