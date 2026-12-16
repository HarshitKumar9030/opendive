import AppKit
import SwiftUI

/// A non-key companion to System Settings. Never drives the settings UI.
@MainActor final class SettingsGuide {
    var onBack: () -> Void = {}
    private var panel: NSPanel?
    private var current: Access?
    private var anchor: CGRect?
    private var scanning = false
    private var misses = 0
    private let details = GuideDetails()
    private var lastScan = -Double.infinity
    private var revision = 0
    private var switchFrame: CGRect?

    func hide() {
        details.expanded = false
        suspend()
    }

    private func suspend() {
        panel?.orderOut(nil)
        panel = nil
        anchor = nil
        switchFrame = nil
        revision += 1
    }

    func follow(_ access: Access) {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.apple.systempreferences",
              let top = NSScreen.screens.first?.frame.maxY,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { suspend(); return }
        let frames = windows.compactMap { info -> CGRect? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 200, rect.height > 100
            else { return nil }
            return rect
        }
        // Never cover an authentication sheet or guess which of two windows is the target.
        guard frames.count == 1, let bounds = frames.first else { suspend(); return }
        let settings = Self.flip(bounds, top: top)
        guard let area = NSScreen.screens.max(by: {
            $0.frame.intersection(settings).area < $1.frame.intersection(settings).area
        })?.visibleFrame else { suspend(); return }
        if current != access {
            hide()
            current = access
        }
        let moved = anchor != nil && anchor != settings
        if anchor != settings {
            revision += 1
            switchFrame = Self.translated(switchFrame, from: anchor, to: settings)
            anchor = settings
            misses = 0
            lastScan = -Double.infinity
        }
        let now = ProcessInfo.processInfo.systemUptime
        if access == .screen && AXIsProcessTrusted() && misses < 3 && !scanning && !moved && now - lastScan >= 1 {
            lastScan = now
            scanning = true
            let token = revision
            let pid = app.processIdentifier
            Task {
                let match = await Task.detached { Self.findSwitch(pid: pid, bounds: bounds) }.value
                scanning = false
                guard token == revision else { return }
                misses = match == nil ? misses + 1 : 0
                switchFrame = match.map { Self.flip($0, top: top) }
            }
        }
        let size = CGSize(width: 292, height: 196)
        let frame = Self.position(settings: settings, area: area, size: size, target: switchFrame)
        guard let frame else { suspend(); return }
        if panel == nil {
            let p = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .floating
            p.hidesOnDeactivate = false
            p.hasShadow = true
            p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel = p
        }
        guard let panel else { return }
        let pointed = switchFrame.map { abs($0.midY - frame.midY) < 2 && frame.minX > settings.maxX } ?? false
        if !(panel.contentView is NSHostingView<GuideCard>) || pointed != showingArrow {
            showingArrow = pointed
            panel.contentView = NSHostingView(rootView: GuideCard(access: access, arrow: pointed, details: details) { [weak self] in
                self?.onBack()
            })
        }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
    private var showingArrow = false

    static func translated(_ target: CGRect?, from old: CGRect?, to new: CGRect) -> CGRect? {
        guard let old, old.size == new.size, let target, old.contains(target) else { return nil }
        return target.offsetBy(dx: new.minX - old.minX, dy: new.minY - old.minY)
    }

    static func flip(_ rect: CGRect, top: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    static func position(settings: CGRect, area: CGRect, size: CGSize, target: CGRect?) -> CGRect? {
        let y = (target?.midY ?? settings.midY) - size.height / 2
        let x = settings.midX - size.width / 2
        for origin in [CGPoint(x: settings.maxX + 8, y: y), CGPoint(x: settings.minX - size.width - 8, y: y),
                       CGPoint(x: x, y: settings.minY - size.height - 8), CGPoint(x: x, y: settings.maxY + 8)] {
            let rect = CGRect(x: min(max(origin.x, area.minX), area.maxX - size.width),
                              y: min(max(origin.y, area.minY), area.maxY - size.height), width: size.width, height: size.height)
            if area.contains(rect) && !settings.intersects(rect) { return rect }
        }
        return nil
    }

    // Read only the visible Settings hierarchy, after Accessibility has been granted.
    nonisolated private static func findSwitch(pid: pid_t, bounds: CGRect) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.35
        func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            AXUIElementSetMessagingTimeout(element, 0.08)
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
            return result
        }
        func frame(_ element: AXUIElement) -> CGRect? {
            guard let p = read(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
                  let s = read(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
            var point = CGPoint.zero, size = CGSize.zero
            guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size)
            else { return nil }
            return CGRect(origin: point, size: size)
        }
        guard let w = read(app, kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() else { return nil }
        let window = w as! AXUIElement
        guard frame(window) == bounds, (read(window, "AXSheets") as? [AXUIElement] ?? []).isEmpty else { return nil }
        var queue = [window], matches: [CGRect] = []
        var recording = false
        while let item = queue.popLast() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            let label = (read(item, kAXTitleAttribute) as? String) ?? ""
            if label.contains("Screen & System Audio Recording") || label.contains("屏幕与系统录音") || label == "Screen Recording" {
                recording = true
            }
            if (label == "OpenDive" || read(item, kAXDescriptionAttribute) as? String == "OpenDive"),
               read(item, kAXRoleAttribute) as? String == kAXCheckBoxRole,
               let rect = frame(item), bounds.contains(rect), rect.width < 90 { matches.append(rect) }
            if let children = read(item, kAXChildrenAttribute) as? [AXUIElement] { queue += children }
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        return uniqueSwitch(recording: recording, matches: matches)
    }

    nonisolated static func uniqueSwitch(recording: Bool, matches: [CGRect]) -> CGRect? {
        recording && matches.count == 1 ? matches.first : nil
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

private final class GuideDetails: ObservableObject {
    @Published var expanded = false
}

private struct GuideCard: View {
    let access: Access
    let arrow: Bool
    @ObservedObject var details: GuideDetails
    let back: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            if arrow { Image(systemName: "arrow.left").foregroundStyle(.blue) }
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    let icon = Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
                    if access != .mic && ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 {
                        icon.onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                            .help("Drag OpenDive into the list if supported.")
                    } else { icon }
                    Text(access.title).font(.headline)
                }
                Text(details.expanded ? "Already on? Toggle it off and on. If needed, remove the old entry and use + to add this copy." :
                        "Find OpenDive in the list and turn on the switch next to it.")
                    .fixedSize(horizontal: false, vertical: true)
                if details.expanded {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                } else if access != .mic {
                    Button("Missing or already on?") { details.expanded = true }.buttonStyle(.link)
                }
                Button("Back to Setup", action: back).buttonStyle(.link)
            }
        }
        .padding(14).frame(width: 292, height: 196, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }
}
