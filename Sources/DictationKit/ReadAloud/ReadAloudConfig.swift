import AppKit

/// Read Aloud's constants, in one place: no Settings section in v1 (docs/superpowers/specs/2026-11-29-read-aloud-design.md).
enum ReadAloudConfig {
    /// A voice: the OpenRouter model, its voice, and whether it sends audio while it's still
    /// generating (Simba) or only once the whole chunk is done (Gemini).
    struct Voice: Equatable {
        let model: String
        let voice: String
        let streams: Bool
        /// For the Read Aloud tab's search.
        let language: String
        /// For the Read Aloud tab: "Simba 3.5".
        let name: String
        /// What a chunk costs when OpenRouter never says.
        let price: Price

        /// "Simba 3.5 · beatrice": the model's name and the voice's (without its number).
        var display: String { name + " · " + (voice.split(separator: "_").first.map(String.init) ?? voice) }

        /// An estimate for a chunk of `chars` characters and `seconds` of audio.
        func estimate(chars: Int, seconds: TimeInterval) -> Double {
            switch price {
            case .perCharacter(let dollars): Double(chars) * dollars
            case .perAudioSecond(let dollars): seconds * dollars
            }
        }
    }

    enum Price: Equatable {
        case perCharacter(Double)
        case perAudioSecond(Double)
    }

    /// Simba: $11.25 per million characters.
    static let simbaPrice = Price.perCharacter(11.25 / 1_000_000)
    /// Gemini: 25 audio tokens a second at $6 per million (read from OpenRouter's generation record, Nov 29).
    static let geminiPrice = Price.perAudioSecond(25 * 6 / 1_000_000)

    /// Any Chinese character in the selection (`VoiceRouter`).
    static let chinese = Voice(model: "google/gemini-3.8-flash-lite-tts", voice: "Kore", streams: false, language: "Chinese",
                               name: "Gemini Flash-Lite", price: geminiPrice)
    /// Everything else.
    static let english = Voice(model: "speechify/simba-3.5", voice: "beatrice_32", streams: true, language: "English",
                               name: "Simba 3.5", price: simbaPrice)
    static let voices = [english, chinese]

    /// The voice that read a saved reading, for the tab; the raw model id for one not in this list.
    static func display(model: String, voice: String) -> String {
        voices.first { $0.model == model && $0.voice == voice }?.display ?? voices.first { $0.model == model }?.name ?? model
    }

    /// When a voice chunk's cost is asked for, seconds after its audio arrived (OpenRouter's record lags).
    static let costLookups: [TimeInterval] = [2, 5, 15]

    static let speechEndpoint = URL(string: "https://openrouter.ai/api/v1/audio/speech")!
    /// Cloud Flash's polish model, with its own instructions (`CleanForSpeech.txt`).
    static let cleanupModel = SpeechRoute(stored: "~deepseek/deepseek-flash-latest@Together,DeepInfra")
    /// A cleanup that takes longer is given up: the raw chunk is read.
    static let cleanupTimeout: TimeInterval = 4
    /// A voice call that sends nothing for this long has failed.
    static let voiceTimeout: TimeInterval = 30

    /// Chunk sizes in characters (`ReadingChunker`): English, then Chinese (CJK characters).
    static let englishChunk = 250...650
    static let chineseChunk = 80...180
    /// The first chunk is small, so the first request comes back fast (Gemini sends nothing until it's done).
    static let firstEnglishChunk = 250
    static let firstChineseChunk = 80
    static let firstChunkSentences = 2
    /// A longer selection is cut here (at a paragraph or sentence end).
    static let maxCharacters = 20_000

    /// Fewer seconds of audio than chars ÷ this looks like a skipped passage: the chunk is asked again once.
    static let englishCharsPerSecond: Double = 25
    static let chineseCharsPerSecond: Double = 7

    /// Saved readings are deleted after this long.
    static let keepFor: TimeInterval = 7 * 24 * 3600

    /// ⏮ more than this far into a chunk restarts it; otherwise it goes to the previous one.
    static let restartAfter: TimeInterval = 2

    /// The pill's speed chip: each click the next, after the last back to the first. Pitch stays.
    static let speeds: [Double] = [1, 1.1, 1.2, 1.3, 1.5, 1.7, 2]

    static func nextSpeed(after speed: Double) -> Double {
        let index = speeds.firstIndex(of: snapSpeed(speed)) ?? 0
        return speeds[(index + 1) % speeds.count]
    }

    /// The step nearest `value` (a saved value that isn't one, say from an older build).
    static func snapSpeed(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return speeds.min { abs($0 - value) < abs($1 - value) } ?? 1
    }

    /// "1×", "1.5×", "2×".
    static func speedLabel(_ speed: Double) -> String {
        (speed == speed.rounded() ? String(Int(speed)) : String(format: "%.1f", speed)) + "×"
    }

    /// Reader violet, #B794FF: the bars, the edge while playing, the progress line.
    static let violet = (red: CGFloat(183), green: CGFloat(148), blue: CGFloat(255))

    /// The reader pill's bottom edge above the screen's visible bottom: the dictation pill's spot
    /// plus its height plus a 10 pt gap, so the two never overlap.
    static let pillBottom: CGFloat = OverlayWindow.bottomMargin + PillLayout.height + 10
}
