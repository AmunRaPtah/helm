import SwiftUI

/// The Mission tab: what needs you, where the R&D is moving or drifting, and the
/// ways into R&D, Opportunities, Jobs and the graph.
/// Built on the box every 15 minutes by helm-mission-build; pull to rebuild now.
struct MissionView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var mission = MissionStore.shared
    @State private var nav = MissionNav()
    @State private var expanded: Set<MissionPriority> = [.high]

    var body: some View {
        NavigationStack(path: $nav.path) {
            home
                .helmTabRoot(HelmTab.mission)
                .navigationTitle("Mission")
                .navigationBarTitleDisplayMode(.large)
                .navigationDestination(for: MissionRoute.self) { route in
                    MissionDestination(route: route)
                        .helmPushed()
                }
        }
        .environment(nav)
        .sheet(item: $nav.newChat) { target in
            NewSessionSheet(initialCwd: target.path) { session in
                nav.newChat = nil
                // Let the sheet go before switching tabs, then land in the chat like the Chats list does.
                Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    HelmRouter.shared.openChat(session.id)
                }
            }
        }
        .sheet(item: $nav.detail) { item in
            AttentionSheet(item: item).environment(nav)
        }
    }

    private var home: some View {
        List {
            MissionHeaderSection(mission: mission)
            if let s = mission.summary {
                MissionTilesSection(summary: s, graph: mission.graph)
                MissionNotebookSection()
                attention(s)
                MissionOffTrackSection(tracks: mission.data?.tracks ?? [])
                MissionMoreSection(held: s.heldCount, papers: mission.data?.papers.count,
                                   dossiers: mission.data?.dossiers.count)
            } else if let e = mission.error {
                HelmLoadFailed(message: e, retry: { await mission.refreshSummary(store.api) })
                    .missionPlainRow()
            } else {
                MissionLoadingRows()
            }
        }
        .helmScreen()
        .refreshable {
            // Show the newest finished build at once; the rebuild runs on and the header tracks it.
            await mission.refreshSummary(store.api)
            let api = store.api
            Task { await mission.rebuild(api) }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await mission.refreshSummary(store.api)
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        .task {
            await mission.ensureFull(store.api)
            if mission.graph == nil { await mission.loadGraph(store.api) }
        }
        .overlay(alignment: .bottom) { undoToast }
        .helmAnimation(HelmMotion.smooth, value: mission.summary?.attention.map(\.id) ?? [])
        .helmAnimation(HelmMotion.snappy, value: mission.undo)
    }

    @ViewBuilder private func attention(_ s: MissionSummary) -> some View {
        if s.attention.isEmpty {
            Section {
                Label {
                    Text("Nothing needs you right now.").foregroundStyle(HelmColor.textSecondary)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(HelmColor.success)
                }
                .font(HelmFont.subhead)
                .frame(minHeight: 44)
                .helmRow()
            } header: {
                HelmSectionHeader(title: "Needs you", trailing: "All clear")
            }
        }
        ForEach(MissionPriority.allCases) { p in
            let rows = s.attention.filter { $0.priority == p }
            if !rows.isEmpty {
                AttentionSection(priority: p, items: rows, isFirst: p == firstPriority(s),
                                 expanded: expandedBinding(p))
            }
        }
        if s.attentionHidden > 0 {
            HiddenFooter(count: s.attentionHidden) {
                Task { await mission.restoreAll(api: store.api) }
            }
        }
    }

    private func firstPriority(_ s: MissionSummary) -> MissionPriority? {
        MissionPriority.allCases.first { p in s.attention.contains { $0.priority == p } }
    }

    private func expandedBinding(_ p: MissionPriority) -> Binding<Bool> {
        Binding(get: { expanded.contains(p) },
                set: { on in if on { expanded.insert(p) } else { expanded.remove(p) } })
    }

    @ViewBuilder private var undoToast: some View {
        if let u = mission.undo {
            UndoToast(label: u.label, title: u.item.title) {
                Task { await mission.undoLast(api: store.api) }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.bottom, HelmSpace.md)
            .transition(HelmMotion.appear)
        }
    }
}

/// Resolves a MissionRoute to its screen.
private struct MissionDestination: View {
    let route: MissionRoute

    var body: some View {
        switch route {
        case .projects: MissionTracksView()
        case .project(let id): MissionTrackDetailView(trackId: id)
        case .oppsBoard: MissionOppsBoardView()
        case .jobsBoard: MissionJobsView()
        case .ladder: MissionLadderView()
        case .graph(let focus): MissionGraphView(focus: focus)
        case .opportunities(let f): MissionOppsView(initial: f)
        case .opp(let id): MissionOppDetailView(oppId: id)
        case .research: MissionResearchView()
        case .held: MissionHeldView()
        case .folder(let path): FileBrowserView(path: path)
        case .notebook: NotebookHomeView()
        case .book(let id): NotebookView(bookId: id)
        case .note(let target): NoteView(target: target)
        case .source(let id, let seq): NotebookSourceView(sourceId: id, seq: seq)
        case .notebookTrash: NotebookTrashView()
        }
    }
}

// MARK: - Header

private struct MissionHeaderSection: View {
    @Environment(AppStore.self) private var store
    let mission: MissionStore

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                freshness
                if let e = mission.error, mission.summary != nil {
                    HelmErrorCard(message: e, retry: { await mission.refreshSummary(store.api) })
                }
                ForEach(buildErrors, id: \.self) { e in
                    Label {
                        Text(e).foregroundStyle(HelmColor.textSecondary).lineLimit(3)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(HelmColor.warning)
                    }
                    .labelStyle(TightLabelStyle())
                    .font(HelmFont.caption)
                }
            }
            .missionPlainRow()
        }
        .listSectionSpacing(HelmSpace.sm)
    }

    private var buildErrors: [String] {
        guard let s = mission.summary else { return [] }
        return s.errors.keys.sorted().map { "\($0): \(s.errors[$0] ?? "")" }
    }

    private var busy: Bool { mission.rebuilding || (mission.summary?.building ?? false) }

    private var freshness: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            HStack(spacing: HelmSpace.sm) {
                if busy { ProgressView().controlSize(.small).tint(HelmColor.lime) }
                Text(freshText(ctx.date))
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.textSecondary)
                Spacer()
                if isStale(ctx.date) && !busy {
                    HelmTag(text: "Stale", tint: HelmColor.warning)
                }
            }
        }
    }

    private func isStale(_ now: Date) -> Bool { mission.summary?.isStale(now: now) ?? false }

    private func freshText(_ now: Date) -> String {
        if busy { return "Rebuilding on the box\u{2026}" }
        guard let d = mission.summary?.generatedDate else {
            return mission.error == nil ? "Loading\u{2026}" : "No data yet"
        }
        let secs = max(0, Int(now.timeIntervalSince(d)))
        if secs < 60 { return "Updated just now" }
        return "Updated \(Fmt.duration(secs)) ago"
    }
}
