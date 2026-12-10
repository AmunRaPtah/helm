import SwiftUI

struct ChatTitle: View {
    let session: Session
    let state: SessionState
    let phase: SessionStream.Phase

    var body: some View {
        VStack(spacing: 2) {
            // Crossfades when the auto-title (or a rename) lands.
            Text(session.displayTitle)
                .font(.system(.subheadline, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(HelmColor.textPrimary)
                .lineLimit(1)
                .id(session.displayTitle)
                .transition(.blurReplace)
            HStack(spacing: 5) {
                StateDot(state: displayState)
                Text(subtitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentTransition(.opacity)
            }
            .font(HelmFont.mono(.caption2))
            .foregroundStyle(subtitleColor)
            .helmAnimation(HelmMotion.spring, value: subtitle)
        }
        .frame(maxWidth: 240)
        .helmAnimation(.easeInOut(duration: 0.35), value: session.displayTitle)
        .accessibilityElement(children: .combine)
    }

    private var displayState: SessionState {
        switch phase {
        case .connecting, .waiting: return .starting
        case .idle, .live: return state
        }
    }

    private var subtitleColor: Color {
        switch phase {
        case .waiting: return HelmColor.amber
        default: return HelmColor.textSecondary
        }
    }

    private var subtitle: String {
        switch phase {
        case .connecting: return "Connecting\u{2026}"
        case .waiting(let s): return "Offline, retrying in \(s)s"
        case .idle, .live:
            let h = HarnessStyle.of(session.harness).shortName
            let p = session.profile.map { " (\($0))" } ?? ""
            return session.cwd.isEmpty ? h + p : "\(h)\(p) \u{00B7} \(session.cwdBasename)"
        }
    }
}

struct EmptyChatHeader: View {
    let session: Session
    @State private var shown = false

    var body: some View {
        let style = HarnessStyle.of(session.harness)
        VStack(spacing: 14) {
            ZStack {
                RadialGradient(colors: [style.color.opacity(0.22), .clear], center: .center, startRadius: 0, endRadius: 70)
                    .frame(width: 150, height: 150)
                HarnessBadge(harness: session.harness, size: 60)
            }
            .frame(height: 96)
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
                MonoTag(text: session.id, systemImage: "number")
                MonoTag(text: session.permission, systemImage: "lock.open")
            }
            Text("Started \(HelmDates.full(session.createdDate))")
                .font(HelmFont.mono(.caption2))
                .foregroundStyle(HelmColor.textTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.97)
        .onAppear { withHelmAnimation(HelmMotion.gentle) { shown = true } }
    }
}

/// Shown when the user has scrolled up: an arrow, or "New output" once
/// something arrived below.
struct JumpToBottomButton: View {
    var hasNew = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 13, weight: .bold))
                if hasNew {
                    Text("New output")
                        .font(.system(.footnote, weight: .semibold))
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .foregroundStyle(hasNew ? HelmColor.onLime : HelmColor.textPrimary)
            .padding(.horizontal, hasNew ? 14 : 0)
            .frame(minWidth: 38, minHeight: 38)
            .background {
                if hasNew {
                    Capsule().fill(HelmColor.limeGradient)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay(Capsule().strokeBorder(Color.white.opacity(hasNew ? 0.25 : 0.14), lineWidth: 1))
            .shadow(color: (hasNew ? HelmColor.lime : Color.black).opacity(0.35), radius: 12, y: 4)
        }
        .buttonStyle(HelmPressStyle())
        .accessibilityLabel(hasNew ? "New output, jump to bottom" : "Jump to bottom")
    }
}

/// "Started Tue 9 Dec 2026, 14:41" above the first message.
struct StartedDivider: View {
    let date: Date

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(HelmColor.hairline).frame(height: 1)
            Text("Started \(HelmDates.full(date))")
                .font(HelmFont.mono(.caption2, weight: .medium))
                .foregroundStyle(HelmColor.textTertiary)
                .fixedSize()
            Rectangle().fill(HelmColor.hairline).frame(height: 1)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Placeholder rows while the first page of history loads.
struct HistorySkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Spacer(minLength: 80)
                SkeletonBlock(height: 34, radius: 16)
            }
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(height: 12)
                SkeletonBlock(height: 12)
                SkeletonBlock(width: 180, height: 12)
            }
            SkeletonBlock(height: 54, radius: HelmRadius.card)
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(height: 12)
                SkeletonBlock(width: 220, height: 12)
            }
        }
        .padding(.top, 8)
        .accessibilityLabel("Loading chat")
    }
}

struct ResumeBanner: View {
    let isResuming: Bool
    var action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "moon.zzz.fill")
                .foregroundStyle(HelmColor.textTertiary)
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
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(HelmColor.surface.opacity(0.92))
        .overlay(alignment: .top) { Rectangle().fill(HelmColor.hairline).frame(height: 1) }
    }
}

struct ErrorBanner: View {
    let text: String
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(HelmColor.amber)
            Text(text)
                .font(.footnote)
                .foregroundStyle(HelmColor.textPrimary)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.caption.weight(.bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(HelmColor.textSecondary)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(HelmColor.amber.opacity(0.10))
        .background(HelmColor.surface)
        .overlay(alignment: .leading) { Rectangle().fill(HelmColor.amber).frame(width: 2) }
    }
}
