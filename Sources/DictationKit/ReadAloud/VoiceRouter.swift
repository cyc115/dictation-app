import Foundation

/// Which voice reads a selection, decided once per reading so it never changes mid-read: any
/// Chinese character anywhere → Gemini (reads Chinese and English); otherwise Simba (English, streams).
enum VoiceRouter {
    static func voice(for selection: String) -> ReadAloudConfig.Voice {
        isChinese(selection) ? ReadAloudConfig.chinese : ReadAloudConfig.english
    }

    static func isChinese(_ text: String) -> Bool { text.contains(where: ReadingChunker.isChinese) }
}
