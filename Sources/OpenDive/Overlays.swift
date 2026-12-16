import AppKit

/// Composer: a glass capsule ("Control computer") that flies out of the Dock,
/// with a dismiss × on its corner and a microphone (macOS Dictation). On submit it flies to
/// the pointer, where the companion takes over. ↑/↓ walk the launcher history.
@MainActor final class Composer: NSObject, NSTextFieldDelegate {
    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    var canSubmit: () -> Bool = { true }
    var onSubmit: ((String) -> Void)?
    var onClose: (() -> Void)?
    /// Mic button: start or end a voice conversation.
    var onVoice: (() -> Void)?
    /// A voice session is open: the placeholder becomes "Talk or type" and the mic fills.
    var voice = false {
        didSet {
            guard voice != oldValue else { return }
            setPlaceholder(voice ? "Talk or type" : "Control computer")
            mic.image = NSImage(systemSymbolName: voice ? "mic.fill" : "mic", accessibilityDescription: nil)
            mic.contentTintColor = voice ? NSColor.systemBlue : NSColor(white: 0.35, alpha: 1)
            mic.toolTip = voice ? "Stop Voice" : "Speak to OpenDive"
        }
    }
    private var mic = NSButton()
    /// Placeholder switches while a task runs (typing then steers it).
    var running = false {
        didSet {
            closeButton.toolTip = running ? "Stop and hide composer" : "Close composer"
            closeButton.setAccessibilityLabel(closeButton.toolTip)
        }
    }
    private lazy var closeButton = CircleButton(symbol: "xmark", diameter: 28) { [weak self] in
        guard let self else { return }
        if let onClose { onClose() } else { dismiss() }
    }

    private let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let field = NSTextField()
    private var history: [String] = UserDefaults.standard.stringArray(forKey: "launcherHistory") ?? []
    private var historyIndex: Int?
    private var hiding = false

    static let capsule = NSSize(width: 460, height: 56)
    /// Room around the capsule for the × and the shadow.
    static let inset: CGFloat = 18

    var isVisible: Bool { panel.isVisible && !hiding }

    override init() {
        super.init()
        build()
    }

    func toggle() { isVisible ? dismiss() : show() }

    /// Opens the composer with `text` filled in; the user still presses Return to run it.
    func show(prefilled text: String) {
        show()
        field.stringValue = text
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    func show() {
        hiding = false
        let final = restingFrame()
        if !panel.isVisible {
            // Fly up out of the Dock: start small and low, spring into place.
            // Never resize the panel: autoresizing would squash the subviews irreversibly.
            let start = final.offsetBy(dx: 0, dy: dockY() - final.minY - final.height * 0.5)
            panel.setFrame(start, display: false)
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.42
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.25, 0.36, 1)
                panel.animator().setFrame(final, display: true)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.setFrame(final, display: true)
            panel.alphaValue = 1
            panel.makeKeyAndOrderFront(nil)
        }
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// Back into the Dock.
    func dismiss() {
        guard panel.isVisible, !hiding else { return }
        hiding = true
        let f = panel.frame
        let end = f.offsetBy(dx: 0, dy: dockY() - f.minY - f.height * 0.5)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(end, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { if self?.hiding == true { self?.panel.orderOut(nil); self?.hiding = false } }
        })
    }

