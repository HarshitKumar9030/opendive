import AppKit

@main struct Target {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let screen = NSScreen.main!.visibleFrame
        let window = NSWindow(contentRect: CGRect(x: screen.midX - 240, y: screen.midY - 140, width: 480, height: 280),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "OpenDive pointer test"
        window.contentView = Surface()
        window.acceptsMouseMovedEvents = true
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        print(window.windowNumber)
        fflush(stdout)
        app.run()
    }
}

private final class Surface: NSView {
    private func record(_ name: String, _ event: NSEvent) {
        let p = event.locationInWindow
        print(name, Int(p.x.rounded()), Int(p.y.rounded()))
        fflush(stdout)
    }
    override func mouseDown(with e: NSEvent) { record("down\(e.clickCount)", e) }
    override func mouseUp(with e: NSEvent) { record("up", e) }
    override func mouseDragged(with e: NSEvent) { record("drag", e) }
    override func rightMouseDown(with e: NSEvent) { record("right", e) }
    override func rightMouseUp(with e: NSEvent) { record("rightUp", e) }
    override func otherMouseDown(with e: NSEvent) { record("middle", e) }
    override func otherMouseUp(with e: NSEvent) { record("middleUp", e) }
    override func scrollWheel(with e: NSEvent) { if e.phase == .ended { return }; record(e.scrollingDeltaY < 0 ? "downScroll" : "upScroll", e) }
}
