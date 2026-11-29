import AppKit
import ApplicationServices

/// The text selected in the front app, for Read Aloud.
///
/// 1. Accessibility: the focused element's selected text (native apps, most text boxes).
/// 2. Otherwise ⌘C: the clipboard is saved (every item, every type, as `TextInjector` does), ⌘C
///    pressed, the copy waited for (`changeCount` moving, up to `wait`), read, and the clipboard put back.
///
/// It logs which way it went and how many characters, never the text, so the installed build can
/// show it working in Chrome, Safari, Notes and an Electron app (`log show … category == "readaloud"`).
struct SelectionReader {
    enum Outcome: Equatable {
        case text(String)
        /// Nothing selected (or nothing that ⌘C copies).
        case empty
        /// The app isn't allowed to read other apps or press keys.
        case noAccessibility
    }

    /// Which way the selection was read, as the log says it.
    enum Path: String {
        case accessibility = "AX"
        case copy = "⌘C"
    }

    /// Tests use a private one; the app the general clipboard.
    let pasteboard: NSPasteboard
    let log: CloudLog
    var isTrusted: () -> Bool = { AXIsProcessTrusted() }
    /// The focused element's selected text; nil when it has none or won't say.
    var accessibilitySelection: () -> String? = { SelectionReader.focusedSelection() }
    var pressCopy: () -> Void = { TextInjector.press(0x08, flags: .maskCommand, source: .hidSystemState, gap: 0.03) }  // 0x08 = C
    var poll: TimeInterval = 0.02
    var wait: TimeInterval = 0.4
    /// After `wait`, a copy that still lands this soon has the clipboard put back (a slow app's ⌘C).
    var lateCopy: TimeInterval = 1

    @MainActor
    func read() async -> Outcome {
        guard isTrusted() else {
            log.notice("selection: no Accessibility permission")
            return .noAccessibility
        }
        if let text = accessibilitySelection(), Self.hasWords(text) { return finish(text, path: .accessibility) }
        let saved = Self.save(pasteboard)
        let before = pasteboard.changeCount
        pressCopy()
        let deadline = Date().addingTimeInterval(wait)
        while pasteboard.changeCount == before, Date() < deadline { try? await Task.sleep(for: .seconds(poll)) }
        guard pasteboard.changeCount != before else {
            log.notice("selection: none (\(Path.copy.rawValue) copied nothing in \(CloudLog.seconds(wait)))")
            let pasteboard = self.pasteboard
            DispatchQueue.main.asyncAfter(deadline: .now() + lateCopy) {
                if pasteboard.changeCount != before { Self.restore(saved, to: pasteboard) }
            }
            return .empty
        }
        // The count moves on the app's clearContents, a moment before it writes the text.
        var copied = pasteboard.string(forType: .string)
        for _ in 0..<5 where copied == nil {
            try? await Task.sleep(for: .seconds(poll))
            copied = pasteboard.string(forType: .string)
        }
        Self.restore(saved, to: pasteboard)
        guard let copied, Self.hasWords(copied) else {
            log.notice("selection: none (\(Path.copy.rawValue) copied no text)")
            return .empty
        }
        return finish(copied, path: .copy)
    }

    /// Cut to `ReadAloudConfig.maxCharacters` if longer; logged.
    private func finish(_ text: String, path: Path) -> Outcome {
        let kept = Self.cut(text, to: ReadAloudConfig.maxCharacters)
        if kept.count < text.count {
            log.notice("selection: \(path.rawValue), \(text.count) chars, cut to \(kept.count)")
        } else {
            log.info("selection: \(path.rawValue), \(text.count) chars")
        }
        return .text(kept)
    }

    static func hasWords(_ text: String) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

    /// At most `max` characters, ending at the last paragraph end that fits, else the last sentence
    /// end, else exactly `max`.
    static func cut(_ text: String, to max: Int) -> String {
        guard text.count > max else { return text }
        let head = String(text.prefix(max))
        let half = head.index(head.startIndex, offsetBy: max / 2)
        if let paragraph = head.range(of: "\n", options: .backwards), paragraph.lowerBound > half {
            return String(head[..<paragraph.lowerBound])
        }
        if let sentence = head.lastIndex(where: { ".!?。！？".contains($0) }), sentence > half {
            return String(head[...sentence])
        }
        return head
    }

    /// Everything on the clipboard: each item's data in every type it has.
    static func save(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        pasteboard.pasteboardItems?.map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        } ?? []
    }

    static func restore(_ saved: [[NSPasteboard.PasteboardType: Data]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let items: [NSPasteboardItem] = saved.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    /// The front app's focused element's selected text (0.1 s limit, so a hung app doesn't hold it up).
    static func focusedSelection() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let field = TextSpot.focusedElement(of: app.processIdentifier) else { return nil }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextAttribute as CFString, &selected) == .success else { return nil }
        return selected as? String
    }
}
