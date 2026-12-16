import AppKit
import XCTest
import AVFoundation
@testable import OpenDive

final class SetupTests: XCTestCase {
    func testSetupEntryAndRelaunch() {
        var grants = Grants(control: false, screen: false, mic: .denied)
        XCTAssertEqual(Setup.Page.entry(grants, started: false, voice: false), .welcome)
        XCTAssertEqual(Setup.Page.entry(grants, started: true, voice: false), .desktop)
        grants.control = true
        XCTAssertEqual(Setup.Page.entry(grants, started: false, voice: true), .desktop)
        grants.screen = true
        XCTAssertEqual(Setup.Page.entry(grants, started: true, voice: false), .ready)
        XCTAssertEqual(Setup.Page.entry(grants, started: true, voice: true), .voice)
    }

    func testDesktopSequenceIgnoresMicrophone() {
        for mic in [AVAuthorizationStatus.notDetermined, .restricted, .denied, .authorized] {
            var grants = Grants(control: false, screen: false, mic: mic)
            XCTAssertEqual(grants.missing, .control)
            grants.control = true
            XCTAssertEqual(grants.missing, .screen)
            grants.screen = true
            XCTAssertNil(grants.missing)
            XCTAssertEqual(grants.allows(.mic), mic == .authorized)
            grants.control = false
            XCTAssertEqual(grants.missing, .control)
        }
    }

    @MainActor func testGuideStaysVisibleOnSecondaryScreen() async throws {
        let area = CGRect(x: -1440, y: -120, width: 1440, height: 850)
        let size = CGSize(width: 292, height: 196)
        for x in [-1440, -1200, -840] {
            let settings = CGRect(x: x, y: 80, width: 840, height: 600)
            let card = try XCTUnwrap(SettingsGuide.position(settings: settings, area: area, size: size, target: nil))
            XCTAssertFalse(card.intersects(settings))
            XCTAssertTrue(area.contains(card))
        }
        XCTAssertNil(SettingsGuide.position(settings: area, area: area, size: size, target: nil))
        XCTAssertEqual(SettingsGuide.flip(CGRect(x: -900, y: 300, width: 100, height: 50), top: 800).minY, 450)
    }
}

@MainActor private final class Fixture {
    let name = UUID().uuidString
    lazy var store = UserDefaults(suiteName: name)!
    var state = Grants(control: false, screen: false, mic: .notDetermined)
    var events: [String] = []
    func make() -> Setup {
        let setup = Setup(read: { self.state }, defaults: store)
        setup.prompt = { self.events.append($0.rawValue) }
        setup.openSettings = { self.events.append($0.absoluteString); return true }
        setup.requestMic = { self.events.append("mic"); self.state.mic = .authorized }
        setup.onVoice = { self.events.append("voice") }
        setup.onFinish = { self.events.append("typing") }
        return setup
    }
    deinit { UserDefaults.standard.removePersistentDomain(forName: name) }
}

extension SetupTests {
    @MainActor func testCloseAfterGrantDoesNotTrapNextLaunch() async {
        let f = Fixture(), s = f.make()
        s.begin()
        s.request()
        XCTAssertTrue(s.resuming)
        f.state.control = true
        s.update()
        XCTAssertNil(s.waiting)
        XCTAssertEqual(s.needed, .screen)
        s.request()
        f.state.screen = true
        s.update()
        XCTAssertEqual(s.page, .ready)
        XCTAssertFalse(s.canProceed(voice: false))
        s.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertTrue(f.make().canProceed(voice: false))
        XCTAssertFalse(s.canProceed(voice: true))
        XCTAssertEqual(f.events, ["Accessibility", "ScreenRecording"])
    }

