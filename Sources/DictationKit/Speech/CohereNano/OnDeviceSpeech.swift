import Foundation

/// Experimental (Settings › Experimental › On-device speech): which model the Offline mode hears
/// you with. Only Offline's Qwen3-ASR 1.7B is swapped (also in a custom setup that names
/// that same repo); any other model stays as it is.
enum OnDeviceSpeech: String, CaseIterable, SettingValue {
    /// Qwen3-ASR 1.7B, as before this setting.
    case qwen
    /// Cohere Transcribe 2 Nano: faster, worse on Chinese and mixed speech, no context words.
    case nano
    /// Nano first; when its text has Chinese characters, Qwen again on the same audio (`OnDeviceRoute`).
    case auto

    /// Settings › Experimental's note under the choice. It names models, which Settings otherwise
    /// never does (`testNoVendorOrModelNamesInSettings` leaves this row out): it's for trying them.
    static let detail = "Nano: faster, worse on Chinese and mixed speech; no context words. Auto: Nano, then Qwen again when it hears Chinese."

    var title: String {
        switch self {
        case .qwen: "Qwen only"
        case .nano: "Nano only"
        case .auto: "Auto route"
        }
    }

    /// The model that hears every dictation, for a setup's `localModelID`.
    func first(for id: String) -> String { self != .qwen && id == DictationSetup.onDevice.localModelID ? CohereNano.repo : id }

    /// The model a dictation goes to when Nano's text has Chinese in it (Auto only).
    func route(for id: String) -> String? { self == .auto && id == DictationSetup.onDevice.localModelID ? id : nil }

    /// Every model this choice keeps ready, for a setup's `localModelID`.
    func models(for id: String) -> [String] { [first(for: id)] + (route(for: id).map { [$0] } ?? []) }
}

/// Auto route: Nano hears the dictation; if its text has a Chinese character (`PolishGuard.hasCJK`),
/// Qwen transcribes the same recording again, with the context words, and its text is used.
/// Measured on 150 kept dictations: about a quarter go on to Qwen; Chinese and mixed come out at
/// Qwen's level, English at Nano's speed. If Qwen fails (or isn't downloaded yet), Nano's text is
/// used and the failure noted in the answer and the log.
@MainActor
enum OnDeviceRoute {
    struct Result: Equatable {
        var text: String
        var answer: ModelAnswer
        /// Qwen wrote its context back and was asked again (`LocalSpeechModel.transcribe`).
        var echoed = false
    }

    /// `heardChinese`: Nano already heard Chinese while you spoke (`LocalEngine`'s early look), so
    /// Qwen goes first, and Nano transcribes only if Qwen fails.
    static func transcribe(wav: URL, nano: LocalSpeechModel, qwen: LocalSpeechModel, context: SpeechContext,
                           heardChinese: Bool = false, onEcho: () -> Void = {}) async throws -> Result {
        var heard: String?
        if !heardChinese {
            let text = try await nano.transcribe(wav: wav).text
            guard PolishGuard.hasCJK(text) else { return Result(text: text, answer: ModelAnswer(main: nano.name)) }
            heard = text
        }
        do {
            let (text, echoed) = try await qwen.transcribe(wav: wav, context: context, onEcho: onEcho)
            return Result(text: text, answer: ModelAnswer(main: qwen.name, routedFrom: nano.name), echoed: echoed)
        } catch {
            qwen.log.notice("on-device speech: Nano heard Chinese, but Qwen failed (\(error.localizedDescription)); using Nano's text")
            var text = heard ?? ""
            if heard == nil { text = try await nano.transcribe(wav: wav).text }
            return Result(text: text, answer: ModelAnswer(main: nano.name, failures: [.init(model: qwen.name, message: error.localizedDescription)]))
        }
    }
}
