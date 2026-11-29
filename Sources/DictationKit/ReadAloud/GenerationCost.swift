import Foundation

/// What a voice call cost, from OpenRouter's generation record (`GET /api/v1/generation?id=`,
/// `data.total_cost`). The record lags the call, so it's asked at 2, 5 and 15 s after the audio arrived
/// (`ReadAloudConfig.costLookups`), then given up on: nil, and the reading shows an estimate.
/// One log line per lookup (the id, the cost or why not, how long); never the text.
struct GenerationCost {
    let apiKey: String
    let log: CloudLog
    var attempts = ReadAloudConfig.costLookups
    /// Sends the request (tests fake it).
    var send: @Sendable (URLRequest) async throws -> (Data, Int) = { try await OpenRouter.send($0, session: URLSession.shared) }
    /// Waits between tries (tests skip it).
    var sleep: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    func cost(of id: String) async -> Double? {
        let started = Date()
        var waited: TimeInterval = 0, problem = "no answer"
        for at in attempts {
            // Timed from the start, so a slow request doesn't push the later tries back.
            await sleep(max(at - max(waited, Date().timeIntervalSince(started)), 0))
            waited = at
            guard !Task.isCancelled else { return nil }
            var url = URLComponents(url: OpenRouter.generationEndpoint, resolvingAgainstBaseURL: false)
            url?.queryItems = [URLQueryItem(name: "id", value: id)]
            guard let url = url?.url else { return nil }
            do {
                let (data, status) = try await send(OpenRouter.get(url, apiKey: apiKey, timeout: 10))
                let json = OpenRouter.json(data)
                if (200..<300).contains(status), let cost = ((json?["data"] as? [String: Any])?["total_cost"] as? NSNumber)?.doubleValue {
                    log.info("generation \(id): " + String(format: "$%.6f", cost) + " in \(CloudLog.seconds(Date().timeIntervalSince(started)))")
                    return cost
                }
                problem = OpenRouter.problem(json, status: status)
            } catch {
                problem = error.localizedDescription
            }
        }
        log.notice("generation \(id): no cost after \(attempts.count) tries in \(CloudLog.seconds(Date().timeIntervalSince(started))) (\(problem)); estimating")
        return nil
    }
}
