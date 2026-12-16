import AppKit
import XCTest
@testable import OpenDive

final class CompanionTests: XCTestCase {
    @MainActor func testStopKeepsCloseAndContinueSeparate() async {
        _ = NSApplication.shared
        let panel = Companion()
        defer { panel.hide() }
        var marks: [CompanionMark] = []
        var closed = 0, continued = 0, stopped = 0
        panel.onMark = { marks.append($0) }
        panel.onClose = { closed += 1 }
        panel.onContinue = { continued += 1 }
        panel.onStop = { stopped += 1 }
        panel.status("Listening", working: true)
        XCTAssertEqual(marks.last, .listening)
        XCTAssertTrue(panel.canDismiss)
        panel.canContinue = true
        panel.finish("Stop shortcut pressed", error: true)
        XCTAssertEqual(marks.last, .stopped)
        XCTAssertTrue(panel.canDismiss)
        XCTAssertEqual(panel.closeButton.toolTip, "Close")
        XCTAssertTrue(panel.closeButton.accessibilityPerformPress())
        panel.speak("late reply")
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.canDismiss)
        XCTAssertEqual(marks.last, .pointer)
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(stopped + continued, 0)
    }

    @MainActor func testTerminalMarksAndReopen() async {
        _ = NSApplication.shared
        let panel = Companion()
        defer { panel.hide() }
        var marks: [CompanionMark] = []
        panel.onMark = { marks.append($0) }
        panel.finish("Complete", error: false)
        XCTAssertTrue(panel.canDismiss)
        panel.close()
        panel.finish("Connection lost", error: true)
        XCTAssertTrue(panel.canDismiss)
        panel.status("Working", working: true)
        XCTAssertEqual(panel.closeButton.toolTip, "Stop and hide composer")
        XCTAssertEqual(marks, [.complete, .pointer, .failed, .pointer])
    }
}

extension CompanionTests {
    @MainActor func testNativePillStopResumeStopAndClose() async throws {
        _ = NSApplication.shared
        let companion = Companion()
        defer { companion.hide() }
        var events: [String] = []
        var marks: [CompanionMark] = []
        let base = try XCTUnwrap(NSApp.applicationIconImage)
        let tile = NSApp.dockTile
        defer { tile.contentView = nil; tile.display() }
        companion.onMark = { mark in
            marks.append(mark)
            mark.display(on: tile, base: base)
        }
        companion.onStop = { [weak companion] in
            events.append("stop")
            companion?.canContinue = true
            companion?.finish("Stopped from composer", error: true)
        }
        companion.onContinue = { [weak companion] in
            events.append("resume")
            companion?.status("Listening", working: true)
        }
        companion.onClose = { events.append("close") }
        companion.status("Listening", working: true)
        let pill = try XCTUnwrap(NSApp.windows.compactMap { $0.contentView as? PillView }.first { $0.window?.isVisible == true })
        func click(_ view: NSView, at point: CGPoint) throws {
            let window = try XCTUnwrap(view.window)
            XCTAssertFalse(window.ignoresMouseEvents)
            let location = view.convert(point, to: nil)
            XCTAssertTrue(window.contentView?.hitTest(location) === view)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
        }
        for shouldStop in [true, false, true] {
            XCTAssertEqual(pill.showsStop, shouldStop)
            XCTAssertEqual(pill.showsContinue, !shouldStop)
            try click(pill, at: CGPoint(x: pill.bounds.maxX - Companion.margin - 14, y: pill.bounds.midY))
            XCTAssertTrue(companion.canDismiss)
            let actual = try XCTUnwrap((tile.contentView as? NSImageView)?.image?.tiffRepresentation)
            let expected: CompanionMark = shouldStop ? .stopped : .listening
            XCTAssertEqual(actual, expected.dockImage(base: base).tiffRepresentation)
            XCTAssertNotEqual(actual, base.tiffRepresentation)
        }
        try click(companion.closeButton, at: CGPoint(x: 12, y: 12))
        XCTAssertEqual(events, ["stop", "resume", "stop", "close"])
        XCTAssertEqual(marks, [.listening, .stopped, .listening, .stopped, .pointer])
        XCTAssertFalse(companion.isVisible)
        XCTAssertFalse(companion.canDismiss)
        XCTAssertFalse(pill.window?.isVisible == true)
        XCTAssertNil(tile.contentView)
        XCTAssertEqual(NSApp.applicationIconImage?.tiffRepresentation, base.tiffRepresentation)
        XCTAssertFalse(NSApp.windows.contains { $0 is OverlayPanel && $0.isVisible })
    }
}
