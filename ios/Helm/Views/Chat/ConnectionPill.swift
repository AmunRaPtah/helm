import SwiftUI

/// Hangs under the chat's header while the live connection is down, says when
/// it is back, then slides away. Tap to try again at once.
struct ConnectionPill: View {
    let stream: SessionStream

    private enum Status { case reconnecting, connected }
    @State private var status: Status?

    var body: some View {
        ZStack(alignment: .top) {
            if let status {
                pill(status)
                    .padding(.top, HelmSpace.sm)
                    .transition(HelmMotion.reduced ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .helmAnimation(HelmMotion.smooth, value: status)
        .onChange(of: stream.isOffline, initial: true) { _, offline in
            if offline {
                status = .reconnecting
            } else if status != nil {
                // Not offline and not live: the chat was closed.
                status = stream.phase == .live ? .connected : nil
            }
        }
        .task(id: status) {
            guard status == .connected else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { status = nil }
        }
        .onChange(of: status) { _, now in
            switch now {
            case .reconnecting: UIAccessibility.post(notification: .announcement, argument: "Connection lost, reconnecting")
            case .connected: UIAccessibility.post(notification: .announcement, argument: "Connected")
            case nil: break
            }
        }
    }

    private func pill(_ status: Status) -> some View {
        Button {
            guard status == .reconnecting else { return }
            Haptics.tap()
            stream.reconnectNow()
        } label: {
            HStack(spacing: HelmSpace.sm) {
                if status == .reconnecting {
                    ProgressView().controlSize(.small).tint(HelmColor.warning)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                }
                Text(status == .reconnecting ? "Reconnecting\u{2026}" : "Connected")
                    .contentTransition(.opacity)
            }
            .font(HelmFont.subhead)
            .foregroundStyle(status == .reconnecting ? HelmColor.warning : HelmColor.success)
            .padding(.horizontal, HelmSpace.lg)
            .frame(minHeight: 36)
            .background(.ultraThinMaterial, in: Capsule())
            .background(HelmColor.raised.opacity(0.72), in: Capsule())
            .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
            // 36pt to look at, 44pt to hit.
            .contentShape(Rectangle().inset(by: -HelmSpace.xs))
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("connection-pill")
        .accessibilityHint(status == .reconnecting ? "Tries again now" : "")
    }
}
