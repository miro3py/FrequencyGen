import SwiftUI

@MainActor
final class GeneratorViewModel: ObservableObject {
    static let range: ClosedRange<Double> = 1...20_000

    @Published private(set) var frequency: Double = 440
    @Published private(set) var isPlaying = false
    @Published private(set) var errorMessage: String?
    @Published var waveform: Waveform = .sine {
        didSet { audio.setWaveform(waveform) }
    }

    private let audio = AudioEngine()

    init() {
        audio.setFrequency(frequency)
        audio.setWaveform(waveform)
        audio.onPlayingChange = { [weak self] in self?.isPlaying = $0 }
    }

    /// Logarithmic position in 0...1 for the slider.
    var sliderPosition: Double {
        get { log(frequency) / log(Self.range.upperBound) }
        set {
            let hertz = pow(Self.range.upperBound, newValue)
            let step: Double = hertz < 100 ? 10 : 1
            setFrequency((hertz * step).rounded() / step)
        }
    }

    /// Up to two decimals, without trailing zeros.
    var formattedFrequency: String {
        var text = String(format: "%.2f", frequency)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    func setFrequency(_ hertz: Double) {
        guard hertz.isFinite else { return }
        let clamped = min(max(hertz, Self.range.lowerBound), Self.range.upperBound)
        frequency = (clamped * 100).rounded() / 100
        audio.setFrequency(frequency)
    }

    /// Accepts "." or "," as decimal separator; invalid text is ignored.
    func setFrequency(text: String) {
        let normalized = text.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)
        if let value = Double(normalized) { setFrequency(value) }
    }

    func togglePlayback() {
        if isPlaying {
            audio.pause()
            return
        }
        do {
            try audio.play()
            errorMessage = nil
        } catch {
            errorMessage = "Audio unavailable: \(error.localizedDescription)"
        }
    }

    func pause() {
        audio.pause()
    }

    func snapshot(into points: inout [Float]) {
        audio.snapshot(into: &points)
    }
}
