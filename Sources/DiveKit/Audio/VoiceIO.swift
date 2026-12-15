import AVFoundation

/// Two-way voice for Live sessions: microphone → 16 kHz PCM16 chunks, and the model's
/// 24 kHz PCM16 voice → speakers. Voice processing is on, so the model does not hear itself
/// through the speakers (echo cancellation) and the user can talk over it.
public final class VoiceIO: @unchecked Sendable {
    public enum VoiceError: Error, CustomStringConvertible {
        case microphoneDenied, engine(String)
        public var description: String {
            switch self {
            case .microphoneDenied: return "Microphone access is off"
            case .engine(let m): return "Couldn’t start voice: \(m)"
            }
        }
    }

    /// Called on an audio thread with ~100 ms of 16 kHz mono PCM16.
    public var onMicrophone: ((Data) -> Void)?
    /// Input level 0…1, for the UI.
    public var onLevel: ((Float) -> Void)?
    /// Raw microphone buffers (native format), e.g. for on-device recognition.
    public var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    public private(set) var muted = false

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private let micFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var pending = Data()
    private let lock = NSLock()
    private var scheduled = 0
    private var quietUntil = Date.distantPast
    public private(set) var running = false

    public init() {}

    public static var permission: String {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return "authorized"; case .denied: return "denied"
        case .restricted: return "restricted"; default: return "notDetermined"
        }
    }

    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// Whether the model's voice is still playing.
    public var speaking: Bool { lock.lock(); defer { lock.unlock() }; return scheduled > 0 }

    public func start() async throws {
        guard !running else { return }
        guard await Self.requestAccess() else { throw VoiceError.microphoneDenied }
        let input = engine.inputNode
        if UserDefaults.standard.bool(forKey: "voiceProcessing") {
            do { try input.setVoiceProcessingEnabled(true) } catch { /* not fatal: no echo cancellation */ }
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)

        let hw = input.outputFormat(forBus: 0)
        guard hw.sampleRate > 0, let conv = AVAudioConverter(from: hw, to: micFormat) else {
            throw VoiceError.engine("no microphone input")
        }
        converter = conv
        input.installTap(onBus: 0, bufferSize: 2048, format: hw) { [weak self] buffer, _ in
            self?.capture(buffer)
        }
        do { try engine.start() } catch { throw VoiceError.engine(error.localizedDescription) }
        player.play()
        running = true
    }

    public func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        running = false
        lock.lock(); scheduled = 0; pending.removeAll(); lock.unlock()
    }

    public func setMuted(_ on: Bool) { muted = on }

    private func capture(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        if !muted, !speaking { onBuffer?(buffer) }
        if let ch = buffer.floatChannelData?[0] {
            var peak: Float = 0
            for i in stride(from: 0, to: Int(buffer.frameLength), by: 8) { peak = max(peak, abs(ch[i])) }
            onLevel?(min(1, peak * 2))
        }
        let ratio = micFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true; status.pointee = .haveData; return buffer
        }
        guard error == nil, out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return }
        let chunk = Data(bytes: samples, count: Int(out.frameLength) * 2)
        lock.lock()
        // Echo gate: while the model's voice plays (and briefly after), send silence so the
        // model never hears itself through the speakers.
        let echo = scheduled > 0 || Date() < quietUntil
        pending.append(muted || echo ? Data(count: chunk.count) : chunk)
        let ready = pending.count >= 3200 ? pending : nil   // 100 ms
        if ready != nil { pending.removeAll(keepingCapacity: true) }
        lock.unlock()
        if let ready { onMicrophone?(ready) }
    }

    /// Plays model audio (24 kHz mono PCM16).
    public func play(_ pcm: Data) {
        guard running else { return }
        let frames = pcm.count / 2
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        let dst = buffer.floatChannelData![0]
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<frames { dst[i] = Float(Int16(littleEndian: src[i])) / 32768 }
        }
        lock.lock(); scheduled += 1; lock.unlock()
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.scheduled = max(0, self.scheduled - 1)
            if self.scheduled == 0 { self.quietUntil = Date().addingTimeInterval(0.4) }
            self.lock.unlock()
        }
        if !player.isPlaying { player.play() }
    }

    /// The user talked over the model: drop what is queued.
    public func flush() {
        guard running else { return }
        player.stop()
        lock.lock(); scheduled = 0; quietUntil = Date().addingTimeInterval(0.4); lock.unlock()
        player.play()
    }
}

/// Counts microphone chunks and their peak level (thread-safe).
final class AudioMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks = 0
    private var peak: Int = 0
    func add(_ pcm: Data) {
        var p = 0
        pcm.withUnsafeBytes { raw in
            for v in raw.bindMemory(to: Int16.self) { p = max(p, abs(Int(v))) }
        }
        lock.lock(); chunks += 1; peak = max(peak, p); lock.unlock()
    }
    func take() -> (Int, Int) {
        lock.lock(); defer { chunks = 0; peak = 0; lock.unlock() }
        return (chunks, peak)
    }
}
