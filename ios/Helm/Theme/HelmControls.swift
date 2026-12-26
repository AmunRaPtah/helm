import SwiftUI

// Controls shared by every tab. Rules are in ios/DESIGN.md, "Shared controls".

// MARK: - Destructive confirmation

/// A destructive action waiting for a yes. Set it on a `@State` optional and attach
/// `.helmConfirm($pending)` once per screen.
struct HelmConfirm: Identifiable {
    let id = UUID()
    /// The question: "Restart web?"
    let title: String
    var message: String? = nil
    /// The verb on the red button: "Restart".
    let button: String
    let action: @MainActor () async -> Void
}

extension View {
    func helmConfirm(_ pending: Binding<HelmConfirm?>) -> some View {
        modifier(HelmConfirmModifier(pending: pending))
    }
}

private struct HelmConfirmModifier: ViewModifier {
    @Binding var pending: HelmConfirm?

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                pending?.title ?? "",
                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                titleVisibility: .visible,
                presenting: pending
            ) { item in
                Button(item.button, role: .destructive) { Task { await item.action() } }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                if let message = item.message { Text(message) }
            }
            .onChange(of: pending?.id) { _, id in
                if id != nil { Haptics.warning() }
            }
    }
}

// MARK: - Errors

/// Shown above content that is already on screen: what went wrong, and Retry.
struct HelmErrorCard: View {
    let message: String
    var retry: (@MainActor () async -> Void)? = nil
    var dismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: HelmSpace.sm) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(HelmColor.danger)
                .accessibilityHidden(true)
            Text(message)
                .font(HelmFont.subhead)
                .foregroundStyle(HelmColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let retry { RetryButton(action: retry) }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(HelmFont.subhead)
                        .foregroundStyle(HelmColor.muted)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, HelmSpace.lg)
        .padding(.trailing, dismiss == nil ? HelmSpace.sm : 0)
        .padding(.vertical, HelmSpace.xs)
        .frame(minHeight: 52)
        .helmCard(stroke: HelmColor.danger.opacity(0.35))
    }
}

/// Fills the screen when nothing could be loaded at all.
struct HelmLoadFailed: View {
    var title = "Couldn't load this"
    let message: String
    let retry: @MainActor () async -> Void

    var body: some View {
        HelmEmptyState(title: title, message: message, systemImage: "wifi.exclamationmark") {
            RetryButton(action: retry)
        }
        .frame(maxWidth: .infinity)
    }
}

/// "Retry" that shows a spinner while it works.
struct RetryButton: View {
    let action: @MainActor () async -> Void
    @State private var busy = false

    var body: some View {
        Button {
            Haptics.tap()
            busy = true
            Task { await action(); busy = false }
        } label: {
            Text("Retry")
                .opacity(busy ? 0 : 1)
                .overlay { if busy { ProgressView().controlSize(.small) } }
        }
        .buttonStyle(HelmSecondaryButtonStyle())
        .disabled(busy)
    }
}

// MARK: - Tags and chips

/// Small label for a state or a fact. Not tappable.
struct HelmTag: View {
    let text: String
    var systemImage: String? = nil
    var tint: Color = HelmColor.textSecondary

    var body: some View {
        HStack(spacing: HelmSpace.xs) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.system(.caption2, weight: .medium))
        .foregroundStyle(tint)
        .padding(.horizontal, HelmSpace.sm)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint == HelmColor.textSecondary ? HelmColor.fill : tint.opacity(0.12)))
    }
}

/// One choice in a scrolling row of filters. Lime only while selected.
struct HelmFilterChip: View {
    let title: String
    var count: Int? = nil
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                if let count {
                    Text("\(count)").monospacedDigit().foregroundStyle(isOn ? HelmColor.lime : HelmColor.muted)
                }
            }
            .font(HelmFont.subhead)
            .lineLimit(1)
            .foregroundStyle(isOn ? HelmColor.lime : HelmColor.textSecondary)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(Capsule().fill(isOn ? HelmColor.raised : HelmColor.surface))
            .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
            .frame(minHeight: 44)
        }
        .buttonStyle(.pressable)
        .helmAnimation(HelmMotion.snappy, value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Segmented control whose indicator slides to the selection.
struct HelmSegmented<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let label: String
        /// Shown instead of the label, which VoiceOver still reads.
        var systemImage: String? = nil
        var id: Value { value }
    }

    let options: [Option]
    @Binding var selection: Value
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let isOn = option.value == selection
                Button {
                    guard !isOn else { return }
                    Haptics.selection()
                    withHelmAnimation(HelmMotion.snappy) { selection = option.value }
                } label: {
                    Group {
                        if let image = option.systemImage { Image(systemName: image) } else { Text(option.label).lineLimit(1) }
                    }
                    .font(HelmFont.subhead)
                    .foregroundStyle(isOn ? HelmColor.lime : HelmColor.textSecondary)
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                    .background {
                        if isOn {
                            Capsule().fill(HelmColor.raised)
                                .padding(HelmSpace.xs)
                                .matchedGeometryEffect(id: "selected", in: space)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.label)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .background(Capsule().fill(HelmColor.surface))
        .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
    }
}

// MARK: - Progress

/// Circular progress, 0...1.
struct HelmRing: View {
    let value: Double
    var size: CGFloat = 32
    var lineWidth: CGFloat = 3
    /// Lime only while the thing it measures is moving.
    var tint: Color = HelmColor.textSecondary

    var body: some View {
        ZStack {
            Circle().stroke(HelmColor.fill, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(1, max(0, value)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(lineWidth / 2)
        .frame(width: size, height: size)
        .helmAnimation(HelmMotion.smooth, value: value)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((min(1, max(0, value)) * 100).rounded())) percent")
    }
}

/// Slim horizontal bar, 0...1. Fills by scaling, so it stays smooth on live values.
struct HelmBar: View {
    let value: Double
    var tint: Color = HelmColor.lime
    var height: CGFloat = 4

    var body: some View {
        Capsule()
            .fill(HelmColor.fill)
            .overlay(alignment: .leading) {
                Rectangle().fill(tint)
                    .scaleEffect(x: min(1, max(0, value)), anchor: .leading)
            }
            .clipShape(Capsule())
            .frame(height: height)
            .helmAnimation(HelmMotion.smooth, value: value)
            .accessibilityHidden(true)
    }
}

// MARK: - Rows

/// The label of a row that opens something: icon tile, title, one line under it, chevron.
/// Wrap it in a Button or NavigationLink with `.buttonStyle(.pressable)`.
struct HelmNavRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    let systemImage: String
    /// Off inside a List row that draws its own disclosure arrow.
    var chevron = true
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            HelmIconTile(systemImage: systemImage)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(title)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: HelmSpace.sm)
            trailing
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(HelmColor.muted)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

extension HelmNavRow where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, systemImage: String, chevron: Bool = true) {
        self.init(title: title, subtitle: subtitle, systemImage: systemImage, chevron: chevron) { EmptyView() }
    }
}

/// Neutral 36pt square behind a row's icon.
struct HelmIconTile: View {
    let systemImage: String
    var tint: Color = HelmColor.textSecondary

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 36, height: 36)
            .background(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).fill(HelmColor.fill))
            .accessibilityHidden(true)
    }
}