    @MainActor func testPromptOncePerProcessAndResume() async {
        let f = Fixture(), s = f.make()
        s.begin()
        s.request()
        s.request()
        XCTAssertEqual(f.events.count, 2)
        XCTAssertTrue(f.events.last!.hasSuffix("Privacy_Accessibility"))
        s.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        let next = f.make()
        XCTAssertTrue(next.resuming)
        next.prepare(voice: false, review: false, reopening: false)
        XCTAssertEqual(next.page, .desktop)
        next.request()
        XCTAssertEqual(f.events.last, "Accessibility")
        next.later()
        XCTAssertFalse(next.resuming)
    }

    @MainActor func testVoiceSurvivesRevocationAndRequiresExplicitStart() async {
        let f = Fixture(), s = f.make()
        f.state.control = true
        f.state.screen = true
        s.prepare(voice: false, review: true, reopening: false)
        XCTAssertTrue(s.reviewing)
        s.prepare(voice: true, review: false, reopening: true)
        XCTAssertEqual(s.page, .voice)
        s.request()
        s.request()
        while s.asking { await Task.yield() }
        s.update()
        XCTAssertEqual(f.events, ["mic"])
        f.state.screen = false
        s.startTalking()
        XCTAssertEqual(s.page, .desktop)
        f.state.screen = true
        s.update()
        XCTAssertEqual(s.page, .voice)
        s.startTalking()
        XCTAssertEqual(f.events, ["mic", "voice"])
    }

    @MainActor func testDeniedMicCanUseSettingsOrType() async {
        let f = Fixture(), s = f.make()
        f.state = Grants(control: true, screen: true, mic: .denied)
        s.prepare(voice: false, review: true, reopening: false)
        s.manageMic()
        XCTAssertEqual(s.page, .voice)
        s.request()
        XCTAssertTrue(f.events.last!.hasSuffix("Privacy_Microphone"))
        s.startTalking()
        XCTAssertEqual(f.events.count, 1)
        s.finish()
        XCTAssertEqual(f.events.last, "typing")
    }

    @MainActor func testArrowMovesWithoutStaleOrAmbiguousTargets() async throws {
        let old = CGRect(x: 100,y: 80,width: 650,height: 680)
        let target = CGRect(x: 610,y: 400,width: 40,height: 22)
        XCTAssertNil(SettingsGuide.uniqueSwitch(recording: false, matches: [target]))
        XCTAssertNil(SettingsGuide.uniqueSwitch(recording: true, matches: [target,target]))
        XCTAssertEqual(SettingsGuide.uniqueSwitch(recording: true, matches: [target]), target)
        let moved = old.offsetBy(dx: 80,dy: -20)
        let translated = try XCTUnwrap(SettingsGuide.translated(target, from: old, to: moved))
        XCTAssertEqual(translated, target.offsetBy(dx: 80, dy: -20))
        XCTAssertNil(SettingsGuide.translated(target, from: old, to: old.insetBy(dx: 1,dy: 0)))
        let card = try XCTUnwrap(SettingsGuide.position(settings: moved,
            area: CGRect(x: 0,y: 0,width: 1440,height: 900), size: CGSize(width: 292,height: 196), target: translated))
        XCTAssertEqual(card.midY, translated.midY)
        XCTAssertGreaterThan(card.minX, moved.maxX)
    }
}

extension SetupTests {
    @MainActor func testPrefillIsNotConsumedOrSubmittedDuringSetup() async {
        let f = Fixture(), s = f.make()
        s.prefill(String(repeating: "a", count: 501))
        XCTAssertNil(s.takeDraft())
        f.state.control = true
        f.state.screen = true
        XCTAssertEqual(s.takeDraft()?.count, 500)
        XCTAssertNil(s.takeDraft())
        XCTAssertTrue(f.events.isEmpty)
    }

