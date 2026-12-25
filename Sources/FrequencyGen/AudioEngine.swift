import AVFoundation
import ToneDSP

enum Waveform: Int32, CaseIterable, Identifiable {
    case sine, square, triangle

    var id: Int32 { rawValue }

    var title: String {
        switch self {
        case .sine: return "Sine"
        case .square: return "Square"
        case .triangle: return "Triangle"
        }
    }
}

/// Owns the C kernel. Its control functions are lock-free and thread-safe.
private final class Kernel: @unchecked Sendable {
    let pointer: OpaquePointer

    init() {
        guard let pointer = tone_kernel_create() else { fatalError("Out of memory") }
        self.pointer = pointer
    }

    deinit { tone_kernel_destroy(pointer) }
}

/// Built outside any actor so the render block carries no isolation check.
private func makeSourceNode(format: AVAudioFormat, kernel: Kernel) -> AVAudioSourceNode {
    // Capture the raw pointer: no Swift object access on the audio thread.
    // The engine that owns this node never outlives `kernel`.
    let pointer = kernel.pointer
    return AVAudioSourceNode(format: format) { _, _, frameCount, buffers -> OSStatus in
        tone_kernel_render(pointer, buffers, frameCount)
        return noErr
    }
}

@MainActor
final class AudioEngine {
    /// Reports playback changes, including system-initiated ones.
    var onPlayingChange: ((Bool) -> Void)?

    private(set) var isPlaying = false {
        didSet { if isPlaying != oldValue { onPlayingChange?(isPlaying) } }
    }

    private let kernel = Kernel()
    private var engine: AVAudioEngine?
    private var pendingStop: Task<Void, Never>?
    private var resumeAfterInterruption = false

    init() {
        observeSession()
    }

    func setFrequency(_ hertz: Double) {
        tone_kernel_set_frequency(kernel.pointer, hertz)
    }

    func setWaveform(_ waveform: Waveform) {
        tone_kernel_set_waveform(kernel.pointer, waveform.rawValue)
    }

    func snapshot(into points: inout [Float]) {
        let count = Int32(points.count)
        points.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            tone_kernel_snapshot(kernel.pointer, base, count)
        }
    }

    func play() throws {
        resumeAfterInterruption = false
        pendingStop?.cancel()
        pendingStop = nil

        // Still fading out: just reverse the ramp.
        if let engine, engine.isRunning {
            tone_kernel_set_gate(kernel.pointer, 1)
            isPlaying = true
            return
        }

        do {
            try startEngine()
            isPlaying = true
        } catch {
            stopNow()
            throw error
        }
    }

    /// Fades out, then releases the hardware.
    func pause() {
        resumeAfterInterruption = false
        guard isPlaying else { return }
        tone_kernel_set_gate(kernel.pointer, 0)
        isPlaying = false
        pendingStop = Task { [weak self] in
            // Longer than the ramp plus any normal IO buffer.
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            self?.stopNow()
        }
    }

    // MARK: - Engine lifecycle

    private func startEngine() throws {
        teardownEngine()

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)

        let sampleRate = session.sampleRate > 0 ? session.sampleRate : 48_000
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }

        // The engine is stopped here, so resetting is race-free.
        tone_kernel_reset(kernel.pointer, sampleRate)
        tone_kernel_set_gate(kernel.pointer, 1)

        let engine = AVAudioEngine()
        let source = makeSourceNode(format: format, kernel: kernel)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    private func teardownEngine() {
        engine?.stop()
        engine = nil
    }

    private func stopNow() {
        pendingStop?.cancel()
        pendingStop = nil
        tone_kernel_set_gate(kernel.pointer, 0)
        teardownEngine()
        isPlaying = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Session events (observers live as long as the app)

    private func observeSession() {
        let center = NotificationCenter.default

        _ = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated { self?.handleInterruption(type: type, options: options) }
        }

        _ = center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated { self?.handleRouteChange(reason: reason) }
        }

        _ = center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleConfigurationChange() }
        }

        _ = center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopNow() }
        }
    }

    private func handleInterruption(type: UInt?, options: UInt) {
        guard let type, let kind = AVAudioSession.InterruptionType(rawValue: type) else { return }
        switch kind {
        case .began:
            let wasPlaying = isPlaying || resumeAfterInterruption
            stopNow()
            resumeAfterInterruption = wasPlaying
        case .ended:
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            if resumeAfterInterruption && shouldResume { try? play() }
            resumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reason: UInt?) {
        // Headphones unplugged: stop at once rather than blast the speaker.
        if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
            resumeAfterInterruption = false
            stopNow()
        }
    }

    private func handleConfigurationChange() {
        // The engine stops itself when the hardware format changes; rebuild it.
        guard let engine, !engine.isRunning else { return }
        guard isPlaying else { return stopNow() }
        do { try startEngine() } catch { stopNow() }
    }
}
