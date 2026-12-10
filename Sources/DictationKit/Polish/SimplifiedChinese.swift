import Foundation

extension String {
    /// Traditional Chinese characters as Simplified (ICU's Hant-Hans); everything else as is. Cohere
    /// Nano (Max Speed) often writes Traditional (說, 裡, 沒, 嗎), and polish didn't always convert it,
    /// though v7 says to: done here on every transcript and polished text, as Yap's keyboard does.
    var simplifiedChinese: String {
        guard unicodeScalars.contains(where: PolishScore.isCJK) else { return self }
        return applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? self
    }
}
