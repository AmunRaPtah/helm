import SwiftUI

struct ChatView: View {
    @Bindable var model: ChatModel

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var renaming = false
    @State private var renameText = ""
    @State private var confirmDelete = false
    @State private var showInfo = false
    /// Tabs keep pushed chats alive off screen; only a visible chat may stream.
    @State private var visible = false
    @AppStorage("helm.chat.showToolDetails") private var showToolDetails = false

    private var accent: Color { HarnessStyle.of(model.session.harness).color }

    var body: some View {
        ChatScroll(model: model, accent: accent, showToolDetails: showToolDetails)
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            .environment(model)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(HelmColor.bg.opacity(0.85), for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Button {
                        Haptics.tap()
                        showInfo = true
                    } label: {
                        ChatTitle(session: model.session, state: model.state, phase: model.stream.phase)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows chat info")
                }
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
            .sensoryFeedback(.success, trigger: model.turnCompletions)
            .onAppear {
                visible = true
                model.start()
                Task { await model.refreshSession() }
            }
            .onDisappear {
                visible = false
                model.stop()
            }
            .onChange(of: scenePhase) { _, phase in
                guard visible else { return }
                if phase == .active { model.start() } else if phase == .background { model.stop() }
            }
            .sheet(isPresented: $showInfo) {
                ChatInfoSheet(model: model) { startRename() }
                    .presentationDetents([.medium, .large])
                    .presentationBackground { HelmChrome(hairline: false) }
            }
            .alert("Rename chat", isPresented: $renaming) {
                TextField("Title", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Save") { saveRename() }
            }
            .confirmationDialog("Delete this chat?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    Task {
                        await store.delete(model.session.id)
                        dismiss()
                    }
                }
            } message: {
                Text("Kills tmux session \(model.session.tmux). Files on the box are kept.")
            }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            if model.isExited {
                ResumeBanner(isResuming: model.isResuming) { Haptics.tap(); Task { await model.resume() } }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let banner = model.banner {
                ErrorBanner(text: banner) { model.banner = nil }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            ComposerView(model: model, accent: accent)
        }
        .helmAnimation(HelmMotion.spring, value: model.isExited)
        .helmAnimation(HelmMotion.spring, value: model.banner)
    }

    private func startRename() {
        renameText = model.session.title
        renaming = true
    }

    private func saveRename() {
        let t = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != model.session.title else { return }
        Task {
            do { try await store.rename(model.session.id, to: t) }
            catch { model.banner = APIClient.describe(error) }
        }
    }

    private var menu: some View {
        Menu {
            Button { startRename() } label: { Label("Rename", systemImage: "pencil") }
            Button { showInfo = true } label: { Label("Chat info", systemImage: "info.circle") }
            Button {
                UIPasteboard.general.string = model.session.tmuxAttachCommand
                Haptics.tap()
            } label: { Label("Copy tmux attach", systemImage: "terminal") }
            Button {
                UIPasteboard.general.string = model.session.cwd
            } label: { Label("Copy working directory", systemImage: "folder") }
            Toggle(isOn: $showToolDetails) { Label("Show every tool call", systemImage: "list.bullet.rectangle") }
            if model.isRunning {
                Button { Task { await model.interrupt() } } label: { Label("Interrupt", systemImage: "stop.circle") }
            }
            if model.isExited {
                Button { Task { await model.resume() } } label: { Label("Resume", systemImage: "play.circle") }
            }
            Divider()
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(HelmColor.textSecondary)
        }
    }
}

/// The scrolling transcript: opens at the bottom, follows new output only
/// while the user is at the bottom, pages older history in at the top.
private struct ChatScroll: View {
    let model: ChatModel
    let accent: Color
    let showToolDetails: Bool

