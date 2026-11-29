import AppKit

/// The reader pill: its own small panel one row above the dictation pill's spot, so the two never
/// cover each other (the dictation pill, its processing ripple and result messages keep their place).
/// Draws `ReaderLook`s; `ReadAloud` decides them. Sharing a panel with the dictation pill is a later refactor.
final class ReaderPill {
    let view: ReaderPillView
    private(set) var panel: NSPanel?
    /// Snapshot tests swap in one with a fixed scale, as the dictation pill's (`OverlayWindow.makePanel`).
    var makePanel: (NSRect) -> NSPanel = {
        NSPanel(contentRect: $0, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }
    /// Clear room around the pill in its window, for its shadow.
    static let margin = OverlayWindow.glowMargin

    init(onClose: @escaping () -> Void, onBack: @escaping () -> Void, onToggle: @escaping () -> Void, onNext: @escaping () -> Void,
         onSpeed: @escaping () -> Void = {}) {
        view = ReaderPillView(onClose: onClose, onBack: onBack, onToggle: onToggle, onNext: onNext, onSpeed: onSpeed)
    }

    var isVisible: Bool { panel?.isVisible == true }

    func show() {
        if panel == nil { build() }
        guard let panel else { return }
        let m = Self.margin, width = ReaderLook.width + 2 * m
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: visible.minY + ReadAloudConfig.pillBottom - m,
                              width: width, height: PillLayout.height + 2 * m), display: true)
        if !panel.isVisible {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    func hide() { panel?.orderOut(nil) }

    func apply(_ look: ReaderLook) {
        view.apply(look)
        // Centred in a window as wide as the open pill, so opening out never resizes the window.
        let frame = NSRect(x: Self.margin + (ReaderLook.width - look.width) / 2, y: Self.margin, width: look.width, height: PillLayout.height)
        guard frame != view.frame else { return }
        view.frame = frame
        panel?.invalidateShadow()
    }

    private func build() {
        let m = Self.margin
        let panel = makePanel(NSRect(x: 0, y: 0, width: ReaderLook.width + 2 * m, height: PillLayout.height + 2 * m))
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        content.autoresizingMask = [.width, .height]
        content.wantsLayer = true
        content.addSubview(view)
        panel.contentView = content
        self.panel = panel
    }
}

/// The pill itself, `look.width` × 40: ✕ · bars over the caption · ⏮ ⏯ ⏭, the progress hairline
/// along the bottom. Buttons are `CircleButton`s, so pressing one doesn't bring the app forward.
final class ReaderPillView: NSView {
    private let onToggle: () -> Void
    private(set) lazy var closeButton = button("xmark", "Stop reading", fill: NSColor(white: 1, alpha: 0.18), tint: .white, id: "reader.close", action: onClose)
    private(set) lazy var backButton = button("backward.end.fill", "Previous paragraph", fill: .clear, tint: .white, id: "reader.back", action: onBack)
    private(set) lazy var nextButton = button("forward.end.fill", "Next paragraph", fill: .clear, tint: .white, id: "reader.next", action: onNext)
    /// Remade when its symbol changes (`CircleButton`'s is fixed).
    private(set) var toggleButton: CircleButton?
    private var toggle: ReaderLook.Toggle?
    let bars = ReaderBarsView()
    let caption = NSTextField(labelWithString: "")
    private let progress = NSView()
    private let onClose: () -> Void, onBack: () -> Void, onNext: () -> Void
    private(set) var look: ReaderLook?
    /// Between the caption and ⏮: the speed, a click for the next step.
    let speedChip: SpeedChip
    /// The look last laid out, bars left out.
    private var laidOut: ReaderLook?

    init(onClose: @escaping () -> Void, onBack: @escaping () -> Void, onToggle: @escaping () -> Void, onNext: @escaping () -> Void,
         onSpeed: @escaping () -> Void = {}) {
        speedChip = SpeedChip(action: onSpeed)
        self.onClose = onClose
        self.onBack = onBack
        self.onToggle = onToggle
        self.onNext = onNext
        super.init(frame: NSRect(x: 0, y: 0, width: ReaderLook.preparingWidth, height: PillLayout.height))
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.06, alpha: 0.92).cgColor
        layer?.cornerRadius = PillLayout.height / 2
        layer?.masksToBounds = true  // the hairline stays inside the rounded ends
        caption.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        caption.textColor = NSColor(white: 1, alpha: 0.62)
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingTail
        caption.setAccessibilityIdentifier("reader.caption")
        progress.wantsLayer = true
        progress.layer?.cornerRadius = 0.75
        progress.layer?.backgroundColor = NSColor(rgba: ReaderLook.violet()).cgColor
        for view in [bars, caption, progress, closeButton, backButton, nextButton, speedChip] as [NSView] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Read aloud controls")
        setAccessibilityIdentifier("reader.pill")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func button(_ symbol: String, _ label: String, fill: NSColor, tint: NSColor, id: String, action: @escaping () -> Void) -> CircleButton {
        let button = CircleButton(symbol: symbol, label: label, fill: fill, tint: tint, action: action)
        button.setAccessibilityIdentifier(id)
        return button
    }

    /// Where the bars sit: centred in the space right of ✕ while preparing, over the caption once open.
    static func barsFrame(width: CGFloat) -> NSRect {
        let t = (width - ReaderLook.preparingWidth) / (ReaderLook.width - ReaderLook.preparingWidth)
        let preparing = NSRect(x: 40, y: (PillLayout.height - ReaderLook.barHeight) / 2, width: ReaderLook.preparingWidth - 48, height: ReaderLook.barHeight)
        let open = NSRect(x: 41, y: 17, width: 96, height: ReaderLook.barHeight)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        return NSRect(x: mix(preparing.minX, open.minX), y: mix(preparing.minY, open.minY), width: mix(preparing.width, open.width),
                      height: ReaderLook.barHeight)
    }

