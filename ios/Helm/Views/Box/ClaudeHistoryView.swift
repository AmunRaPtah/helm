import SwiftUI

/// Recent Claude Code sessions on the box, newest first. Tap for a transcript tail.
struct ClaudeHistoryView: View {
    @Environment(AppStore.self) private var store
    @State private var sessions: [ClaudeSessionRef] = []
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        List {
            if loaded {
                if let error {
                    HelmErrorCard(message: error, retry: { await load() }).controlPlainRow()
                }
                if sessions.isEmpty {
                    HelmEmptyState(title: "No Claude sessions",
                                   message: "Claude Code sessions on the box will appear here.",
                                   showMark: false, systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity)
                        .controlPlainRow()
                }
                ForEach(sessions) { s in
                    NavigationLink {
                        ClaudeTranscriptView(ref: s).helmPushed()
                    } label: {
                        sessionLabel(s)
                    }
                    .helmRow()
                }
            } else if let error {
                HelmLoadFailed(title: "Couldn't load the history", message: error) { await load() }
                    .controlPlainRow()
            } else {
                ControlSkeletonRows()
            }
        }
        .helmScreen()
        .navigationTitle("Claude history")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func sessionLabel(_ s: ClaudeSessionRef) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.xs) {
            Text(s.summary.isEmpty ? "No summary" : s.summary)
                .font(HelmFont.body)
                .foregroundStyle(s.summary.isEmpty ? HelmColor.muted : HelmColor.textPrimary)
                .lineLimit(2)
            HStack(spacing: HelmSpace.xs) {
                HelmTag(text: s.projectLabel, systemImage: "folder")
                Spacer()
                Text(relative(s.modified))
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.muted)
            }
        }
        .padding(.vertical, HelmSpace.xs)
    }

    private func load() async {
        do { sessions = try await store.api.boxClaudeSessions(limit: 60); loaded = true; error = nil }
        catch is CancellationError {}
        catch { self.error = APIClient.describe(error) }
    }

    private func relative(_ ts: Double) -> String {
        guard ts > 0 else { return "" }
        let date = Date(timeIntervalSince1970: ts)
        return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
    }
}

/// Read-only transcript tail for one Claude Code session.
struct ClaudeTranscriptView: View {
    @Environment(AppStore.self) private var store
    let ref: ClaudeSessionRef

    @State private var turns: [ClaudeTurn] = []
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content.padding(HelmSpace.lg)
            }
            .startsAtBottom()
            .onChange(of: turns.last?.id) { old, last in
                // The newest turn is last, so the first load opens there.
                guard old == nil, let last else { return }
                proxy.scrollTo(last, anchor: .bottom)
            }
        }
        .helmScreen()
        .navigationTitle(ref.projectLabel)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { if !loaded { await load() } }
    }

    private var content: some View {
        LazyVStack(alignment: .leading, spacing: HelmSpace.md) {
            if loaded {
                if turns.isEmpty {
                    HelmEmptyState(title: "Nothing to read", message: "This session has no messages yet.",
                                   showMark: false, systemImage: "text.bubble")
                        .frame(maxWidth: .infinity)
                }
                ForEach(turns) { t in turnCard(t) }
                // Below the turns, where the screen opens.
                if let error { HelmErrorCard(message: error, retry: { await load() }) }
            } else if let error {
                HelmLoadFailed(title: "Couldn't load the transcript", message: error) { await load() }
            } else {
                ForEach(0..<4, id: \.self) { _ in turnSkeleton }
            }
        }
    }

    private func load() async {
        do {
            turns = try await store.api.boxClaudeTranscript(project: ref.project, id: ref.id, tail: 80)
            loaded = true
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
    }

    private var turnSkeleton: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            SkeletonBlock(width: 44, height: 8)
            SkeletonBlock(height: 11)
            SkeletonBlock(width: 200, height: 11)
        }
        .padding(HelmSpace.lg)
        .helmCard()
        .accessibilityHidden(true)
    }

    private func turnCard(_ t: ClaudeTurn) -> some View {
        let isUser = t.role == "user"
        return VStack(alignment: .leading, spacing: HelmSpace.xs) {
            Text(isUser ? "You" : t.role.capitalized)
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.textSecondary)
            Text(t.text)
                .font(HelmFont.body)
                .foregroundStyle(HelmColor.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(HelmSpace.lg)
        .helmCard(fill: isUser ? HelmColor.raised : HelmColor.surface)
    }
}
