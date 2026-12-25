import SwiftUI

/// The only place that touches Liquid Glass APIs.
enum GlassSurface {
    static let preferenceKey = "liquidGlassEnabled"

    static var isSupported: Bool {
        if #available(iOS 26, *) { return true }
        return false
    }
}

private struct SurfaceModifier: ViewModifier {
    @AppStorage(GlassSurface.preferenceKey) private var glassEnabled = true

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if #available(iOS 26, *), glassEnabled {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(Color(.secondarySystemGroupedBackground), in: shape)
        }
    }
}

private struct ProminentButtonModifier: ViewModifier {
    @AppStorage(GlassSurface.preferenceKey) private var glassEnabled = true

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *), glassEnabled {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

extension View {
    func surface() -> some View {
        modifier(SurfaceModifier())
    }

    func prominentButton() -> some View {
        modifier(ProminentButtonModifier())
    }
}
