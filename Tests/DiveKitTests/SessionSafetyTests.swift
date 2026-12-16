import AppKit
import XCTest
@testable import DiveKit

final class SessionSafetyTests: XCTestCase {
    func testUnknownStringsDoNotReachMetrics() {
        XCTAssertTrue(TaskLog.redact(["newField": "private", "key": "secret"]).isEmpty)
    }

    func testRiskPunctuation() {
        for label in ["Send…", "Pay ($5)", "Delete…", "Allow:", "授权访问", "共享文件"] {
            XCTAssertTrue(ActionRisk.riskyLabel(label))
        }
        XCTAssertFalse(ActionRisk.riskyLabel("Postcode"))
    }

    func testCancellationStopsToolDispatch() async {
        let live = GeminiLive(apiKey: "offline", model: "test", system: "")
        live.handle(Data(#"{"toolCallCancellation":{"ids":["old"]},"toolCall":{"functionCalls":[{"id":"old","name":"computer","args":{"commands":"press return"}}]}}"#.utf8))
        live.close()
        var count = 0
        for await event in live.events {
            guard case .cancelled(["old"]) = event else { return XCTFail("Expected cancellation") }
            count += 1
        }
        XCTAssertEqual(count, 1)
    }

    func testUnidentifiedCallCannotDispatch() async {
        let live = GeminiLive(apiKey: "offline", model: "test", system: "")
        live.handle(Data(#"{"toolCall":{"functionCalls":[{"name":"computer","args":{"commands":"press return"}}]}}"#.utf8))
        live.close()
        var closed = false
        for await event in live.events {
            if case .closed = event { closed = true } else { XCTFail("Invalid call accepted") }
        }
        XCTAssertTrue(closed)
    }

    @MainActor func testChangedPictureBlocksApprovedAction() async throws {
        let bounds = CGRect(x: -900, y: 0, width: 900, height: 600)
        func picture(_ color: CGFloat) throws -> Frame {
            let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8,
                bytesPerRow: 80, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.setFillColor(gray: color, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
            return Frame(jpeg: try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:])),
                pixelSize: bitmap.size, bounds: bounds, displayID: 9)
        }
        let before = try picture(0), after = try picture(1)
        let executor = Executor()
        executor.displays = { [(UInt32(9), bounds)] }
        executor.reviewTarget = { _ in ReviewTarget(pid: 999999, window: 7, bounds: bounds, focus: AXUIElementCreateSystemWide()) }
        executor.onConfirm = { _, _, _ in true }
        executor.dispatchPress = { _, _, _ in XCTFail("Stale action dispatched") }
        executor.inspectFrame = { _, _ in after }
        let result = await executor.run(["confirm 5000 500,500 Submit?", "press return", "done Sent"], on: before, step: 1)
        XCTAssertTrue(result.report.contains("Target changed"), result.report)
        XCTAssertNil(result.finished)
        var events = [String]()
        executor.dispatchType = { _ in events.append("typed") }
        executor.dispatchPress = { _, _, _ in events.append("pressed") }
        executor.onConfirm = { _, _, _ in events.append("approved"); return true }
        let updated = await executor.run(["type draft", "confirm 5000 500,500 Submit?", "press return"], on: before, step: 2)
        XCTAssertFalse(updated.failed, updated.report)
        XCTAssertEqual(events, ["typed", "approved", "pressed"])
    }
}

extension SessionSafetyTests {
    func testAudioBackpressureEndsSessionWithoutSending() async {
        let live = GeminiLive(apiKey: "offline", model: "test", system: "")
        live.sendAudio(Data(count: 64_001))
        live.close()
        var stalled = false
        for await event in live.events {
            if case .closed(let reason) = event { stalled = reason.contains("stalled") }
        }
        XCTAssertTrue(stalled)
    }

    @MainActor func testPendingOutcomeBlocksResume() {
        let agent = Agent()
        var failure: String?
        agent.onPhase = { if case .failed(let message) = $0 { failure = message } }
        agent.executor.recordOutcome(pending: true)
        agent.resume()
        XCTAssertTrue(failure?.contains("Check the result") == true)
        XCTAssertFalse(agent.running)
    }
}

extension SessionSafetyTests {
    @MainActor func testBrowserAddressRequiresWebScheme() async {
        XCTAssertTrue(Executor.webAddress("https://example.com/path?q=1"))
        for invalid in ["example.com", "file:///tmp/stub", "https://example.com\n", "https://name:pw@example.com"] {
            XCTAssertFalse(Executor.webAddress(invalid))
        }
    }

    func testInterruptionPreservesCorrectionAndDropsAction() async {
        let live = GeminiLive(apiKey: "offline", model: "test", system: "")
        live.handle(Data(#"{"serverContent":{"interrupted":true,"inputTranscription":{"text":"wait"}},"toolCall":{"functionCalls":[{"name":"computer","id":"old","args":{}}]}}"#.utf8))
        live.close()
        var received = [String]()
        for await event in live.events {
            switch event {
            case .interrupted: received.append("stop")
            case .heard(let text): received.append(text)
            default: XCTFail("Unexpected event")
            }
        }
        XCTAssertEqual(received, ["stop", "wait"])
    }
}
