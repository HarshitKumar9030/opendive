import AppKit
import SwiftUI
import AVFoundation
import DiveKit

enum Access: String, CaseIterable {
    case control = "Accessibility", screen = "ScreenRecording", mic = "Microphone"
    var pane: String { self == .screen ? "ScreenCapture" : rawValue }
    var title: String { self == .screen ? "Screen Recording" : rawValue }
    var explanation: String {
        switch self {
        case .control: return "Let OpenDive click and type on your Mac when you ask."
        case .screen: return "During tasks, OpenDive sends screenshots to Gemini. Hide anything private before you start."
        case .mic: return "Voice sessions send audio to Gemini until you stop. You can always type instead."
        }
    }
}

struct Grants: Equatable {
    var control: Bool
    var screen: Bool
    var mic: AVAuthorizationStatus
    static func read() -> Self {
        Self(control: AXIsProcessTrusted(), screen: CGPreflightScreenCaptureAccess(),
             mic: AVCaptureDevice.authorizationStatus(for: .audio))
    }
    var missing: Access? { !control ? .control : !screen ? .screen : nil }
    func allows(_ access: Access) -> Bool {
        switch access {
        case .control: return control
        case .screen: return screen
        case .mic: return mic == .authorized
        }
    }
}

@MainActor final class Setup: NSObject, ObservableObject, NSWindowDelegate {
    enum Page {
        case welcome, demo, desktop, voice, ready, practice

        static func entry(_ grants: Grants, started: Bool, voice: Bool) -> Self {
            if grants.missing == nil { return voice ? .voice : .ready }
            return started || grants.control || grants.screen ? .desktop : .welcome
        }
    }
    @Published var page: Page = .welcome
    @Published var grants: Grants
    private let read: () -> Grants
    private let defaults: UserDefaults
    private var requested = Set<Access>()
    private var wantsVoice = false
    @Published var reviewing = false
    var onVoice: () -> Void = {}
    var openSettings: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var requestMic: () async -> Void = { _ = await VoiceIO.requestAccess() }
    var prompt: (Access) -> Void = { access in
        if access == .control {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        } else {
            _ = CGRequestScreenCaptureAccess()
        }
    }

    init(read: @escaping () -> Grants = Grants.read, defaults: UserDefaults = .standard) {
        self.read = read
        self.defaults = defaults
        grants = read()
        super.init()
    }

    private var draft: String?
    func prefill(_ text: String) { draft = String(text.prefix(500)) }
    func takeDraft() -> String? {
        guard canProceed(voice: false) else { return nil }
        defer { draft = nil }
        return draft
    }

    func canProceed(voice: Bool) -> Bool {
        let current = read()
        return !visible && !resuming && current.missing == nil && (!voice || current.allows(.mic))
    }
    @Published var waiting: Access?
    @Published var note = ""
    @Published var asking = false
    var shortcutAvailable = false
    var onFinish: () -> Void = {}
    private var window: NSWindow?
    private var timer: Timer?
    private let guide = SettingsGuide()
    private let startedKey = "setup.started"
    private let voiceKey = "setup.pendingVoice"
    private func clearPending() {
        defaults.removeObject(forKey: pendingKey)
        defaults.removeObject(forKey: voiceKey)
    }
    private let pendingKey = "setup.pendingDesktop"
    func needsPrompt(_ access: Access) -> Bool {
        if access == .mic { return grants.mic == .notDetermined }
        return !requested.contains(access)
    }
    var visible: Bool { window?.isVisible == true }
    var resuming: Bool { defaults.bool(forKey: pendingKey) }
    var needed: Access? { page == .voice ? .mic : grants.missing }

    func prepare(voice: Bool, review: Bool, reopening: Bool) {
        grants = read()
        if !reopening || review || voice {
            stopWaiting()
            wantsVoice = voice || (!review && resuming && defaults.bool(forKey: voiceKey))
            if resuming { defaults.set(wantsVoice, forKey: voiceKey) }
            reviewing = review
            page = .entry(grants, started: review || resuming || defaults.bool(forKey: startedKey), voice: wantsVoice)
        }
    }

    func show(voice: Bool = false, review: Bool = false) {
        prepare(voice: voice, review: review, reopening: visible)
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 508),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "OpenDive Setup"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = NSHostingView(rootView: SetupView(setup: self))
            w.center()
            window = w
            guide.onBack = { [weak self] in self?.back() }
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func preview() {
        guard page == .welcome || page == .desktop || page == .ready else { return }
        stopWaiting()
        page = .demo
    }

    func leavePreview() {
        grants = read()
        page = .entry(grants, started: reviewing || resuming || defaults.bool(forKey: startedKey), voice: wantsVoice)
    }

    func begin() {
        grants = read()
        defaults.set(true, forKey: startedKey)
        page = .entry(grants, started: true, voice: wantsVoice)
    }

