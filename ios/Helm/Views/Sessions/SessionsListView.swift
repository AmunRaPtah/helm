import SwiftUI

struct SessionsListView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    @State private var path: [String] = []
    @State private var showNew = false
    @State private var showSettings = false
    @State private var pending: PendingAction?
    @State private var renaming: Session?
    @State private var renameText = ""
    @State private var duplicating = false
    @State private var query = ""
    /// Selected category filter; empty means all.
    @AppStorage("helm.chats.category") private var category = ""
    @State private var showArchived = false
    /// Grouped, filtered rows. Rebuilt only when the sessions, filter or
    /// search change, not on every render (the list polls every 4 s).
    @State private var groups: [SessionGroup] = []
    @State private var archived: [Session] = []

    /// Actions that ask first.
    private enum PendingAction {
        case stop(Session), delete(Session)

        var title: String {
            switch self {
            case .stop: return "Stop this chat?"
            case .delete: return "Delete this chat?"
            }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            list
                .overlay(alignment: .bottomTrailing) { newChatButton }
                .navigationTitle("Chats")
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { Haptics.tap(); showSettings = true } label: { Image(systemName: "gearshape") }
                            .tint(HelmColor.textSecondary)
                            .accessibilityLabel("Settings")
                    }
                }
                .helmTabRoot(HelmTab.chats)
                .navigationDestination(for: String.self) { id in
                    ChatScreen(sessionId: id)
                }
        }
        .sheet(isPresented: $showNew) {
            NewSessionSheet { session in
                showNew = false
                path = [session.id]
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsView() }
        }
        // A certificate shared into Helm is finished in Settings.
        .onChange(of: CertInbox.shared.pending != nil, initial: true) { _, has in
            if has && !showNew { showSettings = true }
        }
        .confirmationDialog(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { action in
            switch action {
            case .stop(let s):
                Button("Stop", role: .destructive) { Task { await store.interrupt(s.id) } }
            case .delete(let s):
                Button("Delete", role: .destructive) { Task { await store.delete(s.id) } }
            }
        } message: { action in
            switch action {
            case .stop: Text("The agent stops what it is doing. The chat stays and you can carry on.")
            case .delete: Text(Session.deleteWarning)
            }
        }
        .alert("Rename chat", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { s in
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") { saveRename(s) }
        }
        .alert("That didn\u{2019}t work", isPresented: Binding(
            get: { store.actionError != nil }, set: { if !$0 { store.actionError = nil } }
        ), presenting: store.actionError) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0) }
        // A chat created elsewhere (Mission > Project > New chat here) opens here.
        .onChange(of: HelmRouter.shared.chatRequest, initial: true) { _, id in
            guard let id else { return }
            HelmRouter.shared.chatRequest = nil
            showNew = false
            path = [id]
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await store.refreshHarnesses()
            // Keep polling while a chat is open too. If the list only refreshed
            // after coming back, rows would reorder (the chat just used jumps to
            // the top) a moment after the list reappears, and a tap landing
            // during that move opened the wrong chat.
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
        // Coming back from a chat: settle the order now, during the pop
        // animation, before the list can be tapped.
        .onChange(of: path.isEmpty) { _, isEmpty in
            if isEmpty { Task { await store.refresh() } }
        }
    }

    private var isFirstLoad: Bool {
        store.sessions.isEmpty && store.listError == nil && store.lastSync == nil
    }

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private func regroup() {
        let q = search
        let filtered = store.sessions.filter { s in
            (category.isEmpty || s.categoryName == category)
                && (q.isEmpty || s.displayTitle.lowercased().contains(q) || s.cwd.lowercased().contains(q)
                    || s.categoryName.lowercased().contains(q))
        }
        let next = SessionGroup.build(filtered.filter { !$0.isPutAway })
        if next != groups { groups = next }
        let away = filtered.filter(\.isPutAway).sorted { $0.updated > $1.updated }
        if away != archived { archived = away }
    }

    private func saveRename(_ s: Session) {
        let t = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != s.title else { return }
        Task {
            do { try await store.rename(s.id, to: t) }
            catch { store.actionError = APIClient.describe(error) }
        }
    }

    private func ask(_ action: PendingAction) {
        Haptics.warning()
        pending = action
    }

    private func duplicate(_ s: Session) {
        guard !duplicating else { return }
        Haptics.tap()
        duplicating = true
        Task {
            defer { duplicating = false }
            if let copy = await store.duplicate(s) { path = [copy.id] }
        }
    }

    // MARK: List

    private var list: some View {
        List {
            if let err = store.listError, !store.sessions.isEmpty {
                OfflineBanner(message: err, lastSync: store.lastSync)
                    .plainRow(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .transition(HelmMotion.appear)
            }
            if !store.sessions.isEmpty {
                CategoryFilterBar(sessions: store.sessions.filter { !$0.isPutAway }, selected: $category)
                    .plainRow(EdgeInsets())
            }
            if isFirstLoad {
                ForEach(0..<6, id: \.self) { _ in
                    SkeletonRow()
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(HelmColor.line)
                }
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.sessions) { row($0) }
                } header: {
                    HelmSectionHeader(title: group.title, trailing: "\(group.sessions.count)")
                }
            }
            if !archived.isEmpty {
                Section {
                    archivedToggle
                    if showArchived || !search.isEmpty {
                        ForEach(archived) { row($0) }
                    }
                }
            }
            // Room for the floating New chat button.
            Color.clear
                .frame(height: 56)
                .plainRow(EdgeInsets())
                .accessibilityHidden(true)
        }
        .listStyle(.plain)
        .helmScreen()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic),
                    prompt: "Search titles and projects")
        .refreshable { await store.refresh() }
        .onChange(of: store.sessions, initial: true) { regroup() }
        .onChange(of: category) { regroup() }
        .onChange(of: query) { regroup() }
        .onChange(of: scenePhase) { if scenePhase == .active { regroup() } }
        .helmAnimation(HelmMotion.smooth, value: groups.map(\.signature) + archived.map(\.id))
        .helmAnimation(HelmMotion.smooth, value: store.listError)
        .overlay { emptyOverlay }
    }

    @ViewBuilder
    private var emptyOverlay: some View {
        if store.sessions.isEmpty {
            if let err = store.listError {
                HelmEmptyState(title: "Can\u{2019}t load your chats", message: err, systemImage: "wifi.exclamationmark") {
                    Button("Retry") { Haptics.tap(); Task { await store.refresh() } }
                        .buttonStyle(HelmPrimaryButtonStyle(fullWidth: false))
                }
            } else if !isFirstLoad {
                HelmEmptyState(title: "No sessions yet",
                               message: "Start one with Claude Code, Codex or any agent on your server or PC.",
                               systemImage: "bubble.left.and.bubble.right") {
                    Button("Start a session") { Haptics.tap(); showNew = true }
                        .buttonStyle(HelmPrimaryButtonStyle(fullWidth: false))
                }
            }
        } else if groups.isEmpty && archived.isEmpty {
            HelmEmptyState(title: "No matching chats",
                           message: search.isEmpty ? "Nothing in \(category) yet." : "Nothing matches \u{201C}\(query)\u{201D}.",
                           systemImage: "magnifyingglass")
        }
    }

    private var archivedToggle: some View {
        let open = showArchived || !search.isEmpty
        return Button {
            Haptics.tap()
            withHelmAnimation(HelmMotion.smooth) { showArchived.toggle() }
        } label: {
            HStack(spacing: HelmSpace.md) {
                Image(systemName: "archivebox").frame(width: 40)
                Text("Archived")
                Spacer()
                Text("\(archived.count)").monospacedDigit().foregroundStyle(HelmColor.muted)
                Image(systemName: "chevron.down")
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .font(HelmFont.subhead)
            .foregroundStyle(HelmColor.textSecondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!search.isEmpty)
        .plainRow(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("archived-toggle")
    }

    // MARK: Row

    private func row(_ s: Session) -> some View {
        Button {
            // Replaces rather than appends, so a double tap cannot open two screens.
            path = [s.id]
        } label: {
            SessionRow(session: s)
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("chat-\(s.id)")
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(HelmColor.line)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 52 }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            // The first one is what a full swipe does.
            if s.state.isLive {
                Button { ask(.stop(s)) } label: { Label("Stop", systemImage: "stop.fill") }
                    .tint(HelmColor.raised)
            }
            if canArchive(s) { archiveButton(s).tint(HelmColor.raised) }
            Button { ask(.delete(s)) } label: { Label("Delete", systemImage: "trash") }
                .tint(HelmColor.danger)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            pinButton(s).tint(HelmColor.raised)
        }
        .contextMenu {
            Button { renameText = s.title; renaming = s } label: { Label("Rename", systemImage: "pencil") }
            pinButton(s)
            Button { duplicate(s) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
            if s.state.isLive {
                Button { ask(.stop(s)) } label: { Label("Stop", systemImage: "stop") }
            }
            if canArchive(s) { archiveButton(s) }
            Divider()
            Button { UIPasteboard.general.string = s.tmuxAttachCommand; Haptics.success() } label: {
                Label("Copy tmux attach", systemImage: "terminal")
            }
            Button {
                Haptics.tap()
                category = s.categoryName
            } label: {
                Label("Show \(s.categoryName)", systemImage: ChatCategory.symbol(s.categoryName))
            }
            Divider()
            Button(role: .destructive) { ask(.delete(s)) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func pinButton(_ s: Session) -> some View {
        Button {
            Haptics.tap()
            Task { await store.setPinned(s.id, !s.pinned) }
        } label: {
            Label(s.pinned ? "Unpin" : "Pin", systemImage: s.pinned ? "pin.slash" : "pin")
        }
    }

    /// A chat that never got past starting has nothing to stop, so it can be put away too.
    private func canArchive(_ s: Session) -> Bool { !s.state.isLive || s.state == .starting }

    private func archiveButton(_ s: Session) -> some View {
        Button {
            Haptics.tap()
            Task { await store.setArchived(s.id, !s.archived) }
        } label: {
            Label(s.archived ? "Unarchive" : "Archive", systemImage: s.archived ? "tray.and.arrow.up" : "archivebox")
        }
    }

    @ViewBuilder private var newChatButton: some View {
        // The empty state has its own button, and the keyboard needs the room.
        if !store.sessions.isEmpty && !TabShell.shared.keyboardUp {
            Button {
                Haptics.tap()
                showNew = true
            } label: {
                Label("New chat", systemImage: "plus")
            }
            .buttonStyle(HelmPrimaryButtonStyle(fullWidth: false))
            .padding(.trailing, HelmSpace.lg)
            .padding(.bottom, HelmSpace.md)
            .transition(HelmMotion.pop)
            .accessibilityIdentifier("new-chat")
        }
    }
}

private extension View {
    /// A list row with no separator or background of its own.
    func plainRow(_ insets: EdgeInsets) -> some View {
        listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(insets)
    }
}

private extension Session {
    /// Archived and quiet. A chat that is working is always shown.
    var isPutAway: Bool { archived && !state.isLive }
}

private struct OfflineBanner: View {
    let message: String
    let lastSync: Date?

    var body: some View {
        HStack(alignment: .top, spacing: HelmSpace.sm) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(HelmColor.warning)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(message).font(HelmFont.subhead).foregroundStyle(HelmColor.textPrimary)
                Text(lastSync.map { "Showing chats from \($0.formatted(.relative(presentation: .named)))" } ?? "Showing saved chats")
                    .font(HelmFont.caption).foregroundStyle(HelmColor.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(HelmSpace.md)
        .helmCard(radius: HelmRadius.chip, fill: HelmColor.warning.opacity(0.08), stroke: HelmColor.warning.opacity(0.25))
        .accessibilityElement(children: .combine)
    }
}

/// Running, Pinned, Today, Earlier. A chat is in the first one that fits.
struct SessionGroup: Identifiable, Equatable {
    let title: String
    let sessions: [Session]
    var id: String { title }
    /// Changes when membership or order changes (drives list animation).
    var signature: String { title + ":" + sessions.map(\.id).joined(separator: ",") }

    static func build(_ sessions: [Session], now: Date = Date()) -> [SessionGroup] {
        let today = Calendar.current.startOfDay(for: now)
        var running: [Session] = [], pinned: [Session] = [], recent: [Session] = [], earlier: [Session] = []
        for s in sessions.sorted(by: { $0.updated > $1.updated }) {
            if s.state.isLive { running.append(s) }
            else if s.pinned { pinned.append(s) }
            else if s.updatedDate >= today { recent.append(s) }
            else { earlier.append(s) }
        }
        // Several agents at work would swap places on every step.
        running.sort { $0.created > $1.created }
        return [("Running", running), ("Pinned", pinned), ("Today", recent), ("Earlier", earlier)]
            .filter { !$0.1.isEmpty }
            .map { SessionGroup(title: $0.0, sessions: $0.1) }
    }
}

/// All + each category present, with counts. Horizontal, scrolls.
private struct CategoryFilterBar: View {
    let sessions: [Session]
    @Binding var selected: String

    var body: some View {
        let counts = Dictionary(grouping: sessions, by: \.categoryName).mapValues(\.count)
        let names = Set(counts.keys).union(selected.isEmpty ? [String]() : [selected])
            .sorted { (counts[$0] ?? 0, $1) > (counts[$1] ?? 0, $0) }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: HelmSpace.sm) {
                chip(title: "All", count: sessions.count, symbol: "tray.full", value: "")
                ForEach(names, id: \.self) { name in
                    chip(title: name, count: counts[name] ?? 0, symbol: ChatCategory.symbol(name), value: name)
                }
            }
            .padding(.horizontal, HelmSpace.lg)
        }
    }

    private func chip(title: String, count: Int, symbol: String, value: String) -> some View {
        let on = selected == value
        return Button {
            Haptics.selection()
            withHelmAnimation(HelmMotion.snappy) { selected = value }
        } label: {
            HStack(spacing: HelmSpace.xs) {
                Image(systemName: symbol)
                Text(title).lineLimit(1)
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.muted)
            }
            .font(HelmFont.subhead)
            .foregroundStyle(on ? HelmColor.lime : HelmColor.textSecondary)
            .padding(.horizontal, HelmSpace.md)
            .padding(.vertical, HelmSpace.sm)
            .background(Capsule().fill(on ? HelmColor.raised : .clear))
            .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
