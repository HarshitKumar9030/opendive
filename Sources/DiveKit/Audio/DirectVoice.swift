import AVFoundation
import Speech

/// Instant direction control: on-device streaming recognition of the microphone, so "left, up,
/// down" press arrow keys ~0.3 s after each word — far faster than waiting for Live's transcript.
/// Only a trailing run of direction words counts; any other word ends the run.
public final class DirectVoice: @unchecked Sendable {
    /// Called on the main queue with each new arrow key.
    public var onKey: ((String) -> Void)?
    /// Diagnostics: partial transcripts, finals and errors.
    public var onDebug: ((String) -> Void)?
    public private(set) var active = false

    private let recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    /// Keys pressed from the current utterance's live guess.
    private var liveCount = 0
    /// The current utterance contained a non-direction word.
    private var spoiled = false
    /// Audio times of aligned words already handled.
    private var alignedSeen: [TimeInterval] = []
    private var started = Date()

    public init(locale: String = UserDefaults.standard.string(forKey: "directLocale") ?? "en-US") {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale))
    }

    public static func requestAccess() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
    }

    public func start() async -> Bool {
        guard let recognizer, recognizer.isAvailable, await Self.requestAccess() else { return false }
        active = true
        begin()
        return true
    }

    public func stop() {
        active = false
        lock.lock(); let t = task, r = request; task = nil; request = nil; lock.unlock()
        r?.endAudio(); t?.cancel()
    }

    /// Feed microphone buffers (any format the recognizer accepts: the input node's native one).
    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let r = request; let old = Date().timeIntervalSince(started) > 50; lock.unlock()
        r?.append(buffer)
        if old { restart() }   // recognition tasks end after ~1 min
    }

    private func begin() {
        guard active, let recognizer else { return }
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { r.requiresOnDeviceRecognition = true }
        r.contextualStrings = ["left", "right", "up", "down"]
        if #available(macOS 13, *) { r.addsPunctuation = false }
        lock.lock(); request = r; liveCount = 0; spoiled = false; alignedSeen = []; started = Date(); lock.unlock()
        let t = recognizer.recognitionTask(with: r) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let segs = result.bestTranscription.segments
                self.onDebug?((result.isFinal ? "final: " : "partial: ") + segs.map { "\($0.substring)@\(String(format: "%.2f", $0.timestamp))" }.joined(separator: " "))
                self.handle(segs.map { ($0.substring, $0.timestamp, $0.duration) })
            }
            if let error { self.onDebug?("error: \(error.localizedDescription)") }
            if error != nil || result?.isFinal == true {
                // Restart off the callback, and only for the task that ended.
                DispatchQueue.global().async { self.restart() }
            }
        }
        lock.lock(); task = t; lock.unlock()
    }

    private func restart() {
        lock.lock(); let t = task, r = request; task = nil; request = nil; lock.unlock()
        r?.endAudio(); t?.cancel()
        if active { begin() }
    }

    private static let keys: [String: String] = ["left": "left", "right": "right", "up": "up", "down": "down"]
    /// Words allowed between directions ("left and up", "go left").
    private static let fillers: Set<String> = ["go", "and", "then", "again", "now", "move"]

    /// The arrow keys in an utterance made only of direction words (empty if only fillers so far),
    /// or nil if it contains any other word ("turn right" never presses keys).
    static func directions(in words: [String]) -> [String]? {
        var out: [String] = []
        for raw in words {
            let w = raw.lowercased().filter(\.isLetter)
            if w.isEmpty || fillers.contains(w) { continue }
            guard let k = keys[w] else { return nil }
            out.append(k)
        }
        return out   // empty while only fillers ("go") have been heard so far
    }

    /// Presses each direction word once, as early as possible. Measured on macOS: each utterance
    /// first arrives as an unaligned guess (timestamps 0) ~0.3–0.6 s after the word, then ~2 s later
    /// again with real timestamps. Press on the guess; the aligned copy only adds words the guess missed.
    private func handle(_ segments: [(String, TimeInterval, TimeInterval)]) {
        // The whole utterance must be direction words; anything else belongs to the model.
        let keys = Self.directions(in: segments.map(\.0))
        let aligned = segments.contains { $0.1 > 0 }
        var fresh: [String] = []
        lock.lock()
        if !aligned {
            if let keys, !spoiled {
                if keys.count > liveCount { fresh = Array(keys[liveCount...]); liveCount = keys.count }
            } else {
                spoiled = true   // other words in this utterance: press nothing more in it
            }
        } else {
            let stamps = segments.map(\.1)
            if !alignedSeen.contains(where: { s in stamps.contains { abs($0 - s) < 0.05 } }) {
                alignedSeen.append(contentsOf: stamps)
                if let keys, !spoiled, keys.count > liveCount { fresh = Array(keys[liveCount...]) }
                // The confirmed copy ends this utterance, whatever it said.
                liveCount = 0; spoiled = false
            }
        }
        lock.unlock()
        guard !fresh.isEmpty else { return }
        DispatchQueue.main.async { fresh.forEach { self.onKey?($0) } }
    }



}
