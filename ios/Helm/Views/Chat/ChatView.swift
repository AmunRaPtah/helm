import SwiftUI

struct ChatView: View {
    @Bindable var model: ChatModel

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var renaming = false
    @State private var renameText = ""
    @State private var confirmDelete = false
    @State private var panel: ChatPanel?
    /// Tabs keep pushed chats alive off screen; only a visible chat may stream.
    @State private var visible = false
    @AppStorage("helm.chat.showToolDetails") private var showToolDetails = false

    private var accent: Color { HarnessStyle.of(model.session.harness).color }

    var body: some View {
        ChatScroll(model: model, accent: accent, showToolDetails: showToolDetails)
            .overlay(alignment: .top) { ConnectionPill(stream: model.stream) }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            .environment(model)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Button {
                        Haptics.tap()
                        panel = .info
                    } label: {
                        ChatTitle(session: model.session, state: model.state, phase: model.stream.phase,
                                  failed: model.endedInError)
                    }
                    .buttonStyle(.pressable)
                    .accessibilityHint("Shows chat info")
                }
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
            .onChange(of: model.turnCompletions) { _, _ in
                if model.endedInError { Haptics.error() } else { Haptics.success() }
            }
            .onChange(of: model.outputTarget) { _, target in
                withHelmAnimation(HelmMotion.gentle) { TabShell.shared.isReceded = target != nil }
            }
            .onAppear {
                visible = true
                store.visibleChat = model.session.id
                model.start()
                Task { await model.refreshSession() }
            }
            .onDisappear {
                visible = false
                if store.visibleChat == model.session.id { store.visibleChat = nil }
                TabShell.shared.isReceded = false
                model.stop()
            }
            .onChange(of: scenePhase) { _, phase in
                guard visible else { return }
                if phase == .active { model.start() } else if phase == .background { model.stop() }
            }
            .sheet(item: $panel) { p in
                panelView(p)
                    // The commands list is long: open it at full height.
                    .presentationDetents(p == .commands ? [.large] : [.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground { HelmChrome(hairline: false) }
            }
            .sheet(item: $model.outputTarget) { target in
                OutputSheet(model: model, stepId: target.id)
                    .presentationDetents([.fraction(0.5), .fraction(0.92)])
                    .presentationDragIndicator(.visible)
                    .presentationContentInteraction(.scrolls)
                    .presentationCornerRadius(HelmRadius.card)
                    .presentationBackground(HelmColor.well)
            }
            .alert("Rename chat", isPresented: $renaming) {
                TextField("Title", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Save") { saveRename() }
            }
            .confirmationDialog("Delete this chat?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    let id = model.session.id
                    dismiss()
                    Task {
                        // Once the screen is off, so it does not go blank on its way out.
                        try? await Task.sleep(for: .milliseconds(450))
                        await store.delete(id)
                    }
                }
            } message: {
                Text(Session.deleteWarning)
            }
    }

    @ViewBuilder
    private func panelView(_ p: ChatPanel) -> some View {
        switch p {
        case .info: ChatInfoSheet(model: model) { startRename() }
        case .commands: CommandsSheet(model: model)
        case .models:
            ModelSheet(models: store.harness(model.session.harness)?.modelInfo ?? [],
                       selected: model.session.modelChoice.id) { m in
                Task { await model.switchModel(to: m) }
            }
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
            ComposerView(model: model) { panel = $0 }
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
            if !model.isExited {
                Button { panel = .commands } label: { Label("Commands", systemImage: "command") }
            }
            Button { panel = .info } label: { Label("Chat info", systemImage: "info.circle") }
            Button {
                UIPasteboard.general.string = model.session.tmuxAttachCommand
                HelmToast.success("Copied")
            } label: { Label("Copy tmux attach", systemImage: "terminal") }
            Button {
                UIPasteboard.general.string = model.session.cwd
                HelmToast.success("Copied")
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
                .onUserDrag { follower.cancelJump() }
                .opacity(ready ? 1 : 0)
                .onPreferenceChange(BottomFollowKey.self) { m in
                    // Content grew, or shrank from under the view: stay pinned if following.
                    if follower.update(m, viewport: outer.size.height), follower.following {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
                .onChange(of: model.pending.count) { old, new in
                    // Sending a message always brings the user back down.
                    guard new > old else { return }
                    jumpDown(proxy)
                }
                .onAppear { settleInitialScroll(proxy) }
                .background { NewActivityWatcher(model: model) { follower.noteNew() } }
                .overlay(alignment: .bottom) {
                    if !follower.following {
                        JumpToBottomButton(hasNew: follower.hasUnseen) {
                            Haptics.tap()
                            jumpDown(proxy)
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

    private func jumpDown(_ proxy: ScrollViewProxy) {
        follower.jump()
        // Not animated: rows measured on the way down send the animation past the end,
        // and the thread is blank until the next scroll.
        proxy.scrollTo("bottom", anchor: .bottom)
        Task { @MainActor in
            // The row just sent, or the keyboard, can still move the end.
            try? await Task.sleep(nanoseconds: 450_000_000)
            if follower.following, follower.isOffBottom { proxy.scrollTo("bottom", anchor: .bottom) }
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
            // Jumped to the bottom while the page was loading: stay there.
            guard !follower.following else {
                proxy.scrollTo("bottom", anchor: .bottom)
                return
            }
            let row = TranscriptStack.rows(model, showToolDetails: showToolDetails).first { $0.contains(anchor: anchor) }
            proxy.scrollTo(row?.id ?? anchor, anchor: .top)
        }
    }
}

/// Reports new output. Its own view, so the reads here don't re-evaluate the scroll view.
private struct NewActivityWatcher: View {
    let model: ChatModel
    var onNew: () -> Void

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: model.transcript.items.last?.id) { onNew() }
            .onChange(of: model.live.itemId) { _, id in if id != nil { onNew() } }
            .onChange(of: model.live.stableBlocks.count) { old, new in if new > old { onNew() } }
    }
}

/// The rows. Reads the transcript (structural changes only); the streaming
/// text and the activity card's timer are read by their own views.
private struct TranscriptStack: View {
    let model: ChatModel
    let accent: Color
    let showToolDetails: Bool
    var onReachTop: (String?) -> Void

    static func rows(_ model: ChatModel, showToolDetails: Bool) -> [ChatRow] {
        ChatRow.build(model.transcript.items, groupTools: !showToolDetails,
                      live: model.isRunning && !model.isReconnecting && model.transcript.progress == nil,
                      liveSince: model.liveSince, hasOlder: model.hasOlder)
    }

    var body: some View {
        let running = model.isRunning
        let progress = running ? model.transcript.progress : nil
        let waiting = model.isReconnecting || progress != nil
        let rows = Self.rows(model, showToolDetails: showToolDetails)
        LazyVStack(alignment: .leading, spacing: HelmSpace.lg) {
            HistoryTop(model: model) { onReachTop(rows.lazy.compactMap(\.anchor).first) }
            ForEach(rows) { row in
                ChatRowView(model: model, row: row, accent: accent, liveId: model.live.itemId, running: running)
                    .id(row.id)
                    .transition(HelmMotion.appear)
            }
            PendingList(model: model, accent: accent)
            if waiting {
                WaitingCard(label: progress ?? waitingLabel)
                    .id("waiting-card")
                    .transition(HelmMotion.appear)
            }
        }
        .padding(.horizontal, HelmSpace.lg)
        .padding(.top, HelmSpace.md)
        .padding(.bottom, HelmSpace.sm)
        .helmAnimation(HelmMotion.smooth, value: model.transcript.items.count)
        .helmAnimation(HelmMotion.smooth, value: model.pending.count)
        .helmAnimation(HelmMotion.smooth, value: model.state)
    }

    /// "Reconnecting to Claude…" when helmd revives a dead runner; "Starting" for a new chat.
    private var waitingLabel: String {
        let verb = model.transcript.isEmpty ? "Starting" : "Reconnecting to"
        return "\(verb) \(HarnessStyle.of(model.session.harness).shortName)\u{2026}"
    }
}

private struct ChatRowView: View {
    let model: ChatModel
    let row: ChatRow
    let accent: Color
    let liveId: String?
    let running: Bool

    var body: some View {
        switch row {
        case .item(let item):
            if item.id == liveId {
                LiveAssistantRow(live: model.live)
            } else {
                ChatItemView(item: item, accent: accent, isLive: running)
            }
        case .system(_, let items):
            SystemGroupView(items: items)
        case .date(_, let date):
            DateDivider(date: date)
        case .activity(let turn):
            ActivityCard(turn: turn, fallbackStart: model.turnStart,
                         onRetry: turn.isLast && model.canResendLast ? { Task { await model.resendLast() } } : nil,
                         onShowOutput: { model.outputTarget = OutputTarget(id: $0) })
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
                    HelmToast.success("Copied")
                } label: { Label("Copy", systemImage: "doc.on.doc") }
            }
    }
}

private struct PendingList: View {
    let model: ChatModel
    let accent: Color

    var body: some View {
        ForEach(model.pending) { p in
            PendingBubble(message: p, accent: accent, reconnecting: model.isReconnecting, exited: model.isExited,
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
