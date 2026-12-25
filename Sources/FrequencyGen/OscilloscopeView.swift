import SwiftUI

struct OscilloscopeView: View {
    @ObservedObject var model: GeneratorViewModel

    private static let pointCount = 513

    var body: some View {
        trace
            .accessibilityElement()
            .accessibilityLabel("Oscilloscope")
            .accessibilityValue(model.isPlaying ? "\(model.waveform.title) wave" : "Silent")
    }

    /// Phase-locked preview: always starts at phase 0 and shows 2...8 cycles
    /// (logarithmic in frequency), so it cannot jitter or alias.
    private var points: [Double] {
        guard model.isPlaying else { return [Double](repeating: 0, count: Self.pointCount) }
        let cycles = 2 + 6 * model.sliderPosition
        return (0..<Self.pointCount).map { index in
            let phase = (cycles * Double(index) / Double(Self.pointCount - 1))
                .truncatingRemainder(dividingBy: 1)
            switch model.waveform {
            case .sine: return sin(2 * .pi * phase)
            case .square: return phase < 0.5 ? 1 : -1
            case .triangle: return 1 - 4 * abs((phase + 0.25).truncatingRemainder(dividingBy: 1) - 0.5)
            }
        }
    }

    private var trace: some View {
        let points = self.points

        return Canvas { context, size in
            let midY = size.height / 2

            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: midY))
            axis.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(axis, with: .color(.secondary.opacity(0.3)), lineWidth: 1)

            let stepX = size.width / CGFloat(points.count - 1)
            var line = Path()
            for (index, value) in points.enumerated() {
                let point = CGPoint(x: CGFloat(index) * stepX,
                                    y: midY - CGFloat(value) * midY * 0.75)
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            context.stroke(line, with: .color(.accentColor),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }
}
