import CoreGraphics
import Foundation

/// How the reader pill looks at a moment, as a pure function of `ReaderState`, the time, the audio's
/// level and how far through it is, so tests and snapshots can render any frame. Sizes, colours and
/// motion from the design (docs/superpowers/specs/read-aloud-design/States.dc.html):
///
/// - Preparing: 116 × 40, ✕ and the dictation pill's warm-up sweep in reader violet.
/// - Playing: opens out to 252 × 40 over 380 ms: ✕ · 13 bars over "2 of 5" · ⏮ ⏯ ⏭, a violet edge
///   at 80 %, a progress hairline along the bottom.
/// - Buffering: the bars turn back into the sweep in place; the controls stay.
/// - Paused / done: bars settle low at 42 %, the plain edge; done's ⏯ is replay and ⏭ is dimmed.
/// - Reduce Motion: no sweep, no opening animation.
struct ReaderLook: Equatable {
    static let preparingWidth: CGFloat = 116
    /// The speed chip, wide enough for its widest step ("1.5×"; `SpeedChip.neededWidth`).
    static let speedChipWidth: CGFloat = 34
    /// The design's 252, plus the speed chip and its gap.
    static let width: CGFloat = 252 + speedChipWidth + 4
    static let openDuration: TimeInterval = 0.38
    static let barCount = PillLook.barCount
    /// Bar height in points (the bars' box).
    static let barHeight: CGFloat = 18
    /// Per-bar variation, as the dictation pill's waveform (deterministic, for snapshots).
    static let variation: [CGFloat] = [1.0, 0.72, 0.93, 0.8, 1.0, 0.66, 0.88, 0.97, 0.76, 0.9, 0.7, 1.0, 0.84]

    enum Toggle: String, Equatable {
        case pause = "pause.fill", play = "play.fill", replay = "arrow.counterclockwise"

        var label: String {
            switch self {
            case .pause: "Pause"
            case .play: "Play"
            case .replay: "Play again"
            }
        }
    }

    var width: CGFloat
    /// The caption and ⏮ ⏯ ⏭, 0…1 (fading in as it opens out).
    var controlsAlpha: CGFloat
    /// The bars' heights, 0…1 of `barHeight`, and opacities.
    var levels: [CGFloat]
    var barAlphas: [CGFloat]
    /// The bars are the sweep's dots (centred in the whole pill while preparing).
    var sweeping: Bool
    var edgeWidth: CGFloat
    var edgeColor: PillLook.RGBA
    var caption: String
    /// 0…1 of the hairline's full length, and its opacity.
    var progress: CGFloat
    var progressAlpha: CGFloat
    var toggle: Toggle
    var nextEnabled: Bool
    /// The speed chip's label: "1×", "1.5×".
    var speed: String

    static func violet(alpha: CGFloat = 1) -> PillLook.RGBA {
        let v = ReadAloudConfig.violet
        return PillLook.RGBA.bytes(v.red, v.green, v.blue, alpha: alpha)
    }

    init(_ state: ReaderState, at time: TimeInterval, level: Float, progress: Double, reduceMotion: Bool) {
        let opened: CGFloat = state.openedAt.map { since in
            reduceMotion ? 1 : Self.easeInOut(Self.clamp(CGFloat((time - since) / Self.openDuration)))
        } ?? 0
        width = Self.preparingWidth + (Self.width - Self.preparingWidth) * opened
        controlsAlpha = Self.clamp((opened - 0.35) / 0.65)
        switch state.phase {
        case .preparing, .buffering:
            sweeping = true
            levels = Array(repeating: 2.5 / Self.barHeight, count: Self.barCount)
            barAlphas = Self.sweep(elapsed: time - state.sweepSince, reduceMotion: reduceMotion)
        case .playing:
            sweeping = false
            let loud = CGFloat(min(max(level, 0), 1))
            levels = (0..<Self.barCount).map { i in
                // A slow wobble per bar, so a steady voice still looks alive; scaled by the level.
                let wobble = 0.55 + 0.45 * (1 + sin(CGFloat(time) * 9 + CGFloat(i) * 1.7)) / 2
                return max(2.5 / Self.barHeight, Self.variation[i] * loud * wobble)
            }
            barAlphas = Array(repeating: 1, count: Self.barCount)
        case .paused, .done, .closed:
            sweeping = false
            levels = Self.variation.map { $0 * 7 / Self.barHeight }
            barAlphas = Array(repeating: 0.42, count: Self.barCount)
        }
        switch state.phase {
        case .playing, .buffering:
            (edgeWidth, edgeColor) = (1.2, Self.violet(alpha: 0.8))
        case .preparing:
            (edgeWidth, edgeColor) = (0.5, PillLook.RGBA(red: 1, green: 1, blue: 1, alpha: 0.14))
        case .paused, .done, .closed:
            (edgeWidth, edgeColor) = (0.5, PillLook.RGBA(red: 1, green: 1, blue: 1, alpha: 0.22))
        }
        let of = "\(state.chunk + 1) of \(state.count)"
        switch state.phase {
        case .preparing, .closed: caption = ""
        case .playing, .buffering: caption = of
        case .paused: caption = "Paused · " + of
        case .done: caption = (state.stoppedEarly ? "Stopped early · " : "Done · ") + of
        }
        switch state.phase {
        case .done:
            self.progress = state.stoppedEarly ? CGFloat(state.chunk + 1) / CGFloat(max(state.count, 1)) : 1
            progressAlpha = 0.5
        case .preparing, .closed:
            self.progress = 0
            progressAlpha = 0
        default:
            self.progress = Self.clamp(CGFloat(progress))
            progressAlpha = 0.9
        }
        toggle = state.phase == .done ? .replay : state.phase == .paused ? .play : .pause
        nextEnabled = state.phase != .done
        speed = ReadAloudConfig.speedLabel(state.speed)
    }

    /// The warm-up sweep's opacities, as the dictation pill's (`PillLook.waiting`); still with Reduce Motion.
    static func sweep(elapsed: TimeInterval, reduceMotion: Bool) -> [CGFloat] {
        reduceMotion ? Array(repeating: 0.4, count: barCount) : PillLook.waiting(elapsed: elapsed, reduceMotion: false).barAlphas
    }

    private static func clamp(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }

    /// The design's cubic-bezier(.65, 0, .35, 1), near enough: slow, fast, slow.
    private static func easeInOut(_ t: CGFloat) -> CGFloat { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
}
