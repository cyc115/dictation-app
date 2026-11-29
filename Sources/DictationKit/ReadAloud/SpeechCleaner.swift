import Foundation

/// A chunk → the text to speak (a URL said as "a link to GitHub", "~14 min" as "about fourteen minutes").
protocol SpeechCleaning {
    func clean(_ chunk: String) async -> Cleaned
}

/// The text to speak, and what the cleanup cost (nil: OpenRouter didn't say, or it fell back).
struct Cleaned: Equatable {
    let text: String
    var cost: Double?
}

/// One `OpenRouter.chat` call per chunk, with `CleanForSpeech.txt` and thinking off. A failure or a
/// call slower than `timeout` falls back to the raw chunk with its URLs said as "a link", so a
/// reading never stops, and never reads out a URL, because cleanup failed.
struct SpeechCleaner: SpeechCleaning {
    static let instructions = Bundle.module.url(forResource: "CleanForSpeech", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    let apiKey: String
    var model = ReadAloudConfig.cleanupModel
    var timeout = ReadAloudConfig.cleanupTimeout
    let log: CloudLog
    /// Sends the request (tests fake it).
    var send: @Sendable (URLRequest) async throws -> (Data, Int) = { try await OpenRouter.send($0, session: URLSession.shared) }

    func clean(_ chunk: String) async -> Cleaned {
        let started = Date()
        let request = OpenRouter.chat(model: model.id, system: Self.instructions, user: chunk, apiKey: apiKey,
                                      extra: model.pinned.map { ["provider": OpenRouter.provider($0)] } ?? [:], timeout: timeout)
        let send = self.send, timeout = self.timeout
        let outcome: Result<(Data, Int), Error> = await withTaskGroup(of: Result<(Data, Int), Error>?.self) { group in
            group.addTask { do { return .success(try await send(request)) } catch { return .failure(error) } }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return Task.isCancelled ? nil : .failure(URLError(.timedOut))
            }
            defer { group.cancelAll() }
            while let next = await group.next() { if let next { return next } }
            return .failure(CancellationError())
        }
        let took = CloudLog.seconds(Date().timeIntervalSince(started))
        switch outcome {
        case .success(let (data, status)):
            let json = OpenRouter.json(data)
            if let text = OpenRouter.content(json, status: status)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                // `usage.cost` only when OpenRouter sent one (`Usage` reads a missing one as 0).
                let cost = ((json?["usage"] as? [String: Any])?["cost"] as? NSNumber)?.doubleValue
                log.info("cleanup \(model.name): \(chunk.count) chars → \(text.count) in \(took)" + (cost.map { String(format: ", $%.6f", $0) } ?? ""))
                return Cleaned(text: text, cost: cost)
            }
            log.error("cleanup \(model.name): \(OpenRouter.problem(json, status: status)) in \(took); reading the raw chunk")
        case .failure(let error):
            log.error("cleanup \(model.name): \((error as? URLError)?.code == .timedOut ? "no answer" : error.localizedDescription) in \(took); reading the raw chunk")
        }
        return Cleaned(text: Self.fallback(chunk), cost: nil)
    }

    /// The raw chunk with every URL said as "a link" (a full stop or comma after one stays).
    static func fallback(_ chunk: String) -> String {
        chunk.replacingOccurrences(of: #"(https?://|www\.)[^\s<>()"'”’，。]*[^\s<>()"'”’，。.,;:!?]"#, with: "a link",
                                   options: [.regularExpression, .caseInsensitive])
    }
}
