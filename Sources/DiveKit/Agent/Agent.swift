import AppKit

/// The agent loop on Gemini Live:
/// screenshot → model calls computer(commands) → lines run in order → new screenshot
/// and per-line results go back as the tool response → … → `done`.
@MainActor public final class Agent {
    public enum Phase: Equatable { case idle, connecting, listening, thinking, acting(String), said(String), finished(String), failed(String) }

    public struct Settings {
        public var model = "gemini-4-live"
        public var maxSteps = 60
        /// Pause after desktop actions before the next screenshot (menus, page loads, animations).
        public var settle: Double = UserDefaults.standard.object(forKey: "settle") as? Double ?? 1.0
        public init() {}
    }

    public var settings = Settings()
    public var onPhase: ((Phase) -> Void)?
    public private(set) var running = false
    public let executor: Executor
    public private(set) var log: TaskLog?

    private var task: Task<Void, Never>?
    /// Bumped by every start/stop. A task only touches shared state (UI phase, live, monitoring,
    /// held input) while it is still the current generation, so a cancelled task finishing late
    /// can never clear or overwrite the task that replaced it.
    private var generation = 0
    private func isCurrent(_ gen: Int) -> Bool { gen == generation }
    private func emit(_ gen: Int, _ phase: Phase) { if isCurrent(gen) { onPhase?(phase) } }
    private var monitor: Any?
    private var lastEsc: TimeInterval = 0
    private var lastEvent = Date()

