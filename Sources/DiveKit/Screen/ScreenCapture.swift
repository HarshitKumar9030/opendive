import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// One screenshot plus the mapping from the model's 0–1000 grid to Quartz points.
public struct Frame: Sendable {
    public let observationID = String(UUID().uuidString.prefix(8))
    public let jpeg: Data
    public let pixelSize: CGSize
    /// The captured display in Quartz global points (top-left origin).
    public let bounds: CGRect
    public let displayID: CGDirectDisplayID
    public let capturedAt: TimeInterval
    let frontPID: pid_t?

    public init(jpeg: Data, pixelSize: CGSize, bounds: CGRect, displayID: CGDirectDisplayID,
                capturedAt: TimeInterval = ProcessInfo.processInfo.systemUptime, frontPID: pid_t? = nil) {
        self.capturedAt = capturedAt
        self.frontPID = frontPID
        self.jpeg = jpeg; self.pixelSize = pixelSize; self.bounds = bounds; self.displayID = displayID
    }

    public func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: bounds.minX + min(bounds.width - 1, bounds.width * x / 1000),
                y: bounds.minY + min(bounds.height - 1, bounds.height * y / 1000))
    }

    public func grid(_ p: CGPoint) -> (x: Int, y: Int)? {
        guard bounds.contains(p) else { return nil }
        return (Int(((p.x - bounds.minX) / bounds.width * 1000).rounded()),
                Int(((p.y - bounds.minY) / bounds.height * 1000).rounded()))
    }
}

public enum ScreenError: Error, LocalizedError {
    case permission, noDisplay, capture(String)
    public var errorDescription: String? {
        switch self {
        case .permission: return "Screen Recording is off for OpenDive. Turn it on in System Settings › Privacy & Security › Screen & System Audio Recording, then reopen OpenDive."
        case .noDisplay: return "The display is no longer available."
        case .capture(let m): return "Screen capture failed: \(m)"
        }
    }
}

public enum ScreenCapture {
    /// Active displays in Quartz global points, main display first.
    public static func displays() -> [(id: CGDirectDisplayID, frame: CGRect)] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).map { ($0, CGDisplayBounds($0)) }
            .sorted { ($0.id == CGMainDisplayID() ? 0 : 1, $0.frame.minX) < ($1.id == CGMainDisplayID() ? 0 : 1, $1.frame.minX) }
    }

    static func visibleDisplay(for pid: pid_t, preferred: CGDirectDisplayID) -> CGDirectDisplayID {
        let screens = displays()
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var fallback: CGDirectDisplayID?
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid {
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw) else { continue }
            for screen in screens where screen.frame.intersects(bounds) {
                if screen.id == preferred { return preferred }
                fallback = fallback ?? screen.id
            }
        }
        return fallback ?? preferred
    }

    public static func displayUnderPointer() -> CGDirectDisplayID {
        let p = CGEvent(source: nil)?.location ?? .zero
        var id = CGMainDisplayID(), count: UInt32 = 0
        CGGetDisplaysWithPoint(p, 1, &id, &count)
        return count > 0 ? id : CGMainDisplayID()
    }

    /// Captures the display without OpenDive's own windows (HUD, cursor, panel).
    public static func capture(display id: CGDirectDisplayID, maxWidth: Int = 1440, includeOwnWindows: Bool = false, application: pid_t? = nil) async throws -> Frame {
        guard CGPreflightScreenCaptureAccess() else { throw ScreenError.permission }
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        catch { throw ScreenError.capture(error.localizedDescription) }
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw ScreenError.noDisplay }
        let own = includeOwnWindows ? [] : content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter: SCContentFilter
        if let application {
            guard let app = content.applications.first(where: { $0.processID == application }),
                  content.windows.contains(where: { $0.owningApplication?.processID == application && $0.isOnScreen && $0.windowLayer == 0 && $0.frame.intersects(CGDisplayBounds(id)) }) else {
                throw ScreenError.capture("Shared app is unavailable. Sharing stopped.")
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        }
        let config = SCStreamConfiguration()
        let scale = min(1, Double(maxWidth) / Double(display.width))
        config.width = Int(Double(display.width) * scale)
        config.height = Int(Double(display.height) * scale)
        config.showsCursor = false // Cursor position travels separately in the frame description.
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let bounds = CGDisplayBounds(id)
        let started = ProcessInfo.processInfo.systemUptime
        let front = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        let image: CGImage
        if let application, front != application { throw ScreenError.capture("Shared app lost focus.") }
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
        catch { throw ScreenError.capture(error.localizedDescription) }
        guard bounds == CGDisplayBounds(id), !bounds.isEmpty else { throw ScreenError.noDisplay }
        guard let jpeg = encodeJPEG(image) else { throw ScreenError.capture("JPEG encoding failed") }
        return Frame(jpeg: jpeg, pixelSize: CGSize(width: image.width, height: image.height),
                     bounds: bounds, displayID: id, capturedAt: started, frontPID: front)
    }

    public static func encodeJPEG(_ image: CGImage, quality: Double = 0.72) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
