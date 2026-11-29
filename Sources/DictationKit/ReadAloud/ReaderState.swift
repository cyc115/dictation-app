import Foundation

/// What the reader pill is showing: the pure part of it, as `PillState` is the dictation pill's.
/// Events change it; `look(at:)` (`ReaderLook`) says what to draw at a moment; `ReaderPill` only draws.
///
///     preparing → playing ⇄ paused
///                 playing ⇄ buffering → done     (done: ⏯ replays from the start)
///
/// The pill closes only on ✕ (`closed`): finishing leaves it at "Done · 5 of 5".
struct ReaderState: Equatable {
    enum Phase: Equatable {
        /// Reading the selection, cleaning it, first audio on the way: ✕ and the sweep.
        case preparing
        case playing
        case paused
        /// Caught up with the voice: the bars turn back into the sweep, controls stay live.
        case buffering
        /// The last chunk has played (or the voice stopped early); stays until ✕.
        case done
        case closed
    }

    private(set) var phase = Phase.preparing
    /// The chunk playing, 0-based ("2 of 5" is chunk 1).
    private(set) var chunk = 0
    private(set) var count: Int
    /// The voice failed part-way, so the reading ended early.
    private(set) var stoppedEarly = false
    /// When the pill opened out from the preparing one (nil: still preparing; replays open at once).
    private(set) var openedAt: TimeInterval?
    /// When the sweep started (preparing, buffering).
    private(set) var sweepSince: TimeInterval
    /// Some audio has come out.
    private(set) var heard = false
    /// The speed chip's step.
    private(set) var speed: Double = 1

    /// A new reading: preparing.
    init(count: Int, at time: TimeInterval) {
        self.count = count
        sweepSince = time
    }

    /// A replay of saved audio: open and playing from the start, nothing to prepare.
    static func replaying(count: Int, at time: TimeInterval) -> ReaderState {
        var state = ReaderState(count: count, at: time)
        state.phase = .playing
        state.openedAt = -.infinity
        state.heard = true
        return state
    }

    var isOpen: Bool { phase != .closed }
    /// Audio is (or is about to be) coming out: a relaunch would cut it off.
    var isActive: Bool { [.preparing, .playing, .buffering].contains(phase) }
    /// Something moves every frame (sweep, bars, opening out).
    func isAnimating(at time: TimeInterval) -> Bool {
        isActive || openedAt.map { time - $0 < ReaderLook.openDuration } ?? false
    }

    // MARK: Events

    /// Audio is coming out: preparing opens out into the reading pill; buffering is over.
    mutating func audioStarted(at time: TimeInterval) {
        heard = true
        switch phase {
        case .preparing:
            phase = .playing
            openedAt = time
        case .buffering:
            phase = .playing
        default:
            break
        }
    }

    mutating func chunkChanged(to chunk: Int) {
        guard phase != .closed else { return }
        self.chunk = min(max(chunk, 0), max(count - 1, 0))
        if phase == .done { phase = .playing }  // ⏮ at the end: the last chunk again
    }

    mutating func pause() {
        if [.preparing, .playing, .buffering].contains(phase) {
            if openedAt == nil { openedAt = -.infinity }  // paused before any audio: shown open, as paused
            phase = .paused
        }
    }

    /// ⏯ while paused carries on; at the end it replays from the start.
    mutating func resume(at time: TimeInterval) {
        switch phase {
        case .paused:
            // Paused before any audio came: back to waiting for it (the sweep), in the open pill.
            phase = heard ? .playing : .buffering
            if !heard { sweepSince = time }
        case .done:
            phase = .playing
            chunk = 0
        default:
            break
        }
    }

    mutating func bufferingStarted(at time: TimeInterval) {
        guard phase == .playing else { return }
        phase = .buffering
        sweepSince = time
    }

    /// The last chunk played: "Done · 5 of 5", or, if the voice stopped early, "Stopped early · 3 of 5".
    mutating func finished(stoppedEarly: Bool = false) {
        guard phase != .closed else { return }
        if openedAt == nil { openedAt = -.infinity }
        self.stoppedEarly = self.stoppedEarly || stoppedEarly
        phase = .done
    }

    /// The voice stopped early: the reading will end after what was generated.
    mutating func voiceStopped() { stoppedEarly = true }

    mutating func closed() { phase = .closed }

    mutating func setSpeed(_ speed: Double) { self.speed = speed }

    /// Where ⏮ goes: more than `ReadAloudConfig.restartAfter` into a chunk it restarts it, otherwise
    /// the previous one (the first just restarts). At the end, the last chunk again.
    func backTarget(elapsed: TimeInterval) -> Int {
        if phase == .done { return max(count - 1, 0) }
        return elapsed > ReadAloudConfig.restartAfter ? chunk : max(chunk - 1, 0)
    }

    /// Where ⏭ goes; nil at the last chunk or the end (⏭ is dimmed there).
    var nextTarget: Int? {
        guard phase != .done, phase != .preparing, chunk + 1 < count else { return nil }
        return chunk + 1
    }

    /// What to draw at `time`: `level` is the audio's (0…1), `progress` how far through (0…1).
    func look(at time: TimeInterval, level: Float, progress: Double, reduceMotion: Bool) -> ReaderLook {
        ReaderLook(self, at: time, level: level, progress: progress, reduceMotion: reduceMotion)
    }
}
