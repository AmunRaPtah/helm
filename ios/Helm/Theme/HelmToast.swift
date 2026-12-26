import SwiftUI
import UIKit

/// Short message at the top of the screen, above sheets too:
/// `HelmToast.success("Copied")`.
@MainActor
enum HelmToast {
    enum Kind {
        case success, error, info

        var symbol: String {
            switch self {
            case .success: return "checkmark.circle.fill"
            case .error: return "exclamationmark.triangle.fill"
            case .info: return "info.circle.fill"
            }
        }

        var tint: Color {
            switch self {
            case .success: return HelmColor.success
            case .error: return HelmColor.danger
            case .info: return HelmColor.textSecondary
            }
        }
    }

    static func success(_ text: String) { Haptics.success(); show(text, .success) }
    static func error(_ text: String) { Haptics.warning(); show(text, .error) }
    /// Tappable when `action` is given.
    static func info(_ text: String, action: (() -> Void)? = nil) { show(text, .info, action: action) }

    // A window of its own, only as tall as the toast, so it sits above sheets
    // and never takes a touch meant for the screen under it.
    private static var window: UIWindow?
    private static var hide: Task<Void, Never>?
    private static let state = ToastState()

    private static func show(_ text: String, _ kind: Kind, action: (() -> Void)? = nil) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        hide?.cancel()
        state.item = ToastState.Item(text: text, kind: kind, action: action)

        let w = window ?? UIWindow(windowScene: scene)
        let host = (w.rootViewController as? UIHostingController<ToastHost>) ?? UIHostingController(rootView: ToastHost(state: state))
        host.view.backgroundColor = .clear
        w.rootViewController = host
        w.windowLevel = .alert + 1
        w.backgroundColor = .clear
        w.overrideUserInterfaceStyle = .dark
        let width = scene.screen.bounds.width
        let top = scene.windows.first { $0 !== w }?.safeAreaInsets.top ?? 0
        let fit = UIHostingController(rootView: ToastCard(item: state.item!))
            .sizeThatFits(in: CGSize(width: width - 32, height: 300))
        w.frame = CGRect(x: 0, y: 0, width: width, height: top + fit.height + 16)
        w.isHidden = false
        window = w
        withAnimation(HelmMotion.reduced ? HelmMotion.standard : HelmMotion.smooth) { state.shown = true }
        UIAccessibility.post(notification: .announcement, argument: text)

        // Longer texts and errors stay up longer.
        let seconds = min(6, (kind == .error ? 3.0 : 1.8) + Double(text.count) / 40)
        hide = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    static func dismiss() {
        hide?.cancel()
        withAnimation(HelmMotion.reduced ? HelmMotion.standard : HelmMotion.smooth) { state.shown = false }
        hide = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            window?.isHidden = true
            window = nil
        }
    }
}

@Observable
@MainActor
final class ToastState {
    struct Item {
        let text: String
        let kind: HelmToast.Kind
        let action: (() -> Void)?
    }
    var item: Item?
    var shown = false
}

private struct ToastHost: View {
    let state: ToastState
    @State private var drag: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if let item = state.item {
                ToastCard(item: item)
                    .offset(y: min(0, drag))
                    .offset(y: state.shown || HelmMotion.reduced ? 0 : -120)
                    .opacity(state.shown ? 1 : 0)
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { drag = $0.translation.height }
                            .onEnded { v in
                                if v.translation.height < -16 || v.predictedEndTranslation.height < -60 { HelmToast.dismiss() }
                                withHelmAnimation(HelmMotion.snappy) { drag = 0 }
                            }
                    )
                    .onTapGesture {
                        item.action?()
                        HelmToast.dismiss()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(item.action == nil ? [] : .isButton)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, HelmSpace.xs)
        .padding(.horizontal, HelmSpace.lg)
        .frame(maxWidth: .infinity)
    }
}

private struct ToastCard: View {
    let item: ToastState.Item

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            Image(systemName: item.kind.symbol)
                .foregroundStyle(item.kind.tint)
                .accessibilityHidden(true)
            Text(item.text)
                .foregroundStyle(HelmColor.textPrimary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(HelmFont.subhead)
        .padding(.horizontal, HelmSpace.lg)
        .padding(.vertical, HelmSpace.md)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous))
        .background(HelmColor.raised.opacity(0.72), in: RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous).strokeBorder(HelmColor.line, lineWidth: 1))
    }
}