    func apply(_ look: ReaderLook) {
        self.look = look
        bars.show(levels: look.levels, alphas: look.barAlphas)
        // Only the bars move every frame; the rest is laid out again when it changes.
        var still = look
        (still.levels, still.barAlphas) = ([], [])
        guard still != laidOut else { return }
        laidOut = still
        let w = look.width, pad = PillLayout.pad, size = PillLayout.button
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.borderWidth = look.edgeWidth
        layer?.borderColor = NSColor(rgba: look.edgeColor).cgColor
        // Inside the edge, as the design has it: a layer's border draws over what it holds.
        progress.frame = NSRect(x: 20, y: look.edgeWidth, width: (w - 40) * look.progress, height: 1.5)
        progress.alphaValue = look.progressAlpha
        CATransaction.commit()
        closeButton.frame = NSRect(x: pad, y: pad, width: size, height: size)
        nextButton.frame = NSRect(x: w - pad - size, y: pad, width: size, height: size)
        let toggleFrame = NSRect(x: nextButton.frame.minX - 2 - size, y: pad, width: size, height: size)
        backButton.frame = NSRect(x: toggleFrame.minX - 2 - size, y: pad, width: size, height: size)
        if look.toggle != toggle { remakeToggle(look.toggle) }
        toggleButton?.frame = toggleFrame
        bars.frame = Self.barsFrame(width: w)
        caption.stringValue = look.caption
        let text = ceil(caption.intrinsicContentSize.width) + 10  // room for the wider advances text gets at 2×
        // Centred under the bars; a long one ("Stopped early · 3 of 5") may run into ⏮'s clear edge, not its symbol.
        let captionWidth = max(108, min(text, 128)), center = bars.frame.midX
        speedChip.frame = NSRect(x: backButton.frame.minX - 4 - ReaderLook.speedChipWidth, y: (PillLayout.height - 18) / 2,
                                 width: ReaderLook.speedChipWidth, height: 18)
        speedChip.text = look.speed
        caption.frame = NSRect(x: min(max(center - captionWidth / 2, 32), speedChip.frame.minX - 2 - captionWidth), y: 4,
                               width: captionWidth, height: 13)
        let controls = look.controlsAlpha
        for view in [caption, backButton, nextButton, speedChip] as [NSView] + [toggleButton].compactMap({ $0 }) {
            view.alphaValue = controls
            view.isHidden = controls == 0
        }
        if controls > 0, !look.nextEnabled { nextButton.alphaValue = 0.35 * controls }
        nextButton.setAccessibilityEnabled(look.nextEnabled)
    }

    private func remakeToggle(_ toggle: ReaderLook.Toggle) {
        toggleButton?.removeFromSuperview()
        let button = button(toggle.rawValue, toggle.label, fill: .white, tint: .black, id: "reader.toggle", action: onToggle)
        addSubview(button)
        toggleButton = button
        self.toggle = toggle
    }
}

/// The speed chip: "1.5×" in the caption's style, on a faint pill, a fixed width so the pill doesn't
/// jump as it cycles. Like `CircleButton`, a click doesn't bring the app forward.
final class SpeedChip: NSView {
    private let action: () -> Void
    private let label = NSTextField(labelWithString: "")
    private var pressed = false { didSet { layer?.backgroundColor = NSColor(white: 1, alpha: pressed ? 0.2 : 0.1).cgColor } }
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

    /// The widest step's label, with room around it.
    static var neededWidth: CGFloat {
        ReadAloudConfig.speeds.map { NSAttributedString(string: ReadAloudConfig.speedLabel($0), attributes: [.font: font]).size().width }
            .max().map { ceil($0) + 8 } ?? 0
    }

    var text = "" {
        didSet {
            guard text != oldValue else { return }
            label.stringValue = text
            setAccessibilityLabel("Speed " + text)
        }
    }

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = NSColor(white: 1, alpha: 0.1).cgColor
        label.font = Self.font
        label.textColor = NSColor(white: 1, alpha: 0.62)
        label.alignment = .center
        label.setAccessibilityElement(false)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Reading speed: the next step")
        setAccessibilityIdentifier("reader.speed")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
    }

    /// The whole chip takes the click, not its label.
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && alphaValue > 0 && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}

/// The 13 bars, in reader violet: 2.5 pt wide, 2.5 pt apart, centred; dots while sweeping.
final class ReaderBarsView: NSView {
    private var levels = Array(repeating: CGFloat(0), count: ReaderLook.barCount)
    private var alphas = Array(repeating: CGFloat(1), count: ReaderLook.barCount)
    private static let barWidth: CGFloat = 2.5, gap: CGFloat = 2.5

    func show(levels: [CGFloat], alphas: [CGFloat]) {
        guard levels != self.levels || alphas != self.alphas else { return }
        self.levels = levels
        self.alphas = alphas
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let count = levels.count, w = Self.barWidth
        let total = CGFloat(count) * w + CGFloat(count - 1) * Self.gap
        var x = (bounds.width - total) / 2
        for i in 0..<count {
            NSColor(rgba: ReaderLook.violet(alpha: alphas[i])).setFill()
            let h = max(w, levels[i] * bounds.height)
            NSBezierPath(roundedRect: NSRect(x: x, y: (bounds.height - h) / 2, width: w, height: h), xRadius: w / 2, yRadius: w / 2).fill()
            x += w + Self.gap
        }
    }
}

extension NSColor {
    /// A `PillLook` colour (0…1 components) as AppKit draws it.
    convenience init(rgba color: PillLook.RGBA) {
        self.init(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }
}
