import Foundation

/// A selection → the chunks read aloud, one voice request each: about a paragraph (short ones
/// joined, long ones split at a sentence end), the first one small so the first audio comes fast.
///
/// Sizes are in characters: English 250–650, Chinese 80–180 (`ReadAloudConfig`). With any Chinese in
/// the selection (the Chinese voice) a Chinese character counts as one and the rest as 180/650 of one,
/// so mixed text stays inside what Gemini was tested to read every word of (667 English / 187 Chinese).
enum ReadingChunker {
    struct Limits: Equatable {
        let range: ClosedRange<Int>
        let first: Int
        let chinese: Bool

        static let english = Limits(range: ReadAloudConfig.englishChunk, first: ReadAloudConfig.firstEnglishChunk, chinese: false)
        static let chinese = Limits(range: ReadAloudConfig.chineseChunk, first: ReadAloudConfig.firstChineseChunk, chinese: true)

        /// `text`'s size against these limits.
        func size(_ text: String) -> Double {
            guard chinese else { return Double(text.count) }
            let other = Double(ReadAloudConfig.chineseChunk.upperBound) / Double(ReadAloudConfig.englishChunk.upperBound)
            return text.reduce(0) { $0 + (ReadingChunker.isChinese($1) ? 1 : other) }
        }
    }

    /// The chunks of `text`, with the limits of the voice that reads it (`VoiceRouter`).
    static func chunks(_ text: String) -> [String] {
        chunks(text, limits: VoiceRouter.isChinese(text) ? .chinese : .english)
    }

    static func chunks(_ text: String, limits: Limits) -> [String] {
        var paragraphs = self.paragraphs(text).map { sentences($0, limits: limits) }.filter { !$0.isEmpty }
        guard !paragraphs.isEmpty else { return [] }
        var chunks = [first(of: &paragraphs[0], limits: limits)]
        if paragraphs[0].isEmpty { paragraphs.removeFirst() }
        var current: String?
        func flush() {
            if let current { chunks.append(current) }
            current = nil
        }
        let max = Double(limits.range.upperBound), min = Double(limits.range.lowerBound)
        for sentences in paragraphs {
            for piece in pack(sentences, upTo: max, limits: limits) {
                if let joined = current.map({ $0 + "\n" + piece }), limits.size(joined) <= max {
                    current = joined
                } else {
                    flush()
                    current = piece
                }
                if let current, limits.size(current) >= min { flush() }
            }
        }
        flush()
        return chunks
    }

    /// The first chunk, taken off the front of the first paragraph's sentences: at most
    /// `firstChunkSentences` of them and `limits.first` characters (a longer first sentence is cut at a
    /// word or comma, the rest left for the next chunk).
    private static func first(of sentences: inout [String], limits: Limits) -> String {
        var taken: [String] = []
        while taken.count < ReadAloudConfig.firstChunkSentences, let next = sentences.first,
              limits.size((taken + [next]).joined(separator: " ")) <= Double(limits.first) {
            taken.append(sentences.removeFirst())
        }
        if !taken.isEmpty { return taken.joined(separator: " ") }
        let (head, rest) = cut(sentences.removeFirst(), at: Double(limits.first), limits: limits)
        if !rest.isEmpty { sentences.insert(rest, at: 0) }
        return head
    }

    /// Sentences packed into pieces of at most `max`, each ending at a sentence end.
    private static func pack(_ sentences: [String], upTo max: Double, limits: Limits) -> [String] {
        var pieces: [String] = [], current = ""
        for sentence in sentences {
            let joined = current.isEmpty ? sentence : current + " " + sentence
            if limits.size(joined) <= max {
                current = joined
            } else {
                if !current.isEmpty { pieces.append(current) }
                current = sentence
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// The selection's paragraphs: one per line, trimmed, with list bullets taken off and blank lines dropped.
    static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { line in
            var line = line.trimmingCharacters(in: .whitespaces)
            if let bullet = line.first, "-*•·◦‣▪–—".contains(bullet) {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            return line
        }.filter { line in line.contains { $0.isLetter || $0.isNumber } }
    }

    /// A paragraph's sentences, each ending at `. ! ? 。！？` (with any closing quote or bracket after
    /// it; "." only before a space or the end, so "3.5" and "e.g.," stay whole). One longer than
    /// `limits.range.upperBound` is cut at the limit, at a word or comma where there's one.
    static func sentences(_ paragraph: String, limits: Limits) -> [String] {
        let characters = Array(paragraph)
        var sentences: [String] = [], start = 0, i = 0
        while i < characters.count {
            let c = characters[i]
            var end: Int?
            if "。！？".contains(c) {
                end = i
            } else if "!?".contains(c) || (c == "." && !isAbbreviation(characters[..<i])),
                      i + 1 == characters.count || characters[i + 1].isWhitespace || "\"'”’)]」』".contains(characters[i + 1]) {
                end = i
            }
            if var end {
                while end + 1 < characters.count, "\"'”’)]」』".contains(characters[end + 1]) { end += 1 }
                sentences.append(String(characters[start...end]).trimmingCharacters(in: .whitespaces))
                start = end + 1
                i = end
            }
            i += 1
        }
        if start < characters.count { sentences.append(String(characters[start...]).trimmingCharacters(in: .whitespaces)) }
        let max = Double(limits.range.upperBound)
        return sentences.filter { !$0.isEmpty }.flatMap { sentence -> [String] in
            var pieces: [String] = [], rest = sentence
            while limits.size(rest) > max {
                let (head, tail) = cut(rest, at: max, limits: limits)
                pieces.append(head)
                rest = tail
            }
            return rest.isEmpty ? pieces : pieces + [rest]
        }
    }

    /// Words whose "." isn't a sentence end: titles, and initials or "e.g."-style ones (J., U.S., e.g., i.e.).
    private static let titles: Set = ["mr", "mrs", "ms", "dr", "prof", "st", "vs", "jr", "sr", "no", "fig"]

    /// Whether the word just before a "." (`before` ends there) is an abbreviation, not a sentence's last word.
    private static func isAbbreviation(_ before: ArraySlice<Character>) -> Bool {
        let word = String(before.reversed().prefix { !$0.isWhitespace && $0 != "(" }.reversed()).lowercased()
        guard !word.isEmpty else { return false }
        if titles.contains(word) { return true }
        // Single letters between dots: "j", "u.s", "e.g", "i.e".
        return word.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { $0.count == 1 && $0.first!.isLetter }
    }

    /// `text` cut to at most `size`: at the last space or comma that fits, else exactly there.
    private static func cut(_ text: String, at size: Double, limits: Limits) -> (String, String) {
        let characters = Array(text)
        var fits = 0, total = 0.0
        while fits < characters.count {
            total += limits.size(String(characters[fits]))
            if total > size { break }
            fits += 1
        }
        guard fits < characters.count else { return (text, "") }
        let breakAt = (characters[..<fits].lastIndex { $0.isWhitespace || ",，、;；:：".contains($0) }).map { $0 + 1 }
        let at = breakAt.flatMap { $0 > fits / 2 ? $0 : nil } ?? max(fits, 1)
        return (String(characters[..<at]).trimmingCharacters(in: .whitespaces),
                String(characters[at...]).trimmingCharacters(in: .whitespaces))
    }

    /// A Chinese character (a CJK ideograph), counted against the Chinese limits.
    static func isChinese(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.isIdeographic }
    }
}
