import AVFoundation
import Foundation

/// Records the mic to a 16 kHz WAV while dictating, for engines that transcribe the whole dictation
/// once you stop: `CloudEngine` uploads it, `LocalEngine` runs the on-device model on it.
class RecordingEngine {
    /// Set while "Keep recordings" is on: finished recordings go here instead of being deleted.
    var archive: RecordingArchive?
    /// Set with `archive`, before each dictation: the polish half of its JSON.
    var note: RecordingNote?

    let mic = MicCapture()
    let recordings = RecordingSlot()
    /// Keep the audio in memory too while recording, to look at before you stop (`LocalEngine`).
    var keepsSamples: Bool { false }

    /// Starts a new recording file. Called by `start`; tests call it directly with `record(_:)`
    /// to run the real stop path without a microphone.
    func beginRecording() -> Bool {
        recordings.begin(archive: archive, note: note, keepsSamples: keepsSamples) != nil
    }

    /// Appends audio to the current recording (from the mic tap's thread, or a test).
    func record(_ buffer: AVAudioPCMBuffer) {
        recordings.append(buffer)
    }

    /// `start(mics:)` with the mics looked up here, for tests and probes.
    func start(inputUID: String, backups: Bool, onLevel: @escaping (Float) -> Void, onMic: @escaping (MicEvent) -> Void,
               onError: @escaping (String) -> Void) {
        start(mics: mic.pick(inputUID, backups: backups), onLevel: onLevel, onMic: onMic, onError: onError)
    }

    func start(mics: MicPick?, onLevel: @escaping (Float) -> Void, onMic: @escaping (MicEvent) -> Void,
               onError: @escaping (String) -> Void) {
        guard beginRecording() else { return onError("Couldn't create a recording file.") }
        // A better mic won (onRestart): its audio from the start replaces what was recorded.
        mic.startDictation(mics: mics, onBuffer: { [weak self] in self?.record($0) }, onLevel: onLevel,
                  onEvent: onMic, onRestart: { [weak self] in self?.beginRecording() ?? false }, onError: onError)
    }

    /// Stops the mic and closes the recording, ready to transcribe. Nil when there's nothing to
    /// transcribe; then `completion` or `failure` has been called.
    func finishRecording(completion: (String) -> Void, failure: (String) -> Void) -> DictationRecording? {
        mic.stop()
        let recording = recordings.take()
        if mic.heardOnlySilence {  // don't transcribe it: models make up text from silence
            recording?.discard()
            failure(MicCapture.silenceMessage)
            return nil
        }
        guard let recording, recording.isSpeech else {
            recording?.discard()
            completion("")  // too short to be speech
            return nil
        }
        recording.finish()
        return recording
    }

    func cancel() {
        mic.stop()
        recordings.discard()
    }
}
