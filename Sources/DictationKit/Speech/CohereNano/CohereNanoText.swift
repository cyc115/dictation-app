import Foundation

/// Cohere Transcribe's tokens, read from the model's tokenizer.json: the prompt's special tokens by
/// name, and decoding as the Hugging Face tokenizer's decoder does it (▁ → space, `<0xNN>` byte
/// pieces joined into UTF-8, one leading space dropped, special tokens skipped). Nothing is ever
/// encoded from text: the model takes no prompt words.
struct CohereNanoTokenizer {
    private let pieces: [Int: String]
    private let special: [String: Int]
    private let specialIDs: Set<Int>

    init(directory: URL) throws {
        try self.init(json: Data(contentsOf: directory.appendingPathComponent("tokenizer.json")))
    }

    init(json: Data) throws {
        struct File: Decodable {
            struct Added: Decodable { let id: Int; let content: String; let special: Bool }
            struct Model: Decodable { let vocab: [String: Int] }
            let addedTokens: [Added]
            let model: Model
            enum CodingKeys: String, CodingKey { case addedTokens = "added_tokens", model }
        }
        let file = try JSONDecoder().decode(File.self, from: json)
        var pieces = [Int: String](minimumCapacity: file.model.vocab.count)
        for (piece, id) in file.model.vocab { pieces[id] = piece }
        for token in file.addedTokens { pieces[token.id] = token.content }
        self.pieces = pieces
        special = Dictionary(file.addedTokens.map { ($0.content, $0.id) }, uniquingKeysWith: { first, _ in first })
        specialIDs = Set(file.addedTokens.filter(\.special).map(\.id))
    }

    /// The id of a special token such as `<|pnc|>`.
    func id(_ token: String) -> Int? { special[token] }

    /// What the model wrote, without its special tokens.
    func decode(_ ids: [Int]) -> String {
        var text = ""
        var bytes: [UInt8] = []
        func flushBytes() {
            guard !bytes.isEmpty else { return }
            // A run of byte pieces that isn't valid UTF-8 becomes one U+FFFD per byte, as Hugging Face's ByteFallback does.
            text += String(validating: bytes, as: UTF8.self) ?? String(repeating: "\u{FFFD}", count: bytes.count)
            bytes = []
        }
        for id in ids where !specialIDs.contains(id) {
            guard let piece = pieces[id] else { continue }
            if piece.count == 6, piece.hasPrefix("<0x"), piece.hasSuffix(">"), let byte = UInt8(piece.dropFirst(3).prefix(2), radix: 16) {
                bytes.append(byte)
            } else {
                flushBytes()
                text += piece.replacingOccurrences(of: "\u{2581}", with: " ")
            }
        }
        flushBytes()
        if text.hasPrefix(" ") { text.removeFirst() }
        return text
    }
}

/// How long audio is cut into pieces the model can take (35 s), and how the pieces' text is joined.
enum CohereNanoChunks {
    static let chunk = 35 * 16_000
    static let search = 5 * 16_000
    static let window = 1_600

    /// Where each piece ends: every 35 s, moved back to the quietest 0.1 s (lowest mean square) in
    /// that piece's last 5 s, so a cut falls between words. The last piece ends at `samples.count`.
    static func ends(_ samples: [Float]) -> [Int] {
        var ends: [Int] = []
        var position = 0
        while position < samples.count {
            var end = min(position + chunk, samples.count)
            if end < samples.count {
                var quietest = Float.infinity
                // The first quietest window wins, as Python's `min` picks it.
                for start in stride(from: end - search, to: end - window, by: window) {
                    var energy: Float = 0
                    for i in start..<(start + window) { energy += samples[i] * samples[i] }
                    energy /= Float(window)
                    if energy < quietest { quietest = energy; end = start }
                }
            }
            ends.append(end)
            position = end
        }
        return ends
    }

    /// The pieces' text: run together when it's mostly Chinese or Japanese characters (written
    /// without spaces), else with a space between.
    static func join(_ texts: [String]) -> String {
        texts.joined(separator: isChineseOrJapanese(texts.joined()) ? "" : " ")
    }

    /// More than half the letters are Chinese characters or kana.
    static func isChineseOrJapanese(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
            default: false
            }
        }
        let cjk = letters.filter { scalar in
            [0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F, 0x2B820...0x2CEAF,
             0xF900...0xFAFF, 0x2F800...0x2FA1F, 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F]
                .contains { $0.contains(Int(scalar.value)) }
        }
        return 2 * cjk.count > letters.count
    }
}
