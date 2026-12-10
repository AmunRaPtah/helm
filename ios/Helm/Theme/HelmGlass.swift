import SwiftUI

/// Translucent glass surface: material fill, a soft top highlight, a gradient
/// rim and layered shadows for depth. `glow` (0...1) adds a tinted halo for
/// live surfaces.
struct HelmGlassModifier: ViewModifier {
    var radius: CGFloat = HelmRadius.card
    var tint: Color = HelmColor.lime
    var glow: Double = 0

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(LinearGradient(colors: [Color.white.opacity(0.07), Color.white.opacity(0.0)],
                                              startPoint: .top, endPoint: .center))
                    shape.fill(tint.opacity(0.05 * glow))
                }
                .shadow(color: .black.opacity(0.32), radius: 16, y: 10)
                .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                .shadow(color: tint.opacity(0.22 * glow), radius: 18)
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.20), Color.white.opacity(0.05), tint.opacity(0.10 + 0.30 * glow)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
            }
    }
}

extension View {
    func helmGlass(radius: CGFloat = HelmRadius.card, tint: Color = HelmColor.lime, glow: Double = 0) -> some View {
        modifier(HelmGlassModifier(radius: radius, tint: tint, glow: glow))
    }
}