    @State private var follower = BottomFollower()
    /// iOS 17 can't open a ScrollView at the bottom, so the content stays
    /// hidden until the first scroll lands (no visible jump).
    @State private var ready = false
    @State private var shownAt = Date()

    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { outer in
                ScrollView {
                    VStack(spacing: 0) {
                        TranscriptStack(model: model, accent: accent, showToolDetails: showToolDetails) { anchor in
                            loadOlder(proxy, anchor: anchor)
                        }
                        // Outside the LazyVStack so it is never unloaded when the
                        // user scrolls far up.
                        BottomFollowSentinel()
                            .id("bottom")
                    }
                    .coordinateSpace(name: bottomFollowContent)
                }
                .helmScreen()
                .coordinateSpace(name: bottomFollowViewport)
                .startsAtBottom()
                .scrollDismissesKeyboard(.interactively)
                .opacity(ready ? 1 : 0)
                .onPreferenceChange(BottomFollowKey.self) { m in
                    // Content grew (or the keyboard moved): stay pinned if following.
                    if follower.update(m, viewport: outer.size.height), follower.following {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
                .onChange(of: model.pending.count) { old, new in
                    // Sending a message always brings the user back down.
                    guard new > old else { return }
                    follower.jump()
                    withHelmAnimation(HelmMotion.spring) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onAppear { settleInitialScroll(proxy) }
                .overlay(alignment: .bottom) {
                    if !follower.following {
                        JumpToBottomButton(hasNew: follower.hasUnseen) {
                            Haptics.tap()
                            follower.jump()
                            withHelmAnimation(HelmMotion.spring) { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                        .padding(.bottom, 10)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                }
                .helmAnimation(HelmMotion.spring, value: follower.following)
                .helmAnimation(HelmMotion.spring, value: follower.hasUnseen)
            }
        }
    }

    private func settleInitialScroll(_ proxy: ScrollViewProxy) {
        shownAt = Date()
        if #available(iOS 18.0, *) {
            ready = true
            return
        }
        Task { @MainActor in
            await Task.yield()
            proxy.scrollTo("bottom", anchor: .bottom)
            try? await Task.sleep(nanoseconds: 60_000_000)
            proxy.scrollTo("bottom", anchor: .bottom)
            withHelmAnimation(.easeOut(duration: 0.18)) { ready = true }
        }
    }

    /// Prepends the previous page and keeps the row the user was looking at in place.
    private func loadOlder(_ proxy: ScrollViewProxy, anchor: String?) {
        // The top row also appears for a moment while a chat opens; ignore that.
        guard ready, Date().timeIntervalSince(shownAt) > 0.8, model.hasOlder, !model.isLoadingOlder else { return }
        Task { @MainActor in
            guard await model.loadOlder(), let anchor else { return }
            await Task.yield()
            proxy.scrollTo(anchor, anchor: .top)
        }
    }
}

/// The rows. Reads the transcript (structural changes only); the streaming
/// text and the status card's ticking state are read by their own views.
private struct TranscriptStack: View {
    let model: ChatModel
    let accent: Color
    let showToolDetails: Bool
    var onReachTop: (String?) -> Void

    var body: some View {
        let rows = ChatRow.build(model.transcript.items, groupTools: !showToolDetails)
        let running = model.isRunning
        let activeActivity = running ? ChatRow.trailingActivityId(rows) : nil
        let showCard = running || model.finishedTurn != nil
        LazyVStack(alignment: .leading, spacing: 14) {
            HistoryTop(model: model) { onReachTop(rows.first?.id) }
            ForEach(rows) { row in
                ChatRowView(row: row, accent: accent, live: model.live, liveId: model.live.itemId,
                            activeActivity: activeActivity, running: running)
                    .id(row.id)
                    .transition(HelmMotion.appear)
            }
            PendingList(model: model, accent: accent)
            if showCard {
                LiveStatusCard(model: model)
                    .id("status-card")
                    .transition(.asymmetric(insertion: HelmMotion.appear,
                                            removal: .opacity.combined(with: .scale(scale: 0.94, anchor: .top))))
            }
        }
        .padding(.horizontal, HelmSpace.lg)
        .padding(.top, HelmSpace.md)
        .padding(.bottom, HelmSpace.sm)
        .helmAnimation(HelmMotion.spring, value: model.transcript.items.count)
        .helmAnimation(HelmMotion.spring, value: model.pending.count)
        .helmAnimation(HelmMotion.spring, value: showCard)
        .helmAnimation(HelmMotion.gentle, value: model.finishedTurn)
    }
}

private struct ChatRowView: View {
    let row: ChatRow
    let accent: Color
    let live: LiveMessage
    let liveId: String?
    let activeActivity: String?
    let running: Bool

    var body: some View {
        switch row {
        case .item(let item):
            if item.id == liveId {
                LiveAssistantRow(live: live)
            } else {
                ChatItemView(item: item, accent: accent, isLive: running)
            }
        case .activity(let id, let items):
            ToolActivityGroup(items: items, accent: accent, isActive: id == activeActivity)
        }
    }
}

private struct LiveAssistantRow: View {
    let live: LiveMessage

    var body: some View {
        LiveMarkdownView(live: live)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .contextMenu {
                Button {
                    UIPasteboard.general.string = live.text
                    Haptics.tap()
                } label: { Label("Copy", systemImage: "doc.on.doc") }
            }
    }
}

private struct PendingList: View {
    let model: ChatModel
    let accent: Color

    var body: some View {
        ForEach(model.pending) { p in
            PendingBubble(message: p, accent: accent, reconnecting: model.isReconnecting,
                          onRetry: { Task { await model.retry(p) } },
                          onDiscard: { model.discard(p) },
                          onCancel: { Task { await model.cancelQueued(p) } })
                .transition(HelmMotion.appear)
        }
    }
}

/// Top of the transcript: loads older history, or says when the chat began.
private struct HistoryTop: View {
    let model: ChatModel
    var onLoad: () -> Void

    var body: some View {
        if model.isLoadingHistory && model.transcript.isEmpty {
            HistorySkeleton()
        } else if model.transcript.isEmpty && model.pending.isEmpty {
            EmptyChatHeader(session: model.session)
        } else if model.hasOlder {
            Button(action: onLoad) {
                HStack(spacing: 6) {
                    if model.isLoadingOlder {
                        ProgressView().controlSize(.small).tint(HelmColor.lime)
                    } else {
                        Image(systemName: "arrow.up.circle")
                    }
                    Text(model.isLoadingOlder ? "Loading earlier messages\u{2026}" : "Earlier messages")
                }
                .font(HelmFont.mono(.caption, weight: .medium))
                .foregroundStyle(HelmColor.textSecondary)
                .padding(.horizontal, HelmSpace.md)
                .padding(.vertical, 7)
                .helmCard()
            }
            .buttonStyle(HelmPressStyle())
            .frame(maxWidth: .infinity)
            .onAppear(perform: onLoad)
            // A lazy stack can keep this row alive off screen, so onAppear alone
            // misses the user scrolling back up to it: also watch its position.
            .background {
                GeometryReader { g in
                    let near = g.frame(in: .named(bottomFollowViewport)).maxY > -300
                    Color.clear.onChange(of: near) { _, isNear in if isNear { onLoad() } }
                }
            }
        } else {
            StartedDivider(date: model.session.createdDate)
        }
    }
}

/// A chat-list row: a plain item, or (when tool details are hidden) a run of
/// consecutive tool calls and the thinking between them, shown as one group.
enum ChatRow: Identifiable {
    case item(ChatItem)
    case activity(id: String, items: [ChatItem])

    var id: String {
        switch self {
        case .item(let i): return i.id
        case .activity(let id, _): return id
        }
    }

    static func build(_ items: [ChatItem], groupTools: Bool) -> [ChatRow] {
        guard groupTools else { return items.map { .item($0) } }
        var rows: [ChatRow] = []
        var run: [ChatItem] = []
        var pendingThinking: [ChatItem] = []

        func flush() {
            if run.contains(where: { if case .tool = $0.kind { return true } else { return false } }) {
                // Key by the first item so the row keeps its identity as the run grows.
                rows.append(.activity(id: "activity-" + run[0].id, items: run))
            } else {
                rows.append(contentsOf: run.map { .item($0) })
            }
            run = []
        }

        for item in items {
            switch item.kind {
            case .tool:
                run.append(contentsOf: pendingThinking)
                pendingThinking = []
                run.append(item)
            case .thinking:
                // Thinking inside a run of tools folds into it; before any tool it stands alone.
                if run.isEmpty { rows.append(.item(item)) } else { pendingThinking.append(item) }
            default:
                flush()
                rows.append(contentsOf: pendingThinking.map { .item($0) })
                pendingThinking = []
                rows.append(.item(item))
            }
        }
        flush()
        rows.append(contentsOf: pendingThinking.map { .item($0) })
        return rows
    }

    /// The activity row the agent is still inside: the last one, with only thinking after it.
    static func trailingActivityId(_ rows: [ChatRow]) -> String? {
        for row in rows.reversed() {
            switch row {
            case .activity(let id, _): return id
            case .item(let i):
                if case .thinking = i.kind { continue }
                return nil
            }
        }
        return nil
    }
}
