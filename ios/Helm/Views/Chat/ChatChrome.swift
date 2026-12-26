import SwiftUI

struct ChatTitle: View {
    let session: Session
    let state: SessionState
    let phase: SessionStream.Phase
    var failed = false

    var body: some View {
        VStack(spacing: HelmSpace.xxs) {
            // Crossfades when the auto-title (or a rename) lands.
            Text(session.displayTitle)
                .font(HelmFont.headline)
                .foregroundStyle(HelmColor.textPrimary)
                .lineLimit(1)
                .id(session.displayTitle)
                .transition(.opacity)
            HStack(spacing: 6) {
                PulseDot(color: dotColor, size: 6, isActive: isLive)
                Text(subtitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentTransition(.opacity)
            }
            .font(HelmFont.caption)
            .foregroundStyle(HelmColor.textSecondary)
            .helmAnimation(HelmMotion.smooth, value: subtitle)
            .helmAnimation(HelmMotion.smooth, value: dotColor)
        }
        .frame(maxWidth: 240, minHeight: 44)
        // The bar has a fixed height; let the title grow a little, then stop.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .helmAnimation(HelmMotion.smooth, value: session.displayTitle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(session.displayTitle), \(spokenState), \(subtitle)")
    }

    private var isLive: Bool { phase == .live && state == .running }

    private var dotColor: Color {
        switch phase {
        case .connecting, .waiting: return HelmColor.warning
        case .idle, .live:
            if state == .running { return HelmColor.lime }
            return failed ? HelmColor.danger : HelmColor.muted
        }
    }

    private var spokenState: String { failed ? "stopped on an error" : state.label }

    private var subtitle: String {
        switch phase {
        case .connecting: return "Connecting\u{2026}"
        case .waiting(let s): return "Offline, retrying in \(s)s"
        case .idle, .live:
            let agent = session.agentLabel + (session.profile.map { " (\($0))" } ?? "")
            return session.cwd.isEmpty ? agent : "\(agent) \u{00B7} \(session.shortCwd)"
        }
    }
}

struct EmptyChatHeader: View {
    let session: Session
    @State private var shown = false

    var body: some View {
        let style = HarnessStyle.of(session.harness)
        VStack(spacing: 14) {
            HarnessBadge(harness: session.harness, size: 60)
                .padding(.bottom, HelmSpace.xs)
            VStack(spacing: 6) {
                Text(style.shortName)
                    .font(.system(.title3, weight: .bold))
                    .tracking(-0.3)
                    .foregroundStyle(HelmColor.textPrimary)
                if !session.cwd.isEmpty {
                    Text(session.cwd)
                        .font(HelmFont.mono(.caption))
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.center)
                }
            }
            HStack(spacing: 6) {
                HelmTag(text: session.id, systemImage: "number")
                HelmTag(text: session.permission, systemImage: "lock.open")
            }
            Text("Started \(HelmDates.full(session.createdDate))")
                .font(HelmFont.mono(.caption2))
                .foregroundStyle(HelmColor.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.97)
        .onAppear { withHelmAnimation(HelmMotion.gentle) { shown = true } }
    }
}

/// Shown when the user has scrolled up: a round arrow, or "New activity" once
/// something arrived below.
struct JumpToBottomButton: View {
    var hasNew = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                if hasNew {
                    Text("New activity").transition(.opacity)
                }
            }
            .font(HelmFont.subhead.weight(.semibold))
            .foregroundStyle(HelmColor.textPrimary)
            .padding(.horizontal, hasNew ? HelmSpace.lg : 0)
            .frame(minWidth: 44, minHeight: 44)
            .background(HelmColor.bg.opacity(0.72), in: Capsule())
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(hasNew ? "New activity, jump to bottom" : "Jump to bottom")
        .accessibilityIdentifier("jump-to-bottom")
    }
}

/// "Today 19:06" between two hairlines.
struct DateDivider: View {
    let date: Date

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            Rectangle().fill(HelmColor.line).frame(height: 1)
            Text(HelmDates.divider(date))
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
                .fixedSize()
            Rectangle().fill(HelmColor.line).frame(height: 1)
        }
        .padding(.vertical, HelmSpace.xs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Placeholder rows while the first page of history loads.
struct HistorySkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.lg) {
            HStack {
                Spacer(minLength: 80)
                SkeletonBlock(height: 34, radius: 16)
            }
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                SkeletonBlock(height: 12)
                SkeletonBlock(height: 12)
                SkeletonBlock(width: 180, height: 12)
            }
            SkeletonBlock(height: 54, radius: HelmRadius.card)
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                SkeletonBlock(height: 12)
                SkeletonBlock(width: 220, height: 12)
            }
        }
        .padding(.top, HelmSpace.sm)
        .accessibilityLabel("Loading chat")
    }
}

struct ResumeBanner: View {
    let isResuming: Bool
    var action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "moon.zzz.fill")
                .foregroundStyle(HelmColor.muted)
            VStack(alignment: .leading, spacing: 1) {
                Text("Session exited")
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(HelmColor.textPrimary)
                Text("Resume to continue where it left off.")
                    .font(.caption)
                    .foregroundStyle(HelmColor.textSecondary)
            }
            Spacer()
            Button(action: action) {
                Group {
                    if isResuming {
                        ProgressView().tint(HelmColor.onLime)
                    } else {
                        Label("Resume", systemImage: "play.fill")
                    }
                }
                .font(.system(.subheadline, weight: .semibold))
            }
            .buttonStyle(HelmPrimaryButtonStyle(fullWidth: false))
            .controlSize(.small)
            .disabled(isResuming)
        }
        .padding(.horizontal, HelmSpace.lg)
        .padding(.vertical, 10)
        .background(HelmColor.surface.opacity(0.92))
        .overlay(alignment: .top) { Rectangle().fill(HelmColor.line).frame(height: 1) }
    }
}

struct ErrorBanner: View {
    let text: String
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(HelmColor.warning)
            Text(text)
                .font(.footnote)
                .foregroundStyle(HelmColor.textPrimary)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.caption.weight(.bold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.pressable)
            .foregroundStyle(HelmColor.textSecondary)
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, HelmSpace.lg)
        .padding(.trailing, HelmSpace.xs)
        .padding(.vertical, HelmSpace.xs)
        .background(HelmColor.warning.opacity(0.10))
        .background(HelmColor.surface)
        .overlay(alignment: .leading) { Rectangle().fill(HelmColor.warning).frame(width: 2) }
    }
}