    func refresh() {
        guard visible else { return }
        let approved = waiting.map { grants.allows($0) == false } ?? false
        let previous = waiting
        update()
        if approved, let previous, grants.allows(previous),
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" {
            NSApp.activate()
            window?.makeKeyAndOrderFront(nil)
        }
        if let waiting { guide.follow(waiting) }
    }

    func update() {
        let current = read()
        if grants != current { grants = current }
        if let waiting, waiting != needed || current.allows(waiting) { stopWaiting() }
        if current.missing == nil && (page == .desktop || page == .welcome) {
            page = wantsVoice ? .voice : .ready
        }
        if current.missing != nil && (page == .ready || page == .voice || page == .practice) {
            stopWaiting()
            page = .desktop
        }
    }

    func request() {
        guard page != .demo else { return }
        let target = needed
        update()
        guard let target, needed == target, !grants.allows(target), !asking else { return }
        note = ""
        if target != .mic {
            defaults.set(wantsVoice, forKey: voiceKey)
            defaults.set(true, forKey: pendingKey)
            defaults.set(true, forKey: startedKey)
        }
        if target == .mic && grants.mic == .restricted { return }
        if target == .mic && grants.mic == .notDetermined {
            asking = true
            Task {
                await requestMic()
                asking = false
                refresh()
            }
            return
        }
        // Ask once to register this copy of the app. Do not open Settings over the OS prompt.
        if target != .mic && needsPrompt(target) {
            requested.insert(target) // Only for this launch. A rebuilt app can register again.
            waiting = target
            prompt(target)
            update()
            return
        }
        let link = "x-apple.systempreferences:com.apple.preference.security?Privacy_" + target.pane
        guard let url = URL(string: link), openSettings(url) else {
            note = "Open System Settings → Privacy & Security → " + target.title
            return
        }
        waiting = target
    }

    private func stopWaiting() {
        waiting = nil
        note = ""
        guide.hide()
    }

    func back() {
        stopWaiting()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        refresh()
    }

    var canManageMic: Bool {
        grants.mic != .restricted && (grants.missing == nil || grants.mic != .notDetermined)
    }

    func manageMic() {
        update()
        guard canManageMic else { return }
        if grants.mic == .authorized || grants.missing != nil {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                _ = openSettings(url)
            }
        } else {
            prepare(voice: true, review: true, reopening: true)
        }
    }

    func startTalking() {
        update()
        guard page == .voice, grants.allows(.mic), grants.missing == nil else { return }
        later()
        onVoice()
    }

    func finish() {
        update()
        guard grants.missing == nil else { return }
        clearPending()
        window?.close()
        onFinish()
    }

    func later() {
        draft = nil
        clearPending()
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if read().missing == nil { clearPending() }
        wantsVoice = false
        reviewing = false
        timer?.invalidate()
        timer = nil
        stopWaiting()
    }
}

