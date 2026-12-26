import SwiftUI
import UIKit

// MARK: - Palette
//
// The single source of truth for colour, type, spacing and radii.
// Rules and exceptions live in /DESIGN.md. Lime means live state, the primary
// action or the current selection, and nothing else.

enum HelmColor {
    // Surfaces.
    static let bg = Color(hex: Hex.bg)
    /// Cards and inputs.
    static let surface = Color(hex: 0x141618)
    /// User bubbles, sheets, controls sitting on a card.
    static let raised = Color(hex: 0x1D2023)
    /// Sunken background for code and command output.
    static let well = Color(hex: 0x08090A)
    /// 1px borders and dividers.
    static let line = Color(hex: Hex.line)
    /// Neutral translucent fill: tracks, tags, icon tiles.
    static let fill = Color.white.opacity(0.06)

    // Text.
    static let textPrimary = Color(hex: Hex.text)
    static let textSecondary = Color.white.opacity(0.7)
    static let muted = Color(hex: Hex.muted)

    // Signal.
    static let lime = Color(hex: Hex.lime)
    /// Ink used on top of lime fills.
    static let onLime = Color(hex: Hex.bg)

    // Status.
    static let success = Color(hex: 0x5BD68A)
    static let warning = Color(hex: 0xF5B544)
    static let danger = Color(hex: 0xFF5A52)

    /// Values also needed by UIKit appearance proxies.
    enum Hex {
        static let bg: UInt32 = 0x0B0C0D
        static let line: UInt32 = 0x24272A
        static let text: UInt32 = 0xECEDEE
        static let muted: UInt32 = 0x8A8F94
        static let lime: UInt32 = 0xC6F24E
    }

    /// Chat category hues (documented exception: they identify, not signal).
    enum Category {
        static let teal = Color(hex: 0x6FD3C1)
        static let violet = Color(hex: 0xB79CFF)
        static let green = Color(hex: 0x7FD98A)
        static let orange = Color(hex: 0xFF9F6E)
        static let blue = Color(hex: 0x8CB8FF)
        static let sky = Color(hex: 0x8FD3FF)
    }

    /// Code highlighting (documented exception).
    enum Syntax {
        static let keyword = Color(hex: 0xB79CFF)
        static let string = Color(hex: 0xF2C27B)
        static let number = Color(hex: 0x8FD3FF)
        static let typeName = Color(hex: 0x9EE6C4)
    }

    static func uiColor(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha)
    }
}

// MARK: - Type

/// Roles map onto Dynamic Type styles whose default sizes match the spec
/// (title 20, headline 16, body 15, subhead 13, caption 12).
enum HelmFont {
    static let title = Font.system(.title3, weight: .semibold)
    static let headline = Font.system(.callout, weight: .semibold)
    static let body = Font.system(.subheadline)
    static let subhead = Font.system(.footnote, weight: .medium)
    static let caption = Font.system(.caption)

    /// SF Mono, for commands, paths and output.
    static func mono(_ style: Font.TextStyle = .caption, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced, weight: weight)
    }
}

// MARK: - Spacing, radii, motion

enum HelmSpace {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    /// Gap between sections.
    static let section: CGFloat = 20
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 36
}

enum HelmRadius {
    /// Tags, icon tiles, code blocks. Pills use Capsule().
    static let chip: CGFloat = 10
    static let card: CGFloat = 20
    /// The tight corner on a user bubble.
    static let tail: CGFloat = 6
}

enum HelmMotion {
    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.85)
    static let snappy = Animation.spring(response: 0.22, dampingFraction: 0.9)
    static let gentle = Animation.spring(response: 0.42, dampingFraction: 0.88)

    static var reduced: Bool { UIAccessibility.isReduceMotionEnabled }

    /// The animation to use, or nil when Reduce Motion is on.
    static func animation(_ a: Animation = spring) -> Animation? { reduced ? nil : a }

    /// Message and card entrance.
    static var appear: AnyTransition {
        reduced ? .opacity : .opacity.combined(with: .offset(y: 8)).combined(with: .scale(scale: 0.985, anchor: .top))
    }
}

/// `withAnimation` that honours Reduce Motion.
@discardableResult
func withHelmAnimation<Result>(_ animation: Animation = HelmMotion.spring, _ body: () throws -> Result) rethrows -> Result {
    try withAnimation(HelmMotion.animation(animation), body)
}

// MARK: - Appearance (UIKit chrome)

