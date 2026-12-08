import Foundation

/// Catches a polish that translated instead of cleaning up. On mixed Chinese/English dictation
/// Apple's on-device model sometimes turns the English into Chinese ("这个 feature 的 UI 太 ugly 了"
/// → "这个功能的用户界面太糟糕了"). A prompt change cost self-correction quality, so this checks the
/// answer instead: when the transcript has Chinese and the polish dropped most of its English
/// words, `PolishService` uses the transcript, as if polish had returned nothing.
///
/// Measured (46 synthetic mixed clips, Apple polish): mixed-speech error 17.2% → 13.2% from Qwen's
/// transcript, 26.6% → 21.0% from Nano's; on the 88-case polish set it fired twice and changed no
/// pass/fail; on 30 real corrected dictations it fired once or twice, neutral. It checks only Apple's
/// answers (`PolishBackend.guardsTranslation`): cloud polish fixes misheard English ("get hub" →
/// GitHub), and in a dictation whose only English is that term the guard would undo the fix.
enum PolishGuard {
    /// Why the transcript was used, for History and the kept recording.
    static let message = "Translated your English words, so your words were used unpolished."

    /// Fillers and function words that polish may rightly drop.
    static let ignored: Set<String> = Set(
        "um uh uhm erm like you know yeah so okay ok oh hmm the a an of and i to".split(separator: " ").map(String.init))

    /// True when `raw` has a CJK character and `polished` kept under half of raw's English words
    /// (as a multiset, ignoring case and `ignored`). False when raw has none to keep.
    static func translatedEnglish(raw: String, polished: String) -> Bool {
        guard hasCJK(raw) else { return false }
        let (kept, total) = keptWords(raw: raw, polished: polished)
        return total > 0 && Double(kept) < 0.5 * Double(total)
    }

    /// Of raw's English words (fillers left out), how many polish kept, and how many there were.
    static func keptWords(raw: String, polished: String) -> (kept: Int, total: Int) {
        var want: [String: Int] = [:]
        for word in words(raw) where !ignored.contains(word) { want[word, default: 0] += 1 }
        var have: [String: Int] = [:]
        for word in words(polished) { have[word, default: 0] += 1 }
        let kept = want.reduce(0) { $0 + min($1.value, have[$1.key] ?? 0) }
        return (kept, want.values.reduce(0, +))
    }

    /// A character in U+3400–U+9FFF (CJK ideographs, extension A included).
    static func hasCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
    }

    /// Lowercased English words, as the regex `[a-z][a-z0-9']+` finds them: ASCII only, two
    /// characters or more (as the Python measurement did).
    static func words(_ text: String) -> [String] {
        var result: [String] = [], current = String.UnicodeScalarView()
        func flush() {
            if current.count >= 2 { result.append(String(current)) }
            current = String.UnicodeScalarView()
        }
        for scalar in text.lowercased().unicodeScalars {
            let v = scalar.value
            let letter = (0x61...0x7A).contains(v)
            let tail = letter || (0x30...0x39).contains(v) || v == 0x27
            if current.isEmpty ? letter : tail {
                current.append(scalar)
            } else {
                flush()
                if letter { current.append(scalar) }
            }
        }
        flush()
        return result
    }
}
