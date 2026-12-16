import AppKit

/// The pointer stays visible while targeting. Terminal marks never imply that
/// a stopped or failed task succeeded.
enum CompanionMark: Equatable {
    case pointer, listening, stopped, complete, failed

    var symbol: String? {
        switch self {
        case .pointer: nil
        case .listening: "waveform"
        case .stopped: "stop.fill"
        case .complete: "checkmark"
        case .failed: "exclamationmark"
        }
    }

    @MainActor func glyph(size: CGFloat) -> NSImage? {
        guard let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .bold)) else { return nil }
        return image.withSymbolConfiguration(.init(pointSize: size, weight: .bold, scale: .large).applying(.init(paletteColors: [.white])))
    }

    @MainActor func dockImage(base: NSImage) -> NSImage {
        guard let glyph = glyph(size: self == .stopped ? 23 : 30) else { return base }
        let result = NSImage(size: NSSize(width: 128, height: 128))
        result.lockFocus()
        base.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
        let circle = NSRect(x: 38, y: 45, width: 52, height: 52)
        NSColor(srgbRed: 0.035, green: 0.22, blue: 0.44, alpha: 1).setFill()
        NSBezierPath(ovalIn: circle).fill()
        let extent: CGFloat = self == .stopped ? 25 : 36
        let scale = extent / max(glyph.size.width, glyph.size.height)
        let width = glyph.size.width * scale, height = glyph.size.height * scale
        glyph.draw(in: NSRect(x: circle.midX - width / 2, y: circle.midY - height / 2, width: width, height: height))
        result.unlockFocus()
        return result
    }
}

extension CompanionMark {
    /// Keep the application icon intact for Finder and the permissions guide.
    @MainActor func display(on tile: NSDockTile, base: NSImage) {
        if self == .pointer {
            tile.contentView = nil
        } else {
            let view = NSImageView(frame: NSRect(origin: .zero, size: tile.size))
            view.imageScaling = .scaleProportionallyUpOrDown
            view.image = dockImage(base: base)
            tile.contentView = view
        }
        tile.display()
    }
}
