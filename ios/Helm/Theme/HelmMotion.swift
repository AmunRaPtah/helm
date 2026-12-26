import SwiftUI

// Motion tokens and primitives. Rules are in ios/DESIGN.md, "Motion".
// Demo of every primitive: Settings, long-press the version number.

enum HelmMotion {
    /// Taps, toggles, button morphs.
    static let snappy = Animation.spring(Spring(mass: 1, stiffness: 500, damping: 35))
    /// Cards, layout changes, expand and collapse.
    static let smooth = Animation.spring(Spring(mass: 1, stiffness: 300, damping: 30))
    /// Sheets and page transitions.
    static let gentle = Animation.spring(Spring(mass: 1, stiffness: 180, damping: 24))

    /// A button or icon turning into another one.
    static let morph = Animation.spring(response: 0.28, dampingFraction: 0.78)
    /// Content moving inside a sheet as it opens or changes height.
    static let sheet = Animation.spring(response: 0.45, dampingFraction: 0.9)

    // Timed curves, only where a spring makes no sense (fades, progress).
    static let micro = curve(0.15)
    static let standard = curve(0.25)
    static let page = curve(0.4)

    private static func curve(_ duration: Double) -> Animation {
        .timingCurve(0.2, 0.8, 0.2, 1, duration: duration)
    }

    static var reduced: Bool { UIAccessibility.isReduceMotionEnabled }

    /// The animation to use, or nil when Reduce Motion is on.
    static func animation(_ a: Animation = smooth) -> Animation? { reduced ? nil : a }

    /// Entrance for messages, cards and rows: fade up 8pt. A crossfade under Reduce Motion.
    static var appear: AnyTransition {
        reduced
            ? .opacity.animation(standard)
            : .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity)
    }

    /// Badges, checks and small marks popping in.
    static var pop: AnyTransition {
        reduced ? .opacity.animation(micro) : .scale(scale: 0.4).combined(with: .opacity)
    }
}

/// `withAnimation` that honours Reduce Motion.
@discardableResult
func withHelmAnimation<Result>(_ animation: Animation = HelmMotion.smooth, _ body: () throws -> Result) rethrows -> Result {
    try withAnimation(HelmMotion.animation(animation), body)
}

extension View {
    /// Animation that is dropped when Reduce Motion is on.
    func helmAnimation<V: Equatable>(_ animation: Animation = HelmMotion.smooth, value: V) -> some View {
        modifier(HelmAnimationModifier(animation: animation, value: value))
    }

    /// Fades the view up into place the first time it appears. For items inserted
    /// into a visible list use `.transition(HelmMotion.appear)` instead, so rows
    /// do not replay the entrance when they are scrolled back in.
    func fadeSlideIn(delay: Double = 0) -> some View {
        modifier(FadeSlideIn(delay: delay))
    }
}

struct HelmAnimationModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: V

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

// MARK: - Pressable

/// Press feedback shared by every tappable surface.
struct PressEffect: ViewModifier {
    let isPressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(isPressed ? 0.85 : 1)
            .animation(reduceMotion ? HelmMotion.micro : HelmMotion.snappy, value: isPressed)
    }
}

/// `.buttonStyle(.pressable)`: scale 0.97, opacity 0.85, snappy spring back.
struct PressableStyle: ButtonStyle {
    var haptic = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .modifier(PressEffect(isPressed: configuration.isPressed))
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in haptic && pressed }
    }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
    /// For cards and rows whose action plays no haptic of its own.
    static var pressableCard: PressableStyle { PressableStyle(haptic: true) }
}

// MARK: - FadeSlideIn

private struct FadeSlideIn: ViewModifier {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
            .onAppear {
                guard !shown else { return }
                withAnimation((reduceMotion ? HelmMotion.standard : HelmMotion.smooth).delay(delay)) { shown = true }
            }
    }
}

// MARK: - Collapse

/// Shows or hides content by animating its height, fading it as it goes.
struct Collapse<Content: View>: View {
    let isExpanded: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isExpanded {
                content.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .clipped()
        .helmAnimation(HelmMotion.smooth, value: isExpanded)
    }
}

// MARK: - Shimmer

/// Placeholder block with a light band passing over it while content loads.
struct SkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var radius: CGFloat = 4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(HelmColor.surface)
            .overlay {
                if reduceMotion {
                    shape.fill(HelmColor.raised)
                } else {
                    GeometryReader { geo in
                        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: false)) { ctx in
                            let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                            LinearGradient(colors: [HelmColor.raised.opacity(0), HelmColor.raised, HelmColor.raised.opacity(0)],
                                           startPoint: .leading, endPoint: .trailing)
                                .offset(x: geo.size.width * (2 * t - 1))
                        }
                    }
                }
            }
            .clipShape(shape)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .accessibilityHidden(true)
    }
}