struct SetupView: View {
    @ObservedObject var setup: Setup
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ScrollView {
            content.frame(maxWidth: .infinity, minHeight: 508)
        }
        .scrollBounceBehavior(.basedOnSize)
        .id(setup.page)
        .frame(width: 500, height: 508)
        .background(LinearGradient(colors: [.cyan.opacity(0.08), .clear], startPoint: .top, endPoint: .center))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: setup.page)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: setup.grants.missing)
    }

    private var content: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 16)
            switch setup.page {
            case .welcome:
                art(nil, size: 132)
                heading("Welcome to OpenDive", "Tell OpenDive what you’d like to do on your Mac. Type a request or use your voice.")
                primary("Get Started", setup.begin)
                HStack(spacing: 18) {
                    secondary("Try Offline Demo", setup.preview)
                    secondary("Set Up Later", setup.later)
                }
            case .demo:
                OfflineDemo()
                if !setup.reviewing && setup.grants.missing != nil {
                    primary("Set Up OpenDive", setup.begin)
                }
                secondary(setup.reviewing ? "Back to Permissions" : "Back", setup.leavePreview)
            case .desktop:
                Text("Set up your Mac").font(.system(size: 26, weight: .semibold))
                Text("You can turn access off in Privacy & Security at any time.")
                    .foregroundStyle(.secondary)
                ForEach([Access.control, .screen], id: \.self) { permission in
                    HStack(spacing: 12) {
                        Image(systemName: setup.grants.allows(permission) ? "checkmark.circle.fill" :
                                (permission == .control ? "1.circle" : "2.circle"))
                            .foregroundStyle(setup.grants.allows(permission) ? Color.green : .accentColor)
                            .font(.title2)
                        Text(permission.title).font(.headline)
                        Spacer()
                        if setup.grants.allows(permission) { Text("On").foregroundStyle(.secondary) }
                    }
                    if setup.needed == permission {
                        art(permission, size: 94)
                        detail(permission.explanation)
                        requestButton(permission)
                    }
                    if permission == .control { Divider() }
                }
                if setup.reviewing { microphoneStatus }
                HStack(spacing: 18) {
                    secondary("Try Offline Demo", setup.preview)
                    secondary("Set Up Later", setup.later)
                }
            case .voice:
                art(.mic, size: 120)
                heading(setup.grants.allows(.mic) ? "Microphone enabled" : "Talk to OpenDive", Access.mic.explanation)
                if setup.grants.allows(.mic) {
                    primary("Start Talking", setup.startTalking)
                    voiceAlternative
                } else {
                    if setup.grants.mic == .restricted { detail("Microphone access is restricted on this Mac.") }
                    else { requestButton(.mic) }
                    voiceAlternative
                }
            case .ready:
                art(nil, size: 108)
                heading("You’re all set", setup.shortcutAvailable ?
                        "Press ⌥⌘Space to open OpenDive. Press Esc twice to stop a task." :
                        "Click OpenDive in the Dock to open it. Press Esc twice to stop a task.")
                Label("Accessibility and Screen Recording are on", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                if setup.reviewing { microphoneStatus }
                HStack(spacing: 12) {
                    primary("Start Typing", setup.finish)
                    if !setup.reviewing && setup.grants.mic != .restricted {
                        Button("Use Voice") { setup.prepare(voice: true, review: false, reopening: true) }
                            .controlSize(.large).buttonBorderShape(.capsule)
                    }
                }
                if setup.reviewing { secondary("Try Offline Demo", setup.preview) }
                secondary("Practice Stopping a Task") { setup.page = .practice }
            case .practice:
                StopPractice(finish: setup.finish)
            }
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 40)
    }

    @ViewBuilder private var voiceAlternative: some View {
        if setup.reviewing {
            secondary("Back to Permissions") { setup.prepare(voice: false, review: true, reopening: true) }
        } else {
            secondary("Continue Typing", setup.finish)
        }
    }

    private var microphoneStatus: some View {
        let status = switch setup.grants.mic {
        case .authorized: "On"
        case .restricted: "Restricted"
        case .denied: "Off"
        default: "Not requested"
        }
        return HStack {
            Label("Microphone · " + status, systemImage: "mic")
            if setup.canManageMic {
                Button("Manage") { setup.manageMic() }
            }
        }
    }

    @ViewBuilder private func art(_ access: Access?, size: CGFloat) -> some View {
        if let url = Bundle.main.url(forResource: access?.rawValue ?? "OpenDiveIcon", withExtension: "png",
                                     subdirectory: access == nil ? nil : "Onboarding"),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
        } else {
            Image(systemName: access == .mic ? "mic" : access == .screen ? "display" : "cursorarrow")
                .font(.system(size: 48)).frame(height: size).foregroundStyle(.blue)
        }
    }

    private func requestButton(_ access: Access) -> some View {
        VStack(spacing: 8) {
            let request = access == .mic ? "Allow Microphone" : "Request " + access.title
            primary(setup.needsPrompt(access) ? request : "Open " + access.title + " Settings",
                    setup.request).disabled(setup.asking)
            if !setup.note.isEmpty { detail(setup.note) }
            else if setup.waiting == access {
                detail(access == .screen ? "No prompt? Open Settings above. If asked, choose Quit & Reopen to continue." :
                        "Turn on OpenDive in the list. We’ll check automatically.")
                if access != .mic {
                    detail("Already on? Turn it off and back on, or remove the old entry and add this copy of OpenDive.")
                }
            }
        }
    }

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(spacing: 10) {
            Text(title).font(.system(size: 28, weight: .semibold))
            detail(text)
        }
    }
    private func detail(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(.secondary)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
    private func primary(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(label, action: action).controlSize(.large).buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
    }
    private func secondary(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(label, action: action).buttonStyle(.link)
    }
}

private struct StopPractice: View {
    let finish: () -> Void
    @State private var first: TimeInterval?
    @State private var stopped = false
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: stopped ? "checkmark.circle.fill" : "escape").font(.system(size: 54)).foregroundStyle(.blue)
            Text(stopped ? "Task stopped" : "Press Esc twice").font(.largeTitle.bold())
            Text(stopped ? "You’re ready to start." : "Try it within one second. This practice stays on your Mac and won’t control anything.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            if !stopped {
                Button("Stop Practice", systemImage: "stop.circle.fill") { stopped = true }
                    .controlSize(.large)
            }
            Button(stopped ? "Start Typing" : "Skip Practice", action: finish).controlSize(.large)
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.escape) {
            let now = ProcessInfo.processInfo.systemUptime
            if let first, now - first < 1 { stopped = true }
            first = now
            return .handled
        }
    }
}