    @MainActor func testRestrictedMicAndFailedSettingsLink() async {
        let f = Fixture(), s = f.make()
        f.state = Grants(control: true, screen: true, mic: .restricted)
        s.prepare(voice: true, review: false, reopening: false)
        s.request()
        XCTAssertFalse(s.asking)
        XCTAssertTrue(f.events.isEmpty)
        f.state.mic = .denied
        s.openSettings = { _ in false }
        s.request()
        XCTAssertTrue(s.note.contains("Microphone"))
        XCTAssertNil(s.waiting)
        s.finish()
        XCTAssertEqual(f.events, ["typing"])
    }
}

extension SetupTests {
    @MainActor func testRelaunchRestoresPageWithoutStartingVoice() async {
        for voice in [true, false] {
            let f = Fixture(), s = f.make()
            f.state.control = true
            s.prepare(voice: voice, review: false, reopening: false)
            s.request()
            f.state.screen = true
            let next = f.make()
            next.prepare(voice: false, review: false, reopening: false)
            XCTAssertEqual(next.page, voice ? .voice : .ready)
            XCTAssertEqual(f.events, ["ScreenRecording"])
            next.finish()
            XCTAssertFalse(next.resuming)
            XCTAssertEqual(f.events.last, "typing")
        }
    }

    @MainActor func testReviewDoesNotSendUserToEmptyMicList() async {
        let f = Fixture(), s = f.make()
        s.prepare(voice: false, review: true, reopening: false)
        s.manageMic()
        XCTAssertFalse(s.canManageMic)
        XCTAssertTrue(f.events.isEmpty)
        f.state.control = true
        f.state.screen = true
        s.update()
        s.manageMic()
        XCTAssertEqual(s.page, .voice)
        XCTAssertTrue(s.reviewing)
        s.prepare(voice: false, review: true, reopening: true)
        XCTAssertEqual(s.page, .ready)
    }
}

extension SetupTests {
    func testOfflineDemoStopsAndDoesNotOverrun() {
        var demo = OfflineExample()
        demo.advance()
        demo.stop()
        demo.advance()
        XCTAssertEqual(demo.completed, 1)
        XCTAssertTrue(demo.stopped)
        demo = OfflineExample()
        for _ in 0...OfflineExample.items.count { demo.advance() }
        XCTAssertEqual(demo.completed, OfflineExample.items.count)
        XCTAssertFalse(demo.running)
    }

    @MainActor func testOfflinePreviewNeedsNoPermissionsOrModel() async {
        let f = Fixture(), s = f.make()
        s.preview()
        s.request()
        s.update()
        XCTAssertEqual(s.page, .demo)
        XCTAssertFalse(s.resuming)
        s.leavePreview()
        XCTAssertEqual(s.page, .welcome)
        s.begin()
        s.preview()
        s.leavePreview()
        XCTAssertEqual(s.page, .desktop)
        XCTAssertTrue(f.events.isEmpty)
    }

    @MainActor func testPreviewRechecksGrantsWhenReturningToPermissions() async {
        let f = Fixture(), s = f.make()
        f.state.control = true
        f.state.screen = true
        s.prepare(voice: false, review: true, reopening: false)
        s.preview()
        f.state.screen = false
        s.update()
        XCTAssertEqual(s.page, .demo)
        s.leavePreview()
        XCTAssertEqual(s.page, .desktop)
        XCTAssertTrue(s.reviewing)
        XCTAssertEqual(s.needed, .screen)
        XCTAssertTrue(f.events.isEmpty)
    }
}

extension SetupTests {
    func testInterruptedTaskResolvesOnlyTheMarkedHistoryEntry() {
        let name = UUID().uuidString
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        let task = InterruptedTask(store: store)
        task.mark("Original")
        XCTAssertNil(task.request)
        store.set(["Original", "Correction"], forKey: "launcherHistory")
        XCTAssertEqual(InterruptedTask(store: store).request, "Original")
        store.removeObject(forKey: "launcherHistory")
        XCTAssertNil(task.request)
        task.clear()
        store.set(["Original"], forKey: "launcherHistory")
        XCTAssertNil(task.request)
    }
}
