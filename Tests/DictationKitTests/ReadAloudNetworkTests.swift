import XCTest
@testable import DictationKit

/// Answers voice requests with binary PCM, headers and a status, in the parts given (as a stream
/// arrives), so `OpenRouterVoice` is tested without the network.
final class VoiceStubProtocol: URLProtocol {
    struct Reply {
        var status = 200
        var headers = ["Content-Type": "audio/pcm;rate=24000;channels=1", "X-Generation-Id": "gen-abc"]
        var parts: [Data] = []
    }

    nonisolated(unsafe) static var reply = Reply()
    nonisolated(unsafe) static var sent: [URLRequest] = []

    static func session() -> URLSession {
        sent = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VoiceStubProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.sent.append(request)
        let reply = Self.reply
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!,
                            cacheStoragePolicy: .notAllowed)
        for part in reply.parts { client?.urlProtocol(self, didLoad: part) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ReadAloudNetworkTests: XCTestCase {
    // MARK: OpenRouterVoice

    private func collect(_ stream: AsyncThrowingStream<VoicePart, Error>) async -> (parts: [VoicePart], error: Error?) {
        var parts: [VoicePart] = []
        do {
            for try await part in stream { parts.append(part) }
            return (parts, nil)
        } catch {
            return (parts, error)
        }
    }

    func testTheVoiceStreamsPCMWithTheRateFromItsHeaders() async throws {
        let lines = CloudLogTests.Lines()
        let pcm = FakeVoice.pcm(seconds: 1, rate: 22050)
        VoiceStubProtocol.reply = .init(headers: ["Content-Type": "audio/pcm;rate=22050;channels=1", "X-Generation-Id": "gen-abc"],
                                        parts: [pcm.prefix(7001), pcm.dropFirst(7001)].map { Data($0) })
        let voice = OpenRouterVoice(voice: ReadAloudConfig.english, apiKey: "k", log: lines.log, session: VoiceStubProtocol.session())
        let (parts, error) = await collect(voice.speak("Secret words."))
        XCTAssertNil(error)
        XCTAssertEqual(parts.first, .format(sampleRate: 22050, generationID: "gen-abc"))
        let audio = parts.dropFirst().reduce(Data()) { data, part in
            guard case .pcm(let bytes) = part else { return data }
            return data + bytes
        }
        XCTAssertEqual(audio, pcm, "every byte, in order, whatever the network's pieces")
        XCTAssertTrue(parts.dropFirst().dropLast().allSatisfy { if case .pcm(let d) = $0 { d.count == OpenRouterVoice.partBytes } else { false } })
        let request = try XCTUnwrap(VoiceStubProtocol.sent.first)
        XCTAssertEqual(request.url, ReadAloudConfig.speechEndpoint)
        let body = try XCTUnwrap(StubURLProtocol.body(request))
        XCTAssertEqual(body["model"] as? String, "speechify/simba-3.5")
        XCTAssertEqual(body["voice"] as? String, "beatrice_32")
        XCTAssertEqual(body["response_format"] as? String, "pcm")
        XCTAssertEqual(body["input"] as? String, "Secret words.")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        let line = try XCTUnwrap(lines.at(.info).first)
        XCTAssertTrue(line.hasPrefix("voice speechify/simba-3.5 beatrice_32: 13 chars, first byte "), line)
        XCTAssertTrue(line.contains("1.0 s of audio, generation gen-abc: ok"), line)
        XCTAssertFalse(line.contains("Secret"), "never the text")
    }

    func testAFailedVoiceCallSaysWhy() async throws {
        let lines = CloudLogTests.Lines()
        VoiceStubProtocol.reply = .init(status: 402, headers: ["Content-Type": "application/json"],
                                        parts: [Data(#"{"error":{"message":"Insufficient credits"}}"#.utf8)])
        let voice = OpenRouterVoice(voice: ReadAloudConfig.chinese, apiKey: "k", log: lines.log, session: VoiceStubProtocol.session())
        let (parts, error) = await collect(voice.speak("你好"))
        XCTAssertEqual(parts, [])
        XCTAssertEqual(error as? VoiceError, VoiceError(message: "Insufficient credits"))
        XCTAssertTrue(lines.at(.error).first?.hasSuffix(": Insufficient credits") ?? false, "\(lines.all)")
    }

    func testAnAnswerThatIsntAudioIsntPlayed() async {
        VoiceStubProtocol.reply = .init(headers: ["Content-Type": "application/json"], parts: [Data(#"{"ok":true}"#.utf8)])
        let voice = OpenRouterVoice(voice: ReadAloudConfig.english, apiKey: "k", log: CloudLog { _, _ in }, session: VoiceStubProtocol.session())
        let (parts, error) = await collect(voice.speak("Hi"))
        XCTAssertEqual(parts, [])
        XCTAssertEqual(error as? VoiceError, VoiceError(message: "not audio: application/json"))
    }

    func testTheSampleRateIsReadFromTheContentType() {
        XCTAssertEqual(OpenRouterVoice.sampleRate(contentType: "audio/pcm;rate=24000;channels=1"), 24000)
        XCTAssertEqual(OpenRouterVoice.sampleRate(contentType: "audio/pcm; channels=1; rate=16000"), 16000)
        XCTAssertNil(OpenRouterVoice.sampleRate(contentType: "audio/pcm"))
        XCTAssertNil(OpenRouterVoice.sampleRate(contentType: nil))
    }

    // MARK: SpeechCleaner

    func testCleanupAsksTheModelWithItsInstructions() async throws {
        let lines = CloudLogTests.Lines()
        let sent = SentRequests()
        let cleaner = SpeechCleaner(apiKey: "k", log: lines.log, send: { request in
            sent.add(request)
            return (Data(#"{"choices":[{"message":{"content":" About fourteen minutes. \n"}}],"usage":{"prompt_tokens":300,"completion_tokens":6,"cost":0.000123}}"#.utf8), 200)
        })
        let cleaned = await cleaner.clean("~14 min")
        XCTAssertEqual(cleaned, Cleaned(text: "About fourteen minutes.", cost: 0.000123), "the cost from usage")
        let body = try XCTUnwrap(sent.all.first?.httpBody.flatMap(OpenRouter.json))
        XCTAssertEqual(body["model"] as? String, "~deepseek/deepseek-flash-latest")
        XCTAssertEqual((body["provider"] as? [String: Any])?["order"] as? [String], ["Together", "DeepInfra"])
        XCTAssertEqual((body["reasoning"] as? [String: Any])?["enabled"] as? Bool, false, "thinking off")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertTrue((messages[0]["content"] as? String)?.contains("a link to <site name>") ?? false, "CleanForSpeech.txt")
        XCTAssertEqual(messages[1]["content"] as? String, "~14 min")
        XCTAssertTrue(lines.at(.info).first?.hasPrefix("cleanup ~deepseek/deepseek-flash-latest@Together,DeepInfra: 7 chars → 23 in ") ?? false)
        XCTAssertTrue(lines.at(.info).first?.hasSuffix(", $0.000123") ?? false, "\(lines.all)")
    }

    func testAFailedCleanupReadsTheRawChunkWithoutItsURLs() async {
        let lines = CloudLogTests.Lines()
        let cleaner = SpeechCleaner(apiKey: "k", log: lines.log, send: { _ in (Data(#"{"error":{"message":"overloaded"}}"#.utf8), 503) })
        let cleaned = await cleaner.clean("See https://github.com/acme/ci-cache/pull/2114 for details.")
        XCTAssertEqual(cleaned, Cleaned(text: "See a link for details.", cost: nil))
        XCTAssertTrue(lines.at(.error).first?.contains("overloaded") ?? false)
        XCTAssertFalse(lines.all.contains { $0.text.contains("github") }, "never the text")
    }

    func testASlowCleanupIsGivenUpOn() async {
        var cleaner = SpeechCleaner(apiKey: "k", log: CloudLog { _, _ in }, send: { _ in
            try await Task.sleep(for: .seconds(10))
            return (Data(), 200)
        })
        cleaner.timeout = 0.1
        let started = Date()
        let text = await cleaner.clean("Read www.example.com now").text
        XCTAssertEqual(text, "Read a link now")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    // MARK: GenerationCost

    /// OpenRouter's record lags: a 404 twice, then the cost. Asked at 2, 5 and 15 s.
    func testAVoiceCostIsLookedUpUntilTheRecordIsThere() async throws {
        let lines = CloudLogTests.Lines()
        let sent = SentRequests()
        let waits = Waits()
        var lookup = GenerationCost(apiKey: "k", log: lines.log)
        lookup.send = { request in
            sent.add(request)
            return sent.all.count < 3 ? (Data(#"{"error":{"message":"Generation not found"}}"#.utf8), 404)
                : (Data(#"{"data":{"id":"gen-abc","total_cost":0.00123}}"#.utf8), 200)
        }
        lookup.sleep = { waits.add($0) }
        let cost = await lookup.cost(of: "gen-abc")
        XCTAssertEqual(cost, 0.00123)
        XCTAssertEqual(waits.all.map { ($0 * 10).rounded() / 10 }, [2, 3, 10], "at 2, 5 and 15 s")
        let request = try XCTUnwrap(sent.all.last)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/generation?id=gen-abc")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        XCTAssertTrue(lines.at(.info).first?.hasPrefix("generation gen-abc: $0.001230 in ") ?? false, "\(lines.all)")
    }

    func testAVoiceCostThatNeverComesIsEstimated() async {
        let lines = CloudLogTests.Lines()
        var lookup = GenerationCost(apiKey: "k", log: lines.log)
        lookup.send = { _ in throw URLError(.notConnectedToInternet) }
        lookup.sleep = { _ in }
        let cost = await lookup.cost(of: "gen-x")
        XCTAssertNil(cost)
        XCTAssertTrue(lines.at(.notice).first?.hasPrefix("generation gen-x: no cost after 3 tries in ") ?? false, "\(lines.all)")
        var reading = Reading(id: UUID(), date: Date(), selection: "s", chunks: ["Hello there."], cleaned: ["Hello there."],
                              model: ReadAloudConfig.english.model, voice: ReadAloudConfig.english.voice, durations: [1])
        reading.addCosts(cleanup: 0.0001, voice: nil, estimated: false)
        XCTAssertEqual(reading.cost.label, "…", "the lookup still out")
        reading.setVoiceCost(0, cost)
        XCTAssertEqual(reading.cost.total, 0.0001 + 12 * 11.25 / 1_000_000, accuracy: 1e-12)
        XCTAssertTrue(reading.cost.estimated)
        XCTAssertEqual(reading.cost.label, "~$0.0002")
    }

    func testTheFallbackTakesEveryURLOut() {
        XCTAssertEqual(SpeechCleaner.fallback("a https://x.io/a?b=1, and http://y.com. 链接：https://z.cn/p。"),
                       "a a link, and a link. 链接：a link。")
    }
}

/// Requests a fake `send` was handed (from any task).
final class SentRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    func add(_ request: URLRequest) { lock.withLock { requests.append(request) } }
    var all: [URLRequest] { lock.withLock { requests } }
}

/// Waits a fake `sleep` was asked for (from any task).
final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [TimeInterval] = []
    func add(_ wait: TimeInterval) { lock.withLock { waits.append(wait) } }
    var all: [TimeInterval] { lock.withLock { waits } }
}