enum HelmAppearance {
    static func install() {
        let bg = HelmColor.uiColor(HelmColor.Hex.bg, alpha: 0.72)
        let primary = HelmColor.uiColor(HelmColor.Hex.text)
        let secondary = HelmColor.uiColor(HelmColor.Hex.muted)
        let lime = HelmColor.uiColor(HelmColor.Hex.lime)
        let hairline = HelmColor.uiColor(HelmColor.Hex.line)

        let nav = UINavigationBarAppearance()
        nav.configureWithTransparentBackground()
        nav.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        nav.backgroundColor = bg
        nav.shadowColor = hairline
        nav.titleTextAttributes = [
            .foregroundColor: primary,
            .font: UIFontMetrics(forTextStyle: .callout).scaledFont(for: .systemFont(ofSize: 16, weight: .semibold), maximumPointSize: 22),
        ]
        nav.largeTitleTextAttributes = [
            .foregroundColor: primary,
            .font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .systemFont(ofSize: 32, weight: .semibold), maximumPointSize: 44),
            .kern: -0.6,
        ]
        let scrollEdge = UINavigationBarAppearance()
        scrollEdge.configureWithTransparentBackground()
        scrollEdge.titleTextAttributes = nav.titleTextAttributes
        scrollEdge.largeTitleTextAttributes = nav.largeTitleTextAttributes
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = scrollEdge

        let tab = UITabBarAppearance()
        tab.configureWithTransparentBackground()
        tab.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        tab.backgroundColor = bg
        tab.shadowColor = hairline
        for item in [tab.stackedLayoutAppearance, tab.inlineLayoutAppearance, tab.compactInlineLayoutAppearance] {
            item.normal.iconColor = secondary
            item.normal.titleTextAttributes = [.foregroundColor: secondary, .font: UIFont.systemFont(ofSize: 10, weight: .medium)]
            item.selected.iconColor = lime
            item.selected.titleTextAttributes = [.foregroundColor: lime, .font: UIFont.systemFont(ofSize: 10, weight: .semibold)]
        }
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab

        UITableView.appearance().backgroundColor = .clear
        UIRefreshControl.appearance().tintColor = lime
    }
}

// MARK: - Background

struct HelmBackground: View {
    var body: some View { HelmColor.bg.ignoresSafeArea() }
}

/// Frosted fill for floating chrome: sticky bars, tab bar, sheets.
struct HelmChrome: View {
    /// Draws the line along the top edge.
    var hairline = true

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay(HelmColor.bg.opacity(0.72))
            .overlay(alignment: .top) {
                if hairline { Rectangle().fill(HelmColor.line).frame(height: 1) }
            }
            .ignoresSafeArea()
    }
}

extension View {
    /// Screen background for List/Form/ScrollView screens.
    func helmScreen() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background { HelmBackground() }
    }

    /// Card: surface fill, continuous corners, 1px line. No shadows.
    func helmCard(radius: CGFloat = HelmRadius.card, fill: Color = HelmColor.surface, stroke: Color? = nil) -> some View {
        modifier(HelmCardModifier(radius: radius, fill: fill, stroke: stroke))
    }

    /// Row background for inset-grouped Lists and Forms.
    func helmRow() -> some View {
        listRowBackground(HelmColor.surface)
    }

    /// Animation that is dropped when Reduce Motion is on.
    func helmAnimation<V: Equatable>(_ animation: Animation = HelmMotion.spring, value: V) -> some View {
        modifier(HelmAnimationModifier(animation: animation, value: value))
    }
}

struct HelmCardModifier: ViewModifier {
    var radius: CGFloat
    var fill: Color
    var stroke: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(fill))
            .overlay {
                shape.strokeBorder(stroke ?? HelmColor.line, lineWidth: 1)
            }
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

// MARK: - Button styles

/// Lime capsule for the one primary action on a screen.
struct HelmPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var fullWidth = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(HelmFont.headline)
            .foregroundStyle(isEnabled ? HelmColor.onLime : HelmColor.muted)
            .padding(.vertical, 14)
            .padding(.horizontal, 22)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background {
                Capsule().fill(isEnabled ? HelmColor.lime : HelmColor.raised)
            }
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .helmAnimation(HelmMotion.snappy, value: configuration.isPressed)
            .helmAnimation(HelmMotion.spring, value: isEnabled)
    }
}

/// Hairline-bordered secondary button.
struct HelmSecondaryButtonStyle: ButtonStyle {
    var tint: Color = HelmColor.textPrimary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.vertical, 8)
            .padding(.horizontal, 14)
            .background(Capsule().fill(HelmColor.raised))
            .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .helmAnimation(HelmMotion.snappy, value: configuration.isPressed)
    }
}

/// Plain press feedback for tappable cards.
struct HelmPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .helmAnimation(HelmMotion.snappy, value: configuration.isPressed)
    }
}

// MARK: - Live state

/// A dot that emits a slow phosphor ring while active.
struct PulseDot: View {
    var color: Color = HelmColor.lime
    var size: CGFloat = 8
    var isActive: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if isActive && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { ctx in
                    let period = 1.6
                    let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                    Circle()
                        .fill(color)
                        .frame(width: size, height: size)
                        .scaleEffect(1 + 1.6 * t)
                        .opacity(0.55 * (1 - t))
                }
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension SessionState {
    var tint: Color {
        switch self {
        case .running: return HelmColor.lime
        case .starting: return HelmColor.warning
        case .idle: return HelmColor.textSecondary
        case .exited, .unknown: return HelmColor.muted
        }
    }

    var label: String {
        switch self {
        case .running: return "RUNNING"
        case .starting: return "STARTING"
        case .idle: return "IDLE"
        case .exited: return "EXITED"
        case .unknown: return "UNKNOWN"
        }
    }

    var isLive: Bool { self == .running || self == .starting }
}

/// Compact mono state capsule: dot + label.
struct StatePill: View {
    let state: SessionState
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            PulseDot(color: state.tint, size: 6, isActive: state.isLive)
            if !compact {
                Text(state.label)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.6)
            }
        }
        .foregroundStyle(state.tint)
        .padding(.horizontal, compact ? 5 : 7)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(state.tint.opacity(state.isLive ? 0.12 : 0.08)))
        .overlay(Capsule().strokeBorder(state.tint.opacity(0.22), lineWidth: 1))
        .helmAnimation(HelmMotion.spring, value: state)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.rawValue)
    }
}

