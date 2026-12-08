import Foundation

/// When Settings › Experimental's Cohere Nano is switched (in Settings or `DictationApp settings
/// set cohereNano …`), drops the model it replaces from memory and gets the new one ready: on, Qwen
/// is unloaded and Nano downloaded (the first time, with the Speech model row's progress) and
/// loaded; off, Nano is unloaded and Qwen loaded. Only while the On-device setup is in use, except
/// that turning it off always frees Nano. Mid-dictation it waits until the dictation is done (that
/// dictation keeps the model it started with), then acts.
@MainActor
final class CohereNanoSwitch {
    private let settings: AppSettings
    private var wasOn: Bool
    /// A dictation is under way (recording or transcribing).
    private let isBusy: () -> Bool

    init(settings: AppSettings, isBusy: @escaping () -> Bool = { false }) {
        self.settings = settings
        self.isBusy = isBusy
        wasOn = settings.cohereNano
    }

    /// Call after any settings change, and when a dictation is done; acts only when `cohereNano`
    /// flipped since it last acted.
    func settingsChanged() {
        let on = settings.cohereNano
        guard on != wasOn, !isBusy(), let id = DictationSetup.onDevice.localModelID else { return }
        wasOn = on
        let inUse = settings.setup.localModelID == id
        if on {
            if inUse { settings.localModelNamed(id).unload() }
        } else {
            settings.localModelNamed(CohereNano.repo).unload()
        }
        if inUse { settings.localModel(id).prepare() }
    }
}
