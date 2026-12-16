@testable import DiveKit
import AppKit
import XCTest
@testable import OpenDive

final class PinnedPanelTests: XCTestCase {
    @MainActor func testWindowGuardHandlesDeferredWindows() async throws {
        let app = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.identifier = NSUserInterfaceItemIdentifier("OpenDiveFollower")
        window.ignoresMouseEvents = true
        XCTAssertTrue(app.windows.contains { $0 === window })
        XCTAssertNil(CGWindowID(exactly: window.windowNumber))
        let point = CGPoint(x: screen.frame.minX - 10, y: -10)
        let executor = Executor()
        XCTAssertNoThrow(try executor.refuseOwnWindow(at: point))
        XCTAssertNoThrow(try executor.refuseOwnWindow(at: point, excludingFollower: true))
    }

    @MainActor func testPinSeparatesPillFromPointer() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let key = "pinSessionPanel"
        let previous = defaults.object(forKey: key)
        let companion = Companion()
        defer { companion.hide(); defaults.set(previous, forKey: key) }
        defaults.set(true, forKey: key)
        companion.status("Listening", working: true)
        companion.point(at: CGPoint(x: 120, y: 160))
        let pill = try XCTUnwrap(NSApp.windows.first { $0.contentView is PillView && $0.isVisible })
        let pinned = pill.frame
        let top = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let point = CGPoint(x: pinned.midX, y: top - pinned.midY)
        XCTAssertFalse(pill.ignoresMouseEvents)
        XCTAssertThrowsError(try Executor().refuseOwnWindow(at: point))
        companion.meter(0.8)
        companion.point(at: CGPoint(x: 430, y: 360))
        XCTAssertEqual(pill.frame, pinned)
        defaults.set(false, forKey: key)
        companion.point(at: CGPoint(x: 180, y: 310))
        XCTAssertNotEqual(pill.frame, pinned)
    }
}

extension PinnedPanelTests {
    @MainActor func testCompanionNeverCoversItsOwnPointer() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let panel = Companion()
        defer { panel.hide() }
        panel.status("Working", working: true)
        let executor = Executor()
        for x in [10, screen.frame.midX, screen.frame.maxX - 10] {
            for y in [180, screen.frame.midY, screen.frame.height - 16] {
                let p = CGPoint(x: x, y: y)
                panel.point(at: p)
                XCTAssertNoThrow(try executor.refuseOwnWindow(at: p))
            }
        }
    }
}

extension PinnedPanelTests {
    @MainActor func testAdjacentTargetClearsAfterFollowerMoves() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: "pinSessionPanel")
        defaults.set(false, forKey: "pinSessionPanel")
        let panel = Companion()
        defer { panel.hide(); defaults.set(old, forKey: "pinSessionPanel") }
        panel.status("Working", working: true)
        panel.point(at: CGPoint(x: 300, y: 300))
        let pill = try XCTUnwrap(NSApp.windows.first { $0.contentView is PillView && $0.isVisible })
        let top = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let next = CGPoint(x: pill.frame.midX, y: top - pill.frame.midY)
        let executor = Executor()
        XCTAssertThrowsError(try executor.refuseOwnWindow(at: next))
        XCTAssertNoThrow(try executor.refuseOwnWindow(at: next, excludingFollower: true))
        panel.point(at: next)
        XCTAssertNoThrow(try executor.refuseOwnWindow(at: next))
    }
}

extension PinnedPanelTests {
    @MainActor func testSeparateArrowLeavesSessionAndSystemPointerAlone() async throws {
        _ = NSApplication.shared
        let panel = Companion()
        panel.separatePointer = true
        defer { panel.hide() }
        panel.status("Working", working: true)
        let pill = try XCTUnwrap(NSApp.windows.first { $0.contentView is PillView && $0.isVisible })
        let initial = pill.frame
        let top = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let buddy = try XCTUnwrap(NSApp.windows.first { $0.contentView is BuddyView && $0.isVisible })
        XCTAssertFalse(buddy.ignoresMouseEvents)
        XCTAssertNil(pill.identifier)
        let controlsPoint = CGPoint(x: pill.frame.midX, y: top - pill.frame.midY)
        XCTAssertThrowsError(try Executor().refuseOwnWindow(at: controlsPoint, excludingFollower: true))
        panel.point(at: CGPoint(x: 320, y: 270))
        let arrow = try XCTUnwrap(NSApp.windows.first { $0.contentView is ActionPointerView && $0.isVisible })
        XCTAssertTrue(arrow.ignoresMouseEvents)
        XCTAssertFalse(arrow.canBecomeKey)
        XCTAssertFalse(SystemCursor.hidden)
        panel.press(true)
        XCTAssertTrue((arrow.contentView as? ActionPointerView)?.pressed == true)
        panel.press(false)
        panel.point(at: CGPoint(x: 520, y: 370))
        XCTAssertEqual(arrow.frame.minX + 18, 520, accuracy: 1)
        XCTAssertEqual(arrow.frame.maxY - 18, top - 370, accuracy: 1)
        XCTAssertEqual(pill.frame, initial)
        panel.finish("Done", error: false)
        XCTAssertFalse(arrow.isVisible)
    }
}