/// Small mono metadata tag.
struct MonoTag: View {
    let text: String
    var systemImage: String? = nil
    var tint: Color = HelmColor.textSecondary

    var body: some View {
        HStack(spacing: HelmSpace.xs) {
            if let systemImage {
                Image(systemName: systemImage).imageScale(.small)
            }
            Text(text).lineLimit(1)
        }
        .font(HelmFont.mono(.caption2, weight: .medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(RoundedRectangle(cornerRadius: HelmRadius.tail, style: .continuous).fill(HelmColor.fill))
        .overlay(RoundedRectangle(cornerRadius: HelmRadius.tail, style: .continuous).strokeBorder(HelmColor.line, lineWidth: 1))
    }
}

/// Three phosphor bars sweeping like a level meter. Used for "working".
struct ThinkingIndicator: View {
    var color: Color = HelmColor.lime
    var label: String? = "Working"

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            if reduceMotion {
                bars(phase: 0)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { ctx in
                    bars(phase: ctx.date.timeIntervalSinceReferenceDate)
                }
            }
            if let label {
                Text(label)
                    .font(HelmFont.mono(.caption, weight: .medium))
                    .foregroundStyle(HelmColor.textSecondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(HelmColor.raised))
        .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? "Working")
    }

    private func bars(phase: Double) -> some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<4, id: \.self) { i in
                let v = reduceMotion ? 0.6 : (sin(phase * 5.2 - Double(i) * 0.9) + 1) / 2
                Capsule()
                    .fill(color.opacity(0.35 + 0.65 * v))
                    .frame(width: 3, height: 5 + 9 * v)
            }
        }
        .frame(height: 14)
    }
}

// MARK: - Brand

/// The helm-wheel mark from the launch screen.
struct HelmMark: View {
    var size: CGFloat = 72

    var body: some View {
        Image("LaunchLogo")
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Empty state built on the mark: mark, title, one line, optional action.
struct HelmEmptyState<Actions: View>: View {
    let title: String
    let message: String
    let showMark: Bool
    let systemImage: String?
    let actions: () -> Actions

    @State private var shown = false

    init(title: String, message: String, showMark: Bool = true, systemImage: String? = nil,
         @ViewBuilder actions: @escaping () -> Actions) {
        self.title = title
        self.message = message
        self.showMark = showMark
        self.systemImage = systemImage
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 14) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(.title, weight: .light))
                    .foregroundStyle(HelmColor.textSecondary)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(HelmColor.raised))
                    .overlay(Circle().strokeBorder(HelmColor.line, lineWidth: 1))
            } else if showMark {
                HelmMark(size: 84)
            }
            VStack(spacing: 6) {
                Text(title)
                    .font(HelmFont.headline)
                    .foregroundStyle(HelmColor.textPrimary)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(HelmColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            actions()
                .padding(.top, 4)
        }
        .padding(HelmSpace.xl)
        .opacity(shown ? 1 : 0)
        .offset(y: shown ? 0 : 6)
        .onAppear { withHelmAnimation(HelmMotion.gentle) { shown = true } }
    }
}

extension HelmEmptyState where Actions == EmptyView {
    init(title: String, message: String, showMark: Bool = true, systemImage: String? = nil) {
        self.init(title: title, message: message, showMark: showMark, systemImage: systemImage) { EmptyView() }
    }
}

/// Mono uppercase section label, e.g. for Form/List section headers.
struct HelmSectionHeader: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack {
            Text(title.uppercased())
                .font(.system(.caption2, design: .monospaced, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(HelmColor.muted)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(HelmColor.muted)
            }
        }
    }
}

// MARK: - Loading

/// Shimmering placeholder block.
struct SkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var radius: CGFloat = 4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if reduceMotion {
                shape.fill(HelmColor.fill)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                    shape.fill(HelmColor.raised.opacity(0.6 + 0.4 * sin(t * .pi)))
                }
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

/// A list-row-shaped skeleton: badge, two text lines.
struct SkeletonRow: View {
    var body: some View {
        HStack(spacing: HelmSpace.md) {
            SkeletonBlock(width: 40, height: 40, radius: 11)
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                SkeletonBlock(width: 170, height: 12)
                SkeletonBlock(width: 110, height: 9)
            }
            Spacer()
        }
        .padding(.vertical, 6)
        .accessibilityHidden(true)
    }
}