    public init(executor: Executor? = nil) {
        let executor = executor ?? Executor()
        self.executor = executor
        executor.onStatus = { [weak self] s in self?.onPhase?(.acting(s)) }
        executor.onSay = { [weak self] s in self?.onPhase?(.said(s)) }
        lastOtherApp = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current else { return }
            MainActor.assumeIsolated { self?.lastOtherApp = app }
        }
    }

    private var lastOtherApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?

    /// The command bar, a URL or the menu can bring OpenDive forward. The task is about
    /// the app the user was in, so give it focus back before the first screenshot.
    private func returnFocus() async {
        guard NSRunningApplication.current.isActive || NSWorkspace.shared.frontmostApplication == .current,
              let app = lastOtherApp, !app.isTerminated else { return }
        app.activate()
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication != app {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// `confirm` reviews: show TEXT at a point for MS; return false if the user cancelled.
    public var onConfirm: ((String, CGPoint, Int) async -> Bool)? {
        get { executor.onConfirm } set { executor.onConfirm = newValue }
    }
    /// Drawings shown to the user only.
    public var onInk: ((InkEvent) -> Void)? {
        get { executor.onInk } set { executor.onInk = newValue }
    }

    private var live: GeminiLive?
    private var steering: [String] = []
    private var waitingForModel = false
    private let startedAt = ProcessInfo.processInfo.systemUptime

    /// Sends the user's follow-up into the running task ("steering").
    /// Interrupts the current batch; the message rides with the next screenshot.
    public func steer(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard running, let live else { return start(text) }
        log?.event("steer", ["text": text])
        if waitingForModel {
            Task { [weak self] in
                guard let self, let f = try? await ScreenCapture.capture(display: ScreenCapture.displayUnderPointer()) else {
                    live.sendText("The user says: \(text)"); return
                }
                live.sendFrame(f.jpeg, text: "The user says: \(text)\n" + self.describe(f), turnComplete: true)
            }
        } else {
            steering.append(text)
            executor.userInterrupted = true
        }
        onPhase?(.thinking)
    }

    public static func systemPrompt() -> String {
        """
        You are OpenDive. You operate the user's Mac by looking at screenshots and calling the computer tool.
        Each screenshot shows one display. Coordinates are X,Y on a 0-1000 grid over the screenshot:
        0,0 is the top-left corner and 1000,1000 the bottom-right. Aim at the center of the target.

        Act only by calling computer. Its commands argument holds command lines, one per line:
        \(CommandParser.reference)

        Rules:
        - To open an app use open (never hunt for Dock icons). To visit a site or search the web use url,
          e.g. url play2048.co or url 2048 game.
        - Send a short batch of 1-8 commands you are confident about. The tool result lists every line
          (✓ ran, ✗ failed or skipped) and a new screenshot arrives with it. Check that screenshot before continuing.
        - After a failure the rest of the batch is skipped. Try a different approach; never repeat the same
          failing action more than twice.
        - Keyboard games need focus: click once on an empty part of the page (not on a button), then press keys.
        - 2048: keep the largest tile in one bottom corner. Prefer down and left; use right when neither
          moves anything; use up only when nothing else moves. Send up to 4 moves per batch, read the board
          in the new screenshot, and choose the next moves from what you see — never cycle a fixed pattern.
        - Close cookie or consent banners by choosing the most privacy-preserving option.
        - Never type passwords, buy things, or send messages unless the user explicitly asked.
        - Speed matters most. Between steps do NOT speak at all: call computer immediately. Speech before a
          tool call delays the action by seconds. Speak only once at the start (a few words) and at the end.
        - When the task is complete call computer with done TEXT,
          where TEXT is the result in the user's language.
        - If a result says the screen did not change, those commands did nothing. Change your approach.
        - Report only what the latest screenshot shows. Read numbers carefully from it; never guess or round up.
        - Before an irreversible step the user asked for (send, delete, buy, submit), add confirm 3000 X,Y TEXT
          just before it, with X,Y on the control. If the user cancels, the rest of the batch is skipped.
        - Drawings (rect, circle, arrow, line, label) appear only to the user, never in your screenshots.
          Use them to point things out when the user asks where something is or to explain; clear them when done.
        - Held keys or buttons stay held across batches until release. Always release after hold.
        - If the user says something while you work, it arrives as "The user says: …". Follow it.
        - Voice sessions: the user talks to you. Answer in one or two short spoken sentences in their language.
          When they ask you to do something on the Mac, call computer right away (you may say a few words first).
          After done, the session stays open: wait for the next request.
        - Direct voice control: when the user only says direction words (left, right, up, down, 左右上下),
          OpenDive presses those arrow keys itself the instant it hears them. Do not press them again, do not
          call computer and do not speak for those; stay silent and wait.
        - Each turn begins with a context header: time, held input, the commands that already ran, and displays.
        """
    }

    /// Waits for the screen to stop changing (two samples ~90 ms apart look the same near the
    /// last action), at most `settings.settle`. A fixed delay after commands is
    /// simpler, but an adaptive wait is faster for instant UI (2048) and still safe for page loads.
    private func settled(after touched: Bool, around focus: (x: Double, y: Double)?, capture: () async -> Frame?) async -> Frame? {
        try? await Task.sleep(nanoseconds: touched ? 120_000_000 : 40_000_000)
        guard touched else { return await capture() }
        guard var last = await capture() else { return nil }
        let deadline = Date().addingTimeInterval(max(0, settings.settle - 0.12))
        let region = focus.map { FrameDiff.region(around: $0.x, $0.y, radius: 350) } ?? CGRect(x: 0, y: 0, width: 1000, height: 1000)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard let next = await capture() else { return last }
            let change = FrameDiff.change(last, next, region: region) ?? 0
            last = next
            if change < 0.6 { break }
        }
        return last
    }

    /// The arrow keys in an utterance made only of direction words ("left left up", "左 左 上",
    /// "go left"), or nil if it says anything else (then the model handles it).
    public nonisolated static func directionKeys(_ text: String) -> [String]? {
        let lower = text.lowercased()
        let map: [(String, String)] = [("left", "left"), ("right", "right"), ("up", "up"), ("down", "down"),
                                       ("向左", "left"), ("向右", "right"), ("向上", "up"), ("向下", "down"),
                                       ("往左", "left"), ("往右", "right"), ("往上", "up"), ("往下", "down"),
                                       ("左", "left"), ("右", "right"), ("上", "up"), ("下", "down")]
        let fillers: Set<String> = ["go", "move", "again", "and", "then", "now", "ok", "okay", "please", "one", "more", "再", "然后", "好", "一下", "移", "走", "滑"]
        var keys: [String] = []
        var rest = Substring(lower)
        while !rest.isEmpty {
            if let c = rest.first, c.isWhitespace || c.isPunctuation { rest = rest.dropFirst(); continue }
            if let (word, key) = map.first(where: { rest.hasPrefix($0.0) }) {
                // English words must end at a boundary ("upper" is not "up").
                let after = rest.dropFirst(word.count)
                if word.first!.isASCII, let n = after.first, n.isLetter { return nil }
                keys.append(key); rest = after; continue
            }
            if let f = fillers.first(where: { rest.hasPrefix($0) }) {
                let after = rest.dropFirst(f.count)
                if f.first!.isASCII, let n = after.first, n.isLetter { return nil }
                rest = after; continue
            }
            return nil
        }
        return keys.isEmpty ? nil : keys
    }

    // MARK: control

    public func start(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        stop(nil)
        executor.reset()
        let gen = generation
        task = Task { [weak self] in await self?.run(text, gen: gen) }
    }

    /// Voice mode: an open conversation. The user talks, the model answers by
    /// voice and acts with the computer tool; after a task it keeps listening until stopped.
    public func startVoice() {
        stop(nil)
        executor.reset()
        let gen = generation
        task = Task { [weak self] in await self?.run(nil, gen: gen) }
    }
    public private(set) var voiceActive = false
    private var lastDirectKey = Date.distantPast
    /// Microphone level 0…1 while a voice session runs.
    public var onLevel: ((Float) -> Void)?
    /// The user's words as Live heard them.
    public var onHeard: ((String) -> Void)?

    /// Runs command lines directly, without a model (testing and scripting).
    public func exec(_ lines: String) {
        stop(nil)
        generation += 1
        let gen = generation
        task = Task { [weak self] in
            guard let self else { return }
            running = true
            defer { if isCurrent(gen) { running = false } }
            let log = TaskLog(task: "exec: " + lines); self.log = log; executor.log = log
            await returnFocus()
            do {
                let frame = try await ScreenCapture.capture(display: ScreenCapture.displayUnderPointer())
                log.frame(0, frame.jpeg)
                let batch = await executor.run(lines.components(separatedBy: .newlines), on: frame, step: 1)
                log.event("result", ["output": batch.report])
                try? await Task.sleep(nanoseconds: 600_000_000)
                if let after = try? await ScreenCapture.capture(display: frame.displayID) { log.frame(1, after.jpeg) }
                emit(gen, batch.failed ? .failed(batch.report) : .finished(batch.report))
            } catch { log.event("fail", ["message": error.localizedDescription]); emit(gen, .failed(error.localizedDescription)) }
        }
    }

    public func stop(_ reason: String?) {
        generation += 1
        guard task != nil else { return }
        log?.event("stop", ["reason": reason ?? "restart"])
        task?.cancel(); task = nil
        endMonitoring()
        executor.input.releaseAll()
        running = false; live = nil; steering.removeAll(); waitingForModel = false
        if let reason { onPhase?(.failed(reason)) }   // shown to the user verbatim
    }

    // MARK: loop

    private func run(_ text: String?, gen: Int) async {
        running = true
        let voiceMode = text == nil
        let log = TaskLog(task: text ?? "(voice)"); self.log = log; executor.log = log
        defer {
            log.event("exit", ["cancelled": Task.isCancelled])
            if isCurrent(gen) { running = false; endMonitoring() }
        }

        guard AXIsProcessTrusted() else {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return fail(gen, "Accessibility is off for OpenDive. Turn it on in System Settings › Privacy & Security › Accessibility.")
        }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            return fail(gen, ScreenError.permission.localizedDescription)
        }
        guard let key = Credentials.geminiKey() else {
            return fail(gen, "No Gemini API key. Set GEMINI_API_KEY, or put it in a .env next to OpenDive.app.")
        }
        await returnFocus()
        beginMonitoring()
        var display = ScreenCapture.displayUnderPointer()
        let live = GeminiLive(apiKey: key, model: settings.model, system: Self.systemPrompt())
        self.live = live
        let voice = VoiceIO()
        let direct = DirectVoice()
        defer {
            // Our own connection and audio always go; shared state only if nothing replaced us.
            live.close(); voice.stop(); direct.stop()
            if isCurrent(gen) { voiceActive = false; self.live = nil; waitingForModel = false; executor.input.releaseAll() }
        }
        emit(gen, .connecting)
        log.event("live", ["model": settings.model])
        live.connect()
        lastEvent = Date()
        let watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self else { return }
                // A voice session is quiet while it listens; only a pending model reply can time out.
                let waiting = await self.waitingForModel
                if waiting, await self.lastEvent.timeIntervalSinceNow < -60 { live.close("Connection lost"); return }
            }
        }
        defer { watchdog.cancel() }

        var frame: Frame?
        var step = 0, nudges = 0, confirming = false, connected = false
        var speech = ""
        var calledThisTurn = false
        var lastFrameSent = Date.distantPast
        var heardThisTurn = false
        var heardBuffer = "", directDone = 0, directOnly = false

        // The screenshot follows the display under the pointer.
        var displayNote = ""
        func capture() async -> Frame? {
            let under = ScreenCapture.displayUnderPointer()
            if under != display {
                displayNote = " The pointer changed displays; this screenshot shows the new display. Coordinates refer to it."
                display = under
            }
            do { let f = try await ScreenCapture.capture(display: display); log.frame(step, f.jpeg); return f }
            catch { fail(gen, error.localizedDescription); return nil }
        }

        for await event in live.events {
            if Task.isCancelled { return }
            lastEvent = Date()
            switch event {
            case .ready:
                connected = true
                guard let f = await capture() else { return }
                frame = f
                if let text {
                    let context = "Task: \(text)\n" + describe(f)
                    live.sendFrame(f.jpeg, text: context, turnComplete: true)
                    waitingForModel = true
                    log.event("request", ["context": context])
                    emit(gen, .thinking)
                } else {
                    // Voice: show the screen, then listen. The user's speech completes the turn.
                    let context = "Voice session. The user talks to you through the microphone. This is the current screen.\n" + describe(f)
                    live.sendFrame(f.jpeg, text: context, turnComplete: false)
                    lastFrameSent = Date()
                    log.event("request", ["context": context])
                    do {
                        let meter = AudioMeter()
                        voice.onMicrophone = { [weak live] pcm in live?.sendAudio(pcm); meter.add(pcm) }
                        voice.onLevel = { [weak self] level in DispatchQueue.main.async { self?.onLevel?(level) } }
                        voice.onBuffer = { [weak direct] b in direct?.append(b) }
                        direct.onKey = { [weak self] key in
                            guard let self else { return }
                            Task { @MainActor in
                                self.lastDirectKey = Date()
                                try? await self.executor.input.press([key])
                                self.log?.event("direct", ["key": key, "source": "local", "wall": Date().timeIntervalSince1970])
                                self.emit(gen, .acting("press \(key)"))
                            }
                        }
                        direct.onDebug = { m in log.event("asr", ["text": m, "wall": Date().timeIntervalSince1970]) }
                        try await voice.start()
                        let local = await direct.start()
                        log.event("directVoice", ["onDevice": local])
                        voiceActive = true
                        log.event("voice", ["started": true, "permission": VoiceIO.permission, "voiceProcessing": UserDefaults.standard.bool(forKey: "voiceProcessing")])
                        // Every 5 s: how much audio went up and how loud it was (diagnostics).
                        Task { [weak self] in
                            while !Task.isCancelled, await self?.voiceActive == true {
                                try? await Task.sleep(nanoseconds: 5_000_000_000)
                                let (chunks, peak) = meter.take()
                                log.event("mic", ["chunks": chunks, "peak": peak])
                            }
                        }
                    } catch { return fail(gen, "\(error)") }
                    emit(gen, .listening)
                }

            case .audio(let pcm):
                // Direction-only speech: the keys are already pressed. Drop the model's spoken
                // acknowledgement ("Got it") so the mic stays open for the next word.
                if voiceMode, directOnly || Date().timeIntervalSince(lastDirectKey) < 2.5 { continue }
                voice.play(pcm)

            case .interrupted:
                voice.flush()

            case .heard(let t):
                log.event("heard", ["text": t, "wall": Date().timeIntervalSince1970])
                onHeard?(t)
                // Direct voice control: "left, left, up" presses arrow keys the instant the words are
                // transcribed, without a model round trip (demo-speed steering).
                if voiceMode {
                    heardBuffer += t
                    if let keys = Self.directionKeys(heardBuffer) {
                        directOnly = true
                        // The on-device recognizer already pressed these (much sooner).
                        let fresh = direct.active ? [] : keys.dropFirst(directDone)
                        for key in fresh {
                            try? await executor.input.press([key])
                            log.event("direct", ["key": key, "wall": Date().timeIntervalSince1970])
                            emit(gen, .acting("press \(key)"))
                        }
                        directDone = keys.count
                        heardThisTurn = true
                        continue
                    } else { directOnly = false }
                }
                // The user started a new request: give the model a fresh look at the screen.
                if voiceMode, !heardThisTurn, !waitingForModel, Date().timeIntervalSince(lastFrameSent) > 2,
                   let f = await capture() {
                    heardThisTurn = true
                    frame = f
                    live.sendFrame(f.jpeg, text: "Current screen.\n" + describe(f), turnComplete: false)
                    lastFrameSent = Date()
                }
                heardThisTurn = true

            case .speech(let t):
                if voiceMode, directOnly || Date().timeIntervalSince(lastDirectKey) < 2.5 { continue }
                speech += t
                emit(gen, .said(speech))

            case .toolCall(let id, let commands):
                if voiceMode, directOnly || directDone > 0,
                   commands.split(separator: "\n").allSatisfy({ $0.trimmingCharacters(in: .whitespaces).range(of: #"^(press (left|right|up|down)( \d+)?|wait.*|sleep.*|click.*)$"#, options: .regularExpression) != nil }) {
                    // Already pressed locally the moment the words were heard.
                    live.respond(id: id, output: "Those keys were already pressed by direct voice control. Do nothing; wait for the user.", frame: nil)
                    log.event("directSkip", ["commands": commands])
                    calledThisTurn = true
                    continue
                }
                calledThisTurn = true
                waitingForModel = false
                nudges = 0
                step += 1
                log.event("reply", ["step": step, "commands": commands, "speech": speech])
                speech = ""
                guard step <= settings.maxSteps else { return fail(gen, "Stopped after \(settings.maxSteps) steps.") }
                guard let current = frame else { return }
                executor.userInterrupted = false
                var batch = await executor.run(commands.components(separatedBy: .newlines), on: current, step: step)
                if Task.isCancelled { return }
                if batch.results.isEmpty {
                    batch.results.append(.init(line: "(no commands)", ok: false, note: "commands was empty; put one command per line"))
                }
                if let finished = batch.finished, !confirming, !voiceMode {
                    // Live misreads small text; make it re-read the result from a fresh frame once.
                    confirming = true
                    log.event("confirm", ["claim": finished])
                    emit(gen, .thinking)
                    guard let check = await capture() else { return }
                    frame = check
                    waitingForModel = true
                    live.respond(id: id, output: batch.report + "\nBefore finishing, look carefully at this new screenshot and verify \"\(finished)\" "
                        + "against what is actually visible (read every number again). If the task is not really complete, continue it. "
                        + "Otherwise call computer with done TEXT again, corrected to match the screen exactly.", frame: check.jpeg)
                    continue
                }
                if let finished = batch.finished {
                    log.event("done", ["summary": finished])
                    if voiceMode {
                        // Tell the user by voice, then keep listening (the session stays open).
                        live.respond(id: id, output: "Task finished: \(finished). Tell the user the result in one short sentence, then wait for their next request.", frame: nil)
                        confirming = false; step = 0
                        emit(gen, .said(finished))
                        emit(gen, .listening)
                        continue
                    }
                    live.respond(id: id, output: "Task finished.", frame: nil)
                    emit(gen, .finished(finished))
                    return
                }
                let settleStart = Date()
                guard let next = await settled(after: batch.touchedDesktop, around: executor.focus, capture: capture) else { return }
                log.event("settled", ["step": step, "ms": Int(Date().timeIntervalSince(settleStart) * 1000)])
                frame = next
                var effect = ""
                if batch.touchedDesktop, let f = executor.focus,
                   let change = FrameDiff.change(current, next, region: FrameDiff.region(around: f.x, f.y)) {
                    log.event("change", ["step": step, "value": change])
                    if change < 1.5 {
                        effect = "\nNOTE: the screen around \(Int(f.x)),\(Int(f.y)) did not change after these commands — they had no visible effect. Do not repeat them; try something different (2048: a different direction)."
                    }
                }
                var said = ""
                if !steering.isEmpty {
                    said = "\nThe user says: " + steering.joined(separator: " / ") + " — follow this from now on."
                    steering.removeAll()
                }
                let output = batch.report + effect + said + displayNote + "\nNew " + describe(next)
                    + "\nEarlier commands may already have taken effect. Look at the new screenshot, then call computer with the next commands, or with done TEXT if the task is complete."
                displayNote = ""
                live.respond(id: id, output: output, frame: next.jpeg)
                lastFrameSent = Date()
                waitingForModel = true
                log.event("result", ["step": step, "output": output])
                emit(gen, .thinking)

            case .turnComplete:
                defer {
                    calledThisTurn = false; heardThisTurn = false
                    heardBuffer = ""; directDone = 0; directOnly = false
                }
                if calledThisTurn { continue }
                log.event("spoke", ["text": speech, "step": step])
                if voiceMode {
                    // Conversation: a spoken answer is fine. Only spoken commands need the tool.
                    waitingForModel = false
                    if let cmds = Self.spokenCommands(speech) {
                        waitingForModel = true
                        live.sendText("You spoke commands instead of calling the tool, so nothing happened. Call computer with commands:\n" + cmds.joined(separator: "\n"))
                    } else {
                        emit(gen, .listening)
                    }
                    speech = ""
                    continue
                }
                // Live sometimes speaks its commands ("press down, press left") instead of calling
                // the tool. Never accept that as a final answer; ask for the tool call instead.
                let spokenCommands = Self.spokenCommands(speech)
                if nudges >= 1, spokenCommands == nil, !speech.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    log.event("done", ["summary": speech])
                    emit(gen, .finished(speech))
                    return
                }
                nudges += 1
                guard nudges <= 3 else { return fail(gen, "Gemini Live kept answering without calling the computer tool.") }
                waitingForModel = true
                speech = ""
                if let spokenCommands {
                    live.sendText("You spoke commands instead of calling the tool, so nothing happened. Call computer with commands:\n"
                        + spokenCommands.joined(separator: "\n"))
                } else {
                    live.sendText(step == 0
                        ? "Speaking does not act. Call the computer tool now with the commands for this task."
                        : "If the task is complete, call computer with done TEXT (the full result in the user's language). Otherwise call computer with the next commands.")
                }

            case .closed(let reason):
                log.event("closed", ["reason": reason])
                // Short user-facing wording; the raw reason stays in the log.
                let lower = reason.lowercased()
                if ["429", "503", "overload", "unavailable", "quota", "resource_exhausted"].contains(where: lower.contains) {
                    return fail(gen, "Model is busy")
                }
                return fail(gen, connected ? "Connection lost" : "Couldn’t connect to OpenDive")
            }
        }
    }

    /// Speech like "press down, press left" → its command lines; nil when it is prose.
    nonisolated static func spokenCommands(_ speech: String) -> [String]? {
        let parts = speech.split(whereSeparator: { ",;，；\n。.".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        for part in parts {
            guard case .success(let c)? = CommandParser.parse(part) else { return nil }
            switch c { case .ignored, .say, .done: return nil; default: continue }
        }
        return parts
    }

    /// Context header that accompanies every screenshot.
    func describe(_ f: Frame) -> String {
        let now = Date()
        let date = now.formatted(.dateTime.year().month().day().weekday(.wide))
        let time = now.formatted(.dateTime.hour().minute().second())
        var lines = [
            "Date: \(date)",
            "Time: \(time)",
            String(format: "Monotonic time: %.1f", ProcessInfo.processInfo.systemUptime - startedAt),
            "Held: \(executor.input.heldDescription)",
        ]
        if !executor.confirmed.isEmpty {
            lines.append("Confirmed commands:\n" + executor.confirmed.suffix(8).map { "  " + $0 }.joined(separator: "\n"))
        }
        var shot = "Screenshot \(Int(f.pixelSize.width))x\(Int(f.pixelSize.height)) px of display \(f.displayID)"
        let displays = ScreenCapture.displays()
        if displays.count > 1 {
            shot += " (\(displays.count) displays: " + displays.map { "\($0.id)\($0.id == f.displayID ? " shown" : "") \(Int($0.frame.width))x\(Int($0.frame.height))" }
                .joined(separator: ", ") + "; use display ID to look at another one)"
        }
        lines.append(shot + ".")
        if let g = f.grid(executor.input.pointer) { lines.append("Pointer at \(g.x),\(g.y).") }
        if let front = NSWorkspace.shared.frontmostApplication?.localizedName { lines.append("Frontmost app: \(front).") }
        if executor.userInterrupted { lines.append("The user used the mouse or keyboard; re-check the screen.") }
        return lines.joined(separator: "\n")
    }

    private func fail(_ gen: Int, _ message: String) {
        log?.event("fail", ["message": message])
        emit(gen, .failed(message))
    }

    // MARK: takeover — real clicks/keys interrupt the batch; Esc twice stops the task.

    private func beginMonitoring() {
        let kinds: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                            .scrollWheel, .mouseMoved, .leftMouseDragged]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: kinds) { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != InputDriver.tag else { return }
            let isEsc = event.type == .keyDown && event.keyCode == 53
            let type = event.type
            Task { @MainActor in
                guard let self, self.running else { return }
                switch type {
                case .mouseMoved:
                    // Moving the mouse only delays clicks (quiet period); it does not interrupt.
                    self.executor.noteUser(.pointer); return
                case .keyDown, .flagsChanged: self.executor.noteUser(.key)
                case .leftMouseDragged: self.executor.noteUser(.button); return
                default: self.executor.noteUser(.button)
                }
                if type == .flagsChanged { return }
                self.log?.event("userInput", ["kind": Int(type.rawValue)])
                if isEsc {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - self.lastEsc < 1.0 { self.stop("Escape pressed twice"); return }
                    self.lastEsc = now
                }
                self.executor.userInterrupted = true
            }
        }
    }

    private func endMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
