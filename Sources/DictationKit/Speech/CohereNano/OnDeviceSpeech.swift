import Foundation

/// Experimental (Settings › Experimental › On-device speech): which model the On-device setup hears
/// you with. Only the On-device setup's Qwen3-ASR 1.7B is swapped (also in a custom setup that names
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

/// When the choice changes (in Settings or `DictationApp settings set onDeviceSpeech …`), drops
/// from memory the models the new choice doesn't use and gets its own ready (the first time Nano is
/// downloaded, with the Speech model row's progress). Only while the On-device setup is in use,
/// except that a choice without Nano always frees Nano. Mid-dictation it waits until the dictation
/// is done (that dictation keeps the models it started with), then acts.
@MainActor
final class OnDeviceSpeechSwitch {
    private let settings: AppSettings
    private var was: OnDeviceSpeech
    /// A dictation is under way (recording or transcribing).
    private let isBusy: () -> Bool

    init(settings: AppSettings, isBusy: @escaping () -> Bool = { false }) {
        self.settings = settings
        self.isBusy = isBusy
        was = settings.onDeviceSpeech
    }

    /// Call after any settings change, and when a dictation is done; acts only when the choice
    /// changed since it last acted.
    func settingsChanged() {
        let now = settings.onDeviceSpeech
        guard now != was, !isBusy(), let id = DictationSetup.onDevice.localModelID else { return }
        let old = was.models(for: id), new = now.models(for: id)
        was = now
        let inUse = settings.setup.localModelID == id
        for repo in old where !new.contains(repo) && (inUse || CohereNano.isNano(repo)) {
            settings.localModelNamed(repo).unload()
        }
        if inUse { for repo in new { settings.localModelNamed(repo).prepare() } }
    }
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

    static func transcribe(wav: URL, nano: LocalSpeechModel, qwen: LocalSpeechModel, context: SpeechContext,
                           onEcho: () -> Void = {}) async throws -> Result {
        let heard = try await nano.transcribe(wav: wav).text
        guard PolishGuard.hasCJK(heard) else { return Result(text: heard, answer: ModelAnswer(main: nano.name)) }
        do {
            let (text, echoed) = try await qwen.transcribe(wav: wav, context: context, onEcho: onEcho)
            return Result(text: text, answer: ModelAnswer(main: qwen.name, routedFrom: nano.name), echoed: echoed)
        } catch {
            qwen.log.notice("on-device speech: Nano heard Chinese, but Qwen failed (\(error.localizedDescription)); using Nano's text")
            return Result(text: heard, answer: ModelAnswer(main: nano.name, failures: [.init(model: qwen.name, message: error.localizedDescription)]))
        }
    }
}
