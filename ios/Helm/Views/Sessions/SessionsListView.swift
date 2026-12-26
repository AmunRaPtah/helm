import SwiftUI

struct SessionsListView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    @State private var path: [String] = []
    @State private var showNew = false
    @State private var showSettings = false
    @State private var pendingDelete: Session?
    @State private var query = ""
    /// Selected category filter; empty means all.
    @AppStorage("helm.chats.category") private var category = ""
    /// Grouped, filtered rows. Rebuilt only when the sessions, filter or
    /// search change, not on every render (the list polls every 4 s).
    @State private var groups: [SessionGroup] = []

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle("Chats")
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { Haptics.tap(); showSettings = true } label: { Image(systemName: "gearshape") }
                            .tint(HelmColor.textSecondary)
                            .accessibilityLabel("Settings")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { Haptics.tap(); showNew = true } label: { Image(systemName: "square.and.pencil") }
                            .accessibilityLabel("New chat")
                    }
                }
                .safeAreaInset(edge: .bottom) { newChatButton }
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
        .confirmationDialog("Delete this chat?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingDelete) { s in
            Button("Delete", role: .destructive) { Task { await store.delete(s.id) } }
        } message: { _ in
            Text("Kills the tmux session on the server. Files on the box are kept.")
        }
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

    private func regroup() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = store.sessions.filter { s in
            (category.isEmpty || s.categoryName == category)
                && (q.isEmpty || s.displayTitle.lowercased().contains(q) || s.cwd.lowercased().contains(q)
                    || s.categoryName.lowercased().contains(q))
        }
        let next = SessionGroup.build(filtered)
        if next.map(\.signature) != groups.map(\.signature) || next.map(\.sessions) != groups.map(\.sessions) {
            groups = next
        }
    }

    @ViewBuilder
    private var list: some View {
        List {
            if let err = store.listError {
                OfflineBanner(message: err, lastSync: store.lastSync)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .transition(HelmMotion.appear)
            }
            if !store.sessions.isEmpty {
                CategoryFilterBar(sessions: store.sessions, selected: $category)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
            }
            if isFirstLoad {
                ForEach(0..<5, id: \.self) { _ in
                    SkeletonRow()
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(HelmColor.line)
                }
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.sessions) { s in row(s) }
                } header: {
                    HelmSectionHeader(title: group.title, trailing: "\(group.sessions.count)")
                }
            }
            // Room for the floating New chat button.
            Color.clear
                .frame(height: 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .helmScreen()
        .searchable(text: $query, prompt: "Search titles and projects")
        .refreshable { await store.refresh() }
        .onChange(of: store.sessions, initial: true) { regroup() }
        .onChange(of: category) { regroup() }
        .onChange(of: query) { regroup() }
        .onChange(of: scenePhase) { if scenePhase == .active { regroup() } }
        .helmAnimation(HelmMotion.smooth, value: groups.map(\.signature))
        .helmAnimation(HelmMotion.smooth, value: store.listError)
        .overlay { emptyOverlay(hasResults: !groups.isEmpty) }
    }

    @ViewBuilder
    private func emptyOverlay(hasResults: Bool) -> some View {
        if store.sessions.isEmpty && store.listError == nil && !isFirstLoad {
            HelmEmptyState(title: "No chats yet",
                           message: "Start a session with Claude Code, Codex or any harness on your box.")
        } else if !store.sessions.isEmpty && !hasResults {
            HelmEmptyState(title: "No matching chats",
                           message: query.isEmpty ? "Nothing in \(category) yet." : "Nothing matches \u{201C}\(query)\u{201D}.")
        }
    }

    private func row(_ s: Session) -> some View {
        NavigationLink(value: s.id) {
            SessionRow(session: s)
        }
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(HelmColor.line)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 52 }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) { pendingDelete = s } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(HelmColor.danger)
        }
        .contextMenu {
            Button { UIPasteboard.general.string = s.tmuxAttachCommand } label: {
                Label("Copy tmux attach", systemImage: "terminal")
            }
            Button {
                Haptics.tap()
                category = s.categoryName
            } label: {
                Label("Show \(s.categoryName)", systemImage: ChatCategory.symbol(s.categoryName))
            }
            Button(role: .destructive) { pendingDelete = s } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var newChatButton: some View {
        Button {
            Haptics.tap()
            showNew = true
        } label: {
            Label("New chat", systemImage: "plus")
        }
        .buttonStyle(HelmPrimaryButtonStyle())
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, HelmSpace.sm)
        .background {
            LinearGradient(colors: [HelmColor.bg.opacity(0), HelmColor.bg.opacity(0.92)],
                           startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}

private struct OfflineBanner: View {
    let message: String
    let lastSync: Date?

    var body: some View {
        HStack(alignment: .top, spacing: HelmSpace.sm) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(HelmColor.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text(message).font(.footnote.weight(.medium)).foregroundStyle(HelmColor.textPrimary)
                if let lastSync {
                    Text("Showing cached chats from \(lastSync.formatted(.relative(presentation: .named)))")
                        .font(HelmFont.mono(.caption2)).foregroundStyle(HelmColor.textSecondary)
                } else {
                    Text("Showing cached chats").font(HelmFont.mono(.caption2)).foregroundStyle(HelmColor.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(HelmSpace.md)
        .helmCard(radius: HelmRadius.chip, fill: HelmColor.warning.opacity(0.08), stroke: HelmColor.warning.opacity(0.25))
    }
}

/// Chats bucketed by last activity: Today, Yesterday, Previous 7 days,
/// Earlier this month, then one group per month.
struct SessionGroup: Identifiable {
    let title: String
    let sessions: [Session]
    var id: String { title }
    /// Changes when membership or order changes (drives list animation).
    var signature: String { title + ":" + sessions.map(\.id).joined(separator: ",") }

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("LLLL")
        return f
    }()

    private static let monthYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("LLLL yyyy")
        return f
    }()

    static func build(_ sessions: [Session], now: Date = Date()) -> [SessionGroup] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let yesterday = cal.date(byAdding: .day, value: -1, to: today) ?? today
        let week = cal.date(byAdding: .day, value: -7, to: today) ?? today
        let month = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? today
        var order: [String] = []
        var buckets: [String: [Session]] = [:]
        for s in sessions.sorted(by: { $0.updated > $1.updated }) {
            let d = s.updatedDate
            let key: String
            if d >= today {
                key = "Today"
            } else if d >= yesterday {
                key = "Yesterday"
            } else if d >= week {
                key = "Previous 7 days"
            } else if d >= month {
                key = "Earlier this month"
            } else if cal.isDate(d, equalTo: now, toGranularity: .year) {
                key = monthFormatter.string(from: d)
            } else {
                key = monthYearFormatter.string(from: d)
            }
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(s)
        }
        return order.map { SessionGroup(title: $0, sessions: buckets[$0] ?? []) }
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
            HStack(spacing: 6) {
                chip(title: "All", count: sessions.count, tint: HelmColor.lime, symbol: "tray.full", value: "")
                ForEach(names, id: \.self) { name in
                    chip(title: name, count: counts[name] ?? 0, tint: ChatCategory.color(name),
                         symbol: ChatCategory.symbol(name), value: name)
                }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.vertical, 2)
        }
    }

    private func chip(title: String, count: Int, tint: Color, symbol: String, value: String) -> some View {
        let on = selected == value
        return Button {
            Haptics.tap()
            withHelmAnimation(HelmMotion.snappy) { selected = value }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(.caption2, weight: .semibold))
                Text(title).font(.system(.caption, weight: .semibold)).lineLimit(1)
                Text("\(count)")
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(on ? tint.opacity(0.9) : HelmColor.muted)
            }
            .foregroundStyle(on ? tint : HelmColor.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(on ? tint.opacity(0.16) : HelmColor.fill))
            .overlay(Capsule().strokeBorder(on ? tint.opacity(0.45) : HelmColor.line, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
