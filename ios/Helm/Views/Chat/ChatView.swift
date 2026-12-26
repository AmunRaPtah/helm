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
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Button {
                        Haptics.tap()
                        showInfo = true
                    } label: {
                        ChatTitle(session: model.session, state: model.state, phase: model.stream.phase,
                                  failed: model.endedInError)
                    }
                    .buttonStyle(.pressable)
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
            ComposerView(model: model)
        }
        .helmAnimation(HelmMotion.smooth, value: model.isExited)
        .helmAnimation(HelmMotion.smooth, value: model.banner)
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
            Image(systemName: "ellipsis")
                .font(HelmFont.headline)
                .foregroundStyle(HelmColor.textPrimary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Chat options")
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
                    withHelmAnimation(HelmMotion.smooth) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onAppear { settleInitialScroll(proxy) }
                .overlay(alignment: .bottom) {
                    if !follower.following {
                        JumpToBottomButton(hasNew: follower.hasUnseen) {
                            Haptics.tap()
                            follower.jump()
                            withHelmAnimation(HelmMotion.smooth) { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                        .padding(.bottom, HelmSpace.md)
                        .transition(HelmMotion.appear)
                    }
                }
                .helmAnimation(HelmMotion.smooth, value: follower.following)
                .helmAnimation(HelmMotion.smooth, value: follower.hasUnseen)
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
            withHelmAnimation(HelmMotion.micro) { ready = true }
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
        LazyVStack(alignment: .leading, spacing: HelmSpace.lg) {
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
        .helmAnimation(HelmMotion.smooth, value: model.transcript.items.count)
        .helmAnimation(HelmMotion.smooth, value: model.pending.count)
        .helmAnimation(HelmMotion.smooth, value: showCard)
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
        case .system(_, let items):
            SystemGroupView(items: items)
        case .date(_, let date):
            DateDivider(date: date)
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
                        ProgressView().controlSize(.small).tint(HelmColor.muted)
                    } else {
                        Image(systemName: "arrow.up.circle")
                    }
                    Text(model.isLoadingOlder ? "Loading earlier messages\u{2026}" : "Earlier messages")
                }
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.textSecondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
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
            DateDivider(date: model.session.createdDate)
        }
    }
}

/// A chat-list row: a plain item, a run of system events, a date divider, or
/// (when tool details are hidden) a run of consecutive tool calls and the
/// thinking between them, shown as one group.
enum ChatRow: Identifiable {
    case item(ChatItem)
    case system(id: String, items: [ChatItem])
    case date(id: String, Date)
    case activity(id: String, items: [ChatItem])

    var id: String {
        switch self {
        case .item(let i): return i.id
        case .system(let id, _), .date(let id, _), .activity(let id, _): return id
        }
    }

    /// A quiet stretch longer than this gets a new date divider.
    private static let dateGap: Double = 3600

    static func build(_ items: [ChatItem], groupTools: Bool) -> [ChatRow] {
        var rows: [ChatRow] = []
        var run: [ChatItem] = []
        var pendingThinking: [ChatItem] = []
        var events: [ChatItem] = []
        var lastTs: Double?

        // Groups are keyed by their first item, so a row keeps its identity as it grows.
        func flushTools() {
            if run.contains(where: { if case .tool = $0.kind { return true } else { return false } }) {
                rows.append(.activity(id: "activity-" + run[0].id, items: run))
            } else {
                rows.append(contentsOf: run.map { .item($0) })
            }
            run = []
            rows.append(contentsOf: pendingThinking.map { .item($0) })
            pendingThinking = []
        }
        func flushEvents() {
            if !events.isEmpty { rows.append(.system(id: "events-" + events[0].id, items: events)) }
            events = []
        }

        for item in items {
            if let ts = item.ts {
                if let last = lastTs, needsDivider(from: last, to: ts) {
                    flushTools()
                    flushEvents()
                    rows.append(.date(id: "date-" + item.id, Date(timeIntervalSince1970: ts)))
                }
                lastTs = ts
            }
            // Errors stay on their own line; every other system event folds.
            if case .system(let s) = item.kind, s.style != .error {
                flushTools()
                events.append(item)
                continue
            }
            flushEvents()
            switch item.kind {
            case .tool where groupTools:
                run.append(contentsOf: pendingThinking)
                pendingThinking = []
                run.append(item)
            case .thinking where groupTools:
                // Thinking inside a run of tools folds into it; before any tool it stands alone.
                if run.isEmpty { rows.append(.item(item)) } else { pendingThinking.append(item) }
            default:
                flushTools()
                rows.append(.item(item))
            }
        }
        flushTools()
        flushEvents()
        return rows
    }

    private static func needsDivider(from a: Double, to b: Double) -> Bool {
        if b - a > dateGap { return true }
        guard b > a else { return false }
        return !Calendar.current.isDate(Date(timeIntervalSince1970: a), inSameDayAs: Date(timeIntervalSince1970: b))
    }

    /// The activity row the agent is still inside: the last one, with only thinking after it.
    static func trailingActivityId(_ rows: [ChatRow]) -> String? {
        for row in rows.reversed() {
            switch row {
            case .activity(let id, _): return id
            case .item(let i):
                if case .thinking = i.kind { continue }
                return nil
            case .system, .date: return nil
            }
        }
        return nil
    }
}
