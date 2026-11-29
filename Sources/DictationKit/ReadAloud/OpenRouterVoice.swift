import Foundation

/// What a voice sends: first the audio's format, then 16-bit little-endian mono PCM as it arrives.
enum VoicePart: Equatable {
    case format(sampleRate: Double, generationID: String?)
    case pcm(Data)
}

/// Text → speech. Behind a protocol so tests fake it and another engine (Apple's voice, Qwen3-TTS on
/// this Mac) can be added later.
protocol ReadAloudVoice {
    var voice: ReadAloudConfig.Voice { get }
    func speak(_ text: String) -> AsyncThrowingStream<VoicePart, Error>
}

/// Why a voice call failed, for errors.log.
struct VoiceError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// OpenRouter's `POST /api/v1/audio/speech` with `response_format: "pcm"`: Simba streams (first bytes
/// in ~0.3 s), Gemini sends the chunk whole once it's done. Read with `URLSession.bytes(for:)`, so
/// streamed audio plays as it arrives (`OpenRouter.send` waits for the whole body). The sample rate is
/// read from `Content-Type` (`audio/pcm;rate=24000;channels=1`). One log line per call: model, chars,
/// first-byte and total time, seconds of audio, generation id, outcome; never the text.
struct OpenRouterVoice: ReadAloudVoice {
    let voice: ReadAloudConfig.Voice
    let apiKey: String
    let log: CloudLog
    var session: URLSession = .shared
    /// PCM is sent on in parts of this many bytes (0.2 s at 24 kHz), not byte by byte.
    static let partBytes = 9600
    static let defaultSampleRate: Double = 24000

    func request(_ text: String) -> URLRequest {
        OpenRouter.post(ReadAloudConfig.speechEndpoint,
                        body: ["model": voice.model, "input": text, "voice": voice.voice, "response_format": "pcm"],
                        apiKey: apiKey, timeout: ReadAloudConfig.voiceTimeout)
    }

    func speak(_ text: String) -> AsyncThrowingStream<VoicePart, Error> {
        let request = request(text), session = session, log = log, voice = voice
        return AsyncThrowingStream { continuation in
            let task = Task {
                let started = Date()
                var firstByte: TimeInterval?, bytesSent = 0, rate = Self.defaultSampleRate, generation: String?
                func line(_ outcome: String) -> String {
                    let audio = Double(bytesSent / 2) / rate
                    return "voice \(voice.model) \(voice.voice): \(text.count) chars, first byte "
                        + (firstByte.map(CloudLog.seconds) ?? "-") + ", total \(CloudLog.seconds(Date().timeIntervalSince(started))), "
                        + String(format: "%.1f s of audio", audio) + ", generation \(generation ?? "-"): \(outcome)"
                }
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    let http = response as? HTTPURLResponse
                    let status = http?.statusCode ?? 0
                    generation = http?.value(forHTTPHeaderField: "X-Generation-Id")
                    guard (200..<300).contains(status) else {
                        var body = Data()
                        for try await byte in bytes where body.count < 16_384 { body.append(byte) }
                        throw VoiceError(message: OpenRouter.problem(OpenRouter.json(body), status: status))
                    }
                    let contentType = http?.value(forHTTPHeaderField: "Content-Type")
                    // Anything but audio (an error page with a 200) would play as noise.
                    if let contentType, !contentType.lowercased().hasPrefix("audio/") {
                        throw VoiceError(message: "not audio: \(contentType)")
                    }
                    rate = Self.sampleRate(contentType: contentType) ?? Self.defaultSampleRate
                    continuation.yield(.format(sampleRate: rate, generationID: generation))
                    var part = Data(capacity: Self.partBytes)
                    for try await byte in bytes {
                        if firstByte == nil { firstByte = Date().timeIntervalSince(started) }
                        part.append(byte)
                        if part.count == Self.partBytes {
                            continuation.yield(.pcm(part))
                            bytesSent += part.count
                            part = Data(capacity: Self.partBytes)
                        }
                    }
                    if !part.isEmpty {
                        continuation.yield(.pcm(part))
                        bytesSent += part.count
                    }
                    log.info(line("ok"))
                    continuation.finish()
                } catch is CancellationError {
                    log.info(line("stopped"))
                    continuation.finish(throwing: CancellationError())
                } catch let error as URLError where error.code == .cancelled {
                    log.info(line("stopped"))
                    continuation.finish(throwing: CancellationError())
                } catch {
                    log.error(line(error.localizedDescription))
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// "audio/pcm;rate=24000;channels=1" → 24000.
    static func sampleRate(contentType: String?) -> Double? {
        guard let contentType else { return nil }
        for parameter in contentType.split(separator: ";") {
            let pair = parameter.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0].lowercased() == "rate", let rate = Double(pair[1]), rate > 0 { return rate }
        }
        return nil
    }
}
