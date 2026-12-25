import SwiftUI

struct ContentView: View {
    @StateObject private var model = GeneratorViewModel()
    @AppStorage(GlassSurface.preferenceKey) private var glassEnabled = true
    @Environment(\.scenePhase) private var scenePhase

    @State private var draft = ""
    @State private var draftAtFocus = ""
    @FocusState private var isEditing: Bool

    var body: some View {
        // NavigationView is required for the keyboard toolbar on iOS 15.
        NavigationView {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 20) {
                        Spacer(minLength: 0)
                        readout
                        slider
                        HStack(spacing: 20) {
                            RepeatButton(symbol: "minus", label: "Decrease frequency") { step(-1, tick: $0) }
                            RepeatButton(symbol: "plus", label: "Increase frequency") { step(1, tick: $0) }
                        }
                        playButton
                        OscilloscopeView(model: model)
                            .frame(height: 160)
                            .padding(12)
                            .surface()
                        waveformPicker
                        Spacer(minLength: 0)
                        Spacer(minLength: 0)
                        if GlassSurface.isSupported {
                            Toggle("Liquid Glass", isOn: $glassEnabled)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding()
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationBarHidden(true)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { isEditing = false }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { draft = model.formattedFrequency }
        .onChange(of: model.frequency) { _ in
            if !isEditing { draft = model.formattedFrequency }
        }
        .onChange(of: draft) { text in
            let limited = Self.limited(text)
            if limited != text { draft = limited }
        }
        .onChange(of: isEditing) { editing in
            if editing {
                draftAtFocus = draft
            } else {
                // Commit only real edits, so a slider drag is not overwritten.
                if draft != draftAtFocus { model.setFrequency(text: draft) }
                draft = model.formattedFrequency
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background { model.pause() }
        }
    }

    private var readout: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField("Hz", text: $draft)
                    .keyboardType(.decimalPad)
                    .focused($isEditing)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 52, weight: .semibold, design: .rounded).monospacedDigit())
                    .accessibilityLabel("Frequency in hertz")
                Text("Hz")
                    .font(.title2)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .surface()

            if let message = model.errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
        }
    }

    private var slider: some View {
        HStack(spacing: 8) {
            Text("1").font(.caption).foregroundColor(.secondary)
            Slider(value: $model.sliderPosition, in: 0...1) {
                Text("Frequency")
            }
            .accessibilityValue("\(model.formattedFrequency) hertz")
            // Handles both tap-to-seek and drag.
            .overlay(GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        seek(to: value.location.x, width: geometry.size.width)
                    })
            })
            Text("20k").font(.caption).foregroundColor(.secondary)
        }
    }

    /// 1 Hz for the tap and early repeats, then accelerates up to 3% per tick.
    private func step(_ direction: Double, tick: Int) {
        if isEditing {
            draft = draftAtFocus
            isEditing = false
        }
        let rate = min(Double(max(tick - 10, 0)) * 0.0005, 0.03)
        let size = max((model.frequency * rate).rounded(), 1)
        model.setFrequency(model.frequency + direction * size)
    }

    private func seek(to x: CGFloat, width: CGFloat) {
        if isEditing {
            draft = draftAtFocus // The slider wins over uncommitted text.
            isEditing = false
        }
        let thumb: CGFloat = 28
        let position = (x - thumb / 2) / max(width - thumb, 1)
        model.sliderPosition = Double(min(max(position, 0), 1))
    }

    /// At most 5 digits and one decimal separator, never above the upper limit.
    private static func limited(_ text: String) -> String {
        var result = ""
        var digits = 0
        var hasSeparator = false
        for character in text {
            if character.isASCII && character.isNumber && digits < 5 {
                digits += 1
            } else if (character == "." || character == ",") && !hasSeparator {
                hasSeparator = true
            } else {
                continue
            }
            result.append(character)
        }
        let upper = GeneratorViewModel.range.upperBound
        if let value = Double(result.replacingOccurrences(of: ",", with: ".")), value > upper {
            return String(Int(upper))
        }
        return result
    }

    private var playButton: some View {
        Button {
            isEditing = false
            model.togglePlayback()
        } label: {
            Label(model.isPlaying ? "Pause" : "Resume",
                  systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .prominentButton()
    }

    private var waveformPicker: some View {
        Picker("Waveform", selection: $model.waveform) {
            ForEach(Waveform.allCases) { waveform in
                Text(waveform.title).tag(waveform)
            }
        }
        .pickerStyle(.segmented)
    }
}

/// Fires once on press, then repeats while held. `tick` is 0 for the first call.
private struct RepeatButton: View {
    let symbol: String
    let label: String
    let action: (_ tick: Int) -> Void

    @State private var repeater: Task<Void, Never>?

    var body: some View {
        // Stepping is driven by the press state, so the release action is empty.
        Button {} label: {
            Image(systemName: symbol)
                .font(.title.weight(.semibold))
                .foregroundColor(.accentColor)
                .frame(maxWidth: .infinity, minHeight: 56)
                .contentShape(Rectangle())
                .surface()
        }
        .buttonStyle(PressReportingStyle(onChange: press))
        .accessibilityLabel(label)
        .accessibilityAction { action(0) }
        .onDisappear { press(false) }
    }

    private func press(_ isPressed: Bool) {
        repeater?.cancel()
        repeater = nil
        guard isPressed else { return }
        action(0)
        repeater = Task { @MainActor in
            var delay: UInt64 = 400_000_000
            var tick = 1
            while true {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                action(tick)
                tick += 1
                delay = 50_000_000
            }
        }
    }
}

private struct PressReportingStyle: ButtonStyle {
    let onChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .onChange(of: configuration.isPressed, perform: onChange)
    }
}