    /// Flies to the pointer and fades, handing over to the companion.
    /// Flies to the pointer and fades (a task started; the companion takes over there).
    func flyToPointer() {
        guard panel.isVisible, !hiding else { return }
        hiding = true
        let m = NSEvent.mouseLocation
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.32
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.2, 1)
            let f = panel.frame
            panel.animator().setFrame(f.offsetBy(dx: m.x - f.minX - Self.inset, dy: m.y - f.maxY + Self.inset), display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { if self?.hiding == true { self?.panel.orderOut(nil); self?.hiding = false } }
        })
    }

    private func screen() -> NSScreen {
        NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }
    private func dockY() -> CGFloat { screen().frame.minY + 10 }

    /// Bottom center, just above the Dock.
    private func restingFrame() -> NSRect {
        let v = screen().visibleFrame
        let w = Self.capsule.width + Self.inset * 2, h = Self.capsule.height + Self.inset * 2
        return NSRect(x: v.midX - w / 2, y: v.minY + 22 - Self.inset, width: w, height: h)
    }

    // MARK: build

    private func build() {
        panel.level = .floating
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let i = Self.inset
        let root = DragView(frame: NSRect(x: 0, y: 0, width: Self.capsule.width + 2 * i, height: Self.capsule.height + 2 * i))
        root.wantsLayer = true

        // Soft shadow host (the glass itself clips, so the shadow lives on a sibling layer).
        let shadow = NSView(frame: NSRect(x: i, y: i, width: Self.capsule.width, height: Self.capsule.height))
        shadow.wantsLayer = true
        shadow.layer?.cornerRadius = Self.capsule.height / 2
        shadow.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.01).cgColor
        shadow.layer?.shadowColor = NSColor.black.cgColor
        shadow.layer?.shadowOpacity = 0.16
        shadow.layer?.shadowRadius = 14
        shadow.layer?.shadowOffset = CGSize(width: 0, height: -4)
        shadow.layer?.shadowPath = CGPath(roundedRect: shadow.bounds, cornerWidth: Self.capsule.height / 2, cornerHeight: Self.capsule.height / 2, transform: nil)
        shadow.layer?.shadowOpacity = 0.22
        shadow.autoresizingMask = [.width, .height]
        root.addSubview(shadow)

        let glass = NSVisualEffectView(frame: shadow.frame)
        glass.material = .popover; glass.blendingMode = .behindWindow; glass.state = .active
        glass.appearance = NSAppearance(named: .aqua)
        // NSVisualEffectView ignores layer clipping when it blurs behind the window; the
        // capsule shape has to be its maskImage (a stretchable rounded rect).
        glass.maskImage = Self.capsuleMask(radius: Self.capsule.height / 2)
        glass.wantsLayer = true
        glass.layer?.cornerRadius = Self.capsule.height / 2
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        let rim = PassThroughView(frame: shadow.frame)
        rim.wantsLayer = true
        rim.layer?.cornerRadius = Self.capsule.height / 2
        rim.layer?.borderWidth = 0.5
        rim.layer?.borderColor = NSColor.black.withAlphaComponent(0.10).cgColor
        rim.autoresizingMask = [.width, .height]
        glass.autoresizingMask = [.width, .height]
        let tint = NSView(frame: glass.bounds)
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.84).cgColor
        tint.autoresizingMask = [.width, .height]
        glass.addSubview(tint)
        root.addSubview(glass)
        root.addSubview(rim)

        field.frame = NSRect(x: 26, y: (Self.capsule.height - 24) / 2, width: Self.capsule.width - 26 - 56, height: 24)
        setPlaceholder("Control computer")
        field.font = .systemFont(ofSize: 18, weight: .medium)
        field.textColor = NSColor(white: 0.12, alpha: 1)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.cell?.isScrollable = true; field.cell?.wraps = false
        field.delegate = self
        field.autoresizingMask = [.width]
        glass.addSubview(field)

        mic = NSButton(image: NSImage(systemSymbolName: "mic", accessibilityDescription: "Speak to OpenDive")!,
                       target: self, action: #selector(dictate))
        mic.isBordered = false
        mic.symbolConfiguration = .init(pointSize: 18, weight: .regular)
        mic.contentTintColor = NSColor(white: 0.35, alpha: 1)
        mic.frame = NSRect(x: Self.capsule.width - 48, y: (Self.capsule.height - 32) / 2, width: 32, height: 32)
        mic.autoresizingMask = [.minXMargin]
        mic.toolTip = "Speak to OpenDive"
        glass.addSubview(mic)

        // Dismiss × on the top-left corner, overlapping the capsule edge.
        let close = closeButton
        close.frame.origin = NSPoint(x: i - 10, y: i + Self.capsule.height - 18)
        close.autoresizingMask = [.maxXMargin, .minYMargin]
        close.toolTip = "Close composer"
        root.addSubview(close)

        // Size the panel BEFORE installing the content: a 0×0 panel would autoresize the
        // subviews to negative sizes, and growing it back leaves them wrong (the glass then
        // overflows the window and only one corner looks rounded). The panel never changes
        // size afterwards, so subviews keep fixed frames.
        root.autoresizesSubviews = false
        panel.setContentSize(root.frame.size)
        panel.contentView = root
    }

    static func capsuleMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }

    private func setPlaceholder(_ text: String) {
        field.placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor(white: 0.45, alpha: 1), .font: NSFont.systemFont(ofSize: 18, weight: .medium)])
    }

    @objc private func dictate() {
        onVoice?()
    }

    // MARK: keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, canSubmit() else { return true }
            history.removeAll { $0 == text }
            history.append(text)
            if history.count > 50 { history.removeFirst(history.count - 50) }
            UserDefaults.standard.set(history, forKey: "launcherHistory")
            historyIndex = nil
            field.stringValue = ""
            flyToPointer()
            onSubmit?(text)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss(); return true
        case #selector(NSResponder.moveUp(_:)):
            guard !history.isEmpty else { return false }
            let i = max(0, (historyIndex ?? history.count) - 1)
            historyIndex = i; field.stringValue = history[i]
            field.currentEditor()?.moveToEndOfDocument(nil)
            return true
        case #selector(NSResponder.moveDown(_:)):
            guard let i = historyIndex else { return false }
            if i + 1 < history.count { historyIndex = i + 1; field.stringValue = history[i + 1] }
            else { historyIndex = nil; field.stringValue = "" }
            return true
        default:
            return false
        }
    }
}

/// Small white glass circle with an SF Symbol (the × buttons).
final class CircleButton: NSView {
    private let action: () -> Void
    private let image: NSImageView
    private var hover = false { didSet { needsDisplay = true } }

    init(symbol: String, diameter: CGFloat, action: @escaping () -> Void) {
        self.action = action
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: diameter * 0.42, weight: .semibold))!
        image = NSImageView(image: img)
        image.contentTintColor = NSColor(white: 0.3, alpha: 1)
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.18; layer?.shadowRadius = 5; layer?.shadowOffset = CGSize(width: 0, height: -1)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Close")
        image.frame = bounds
        image.imageScaling = .scaleNone
        addSubview(image)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        (hover ? NSColor(white: 0.97, alpha: 1) : NSColor(white: 1, alpha: 0.94)).setFill()
        let p = NSBezierPath(ovalIn: r); p.fill()
        NSColor.black.withAlphaComponent(0.1).setStroke(); p.lineWidth = 0.5; p.stroke()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
}

/// Decoration that never takes clicks.
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Background that drags its window (the composer can be moved anywhere).
final class DragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
