import SwiftUI

/// The Mission tab. It opens on Today: what to do, what to decide, what agents are
/// doing and the weeks ahead, then the ways into R&D, Opportunities, Jobs, the graph
/// and the Notebook. Built on the box every 15 minutes by helm-mission-build; pull to
/// rebuild now.
struct MissionView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var mission = MissionStore.shared
    @State private var nav = MissionNav()
    @State private var query = ""
    @State private var hits: [MissionHit]?
    @State private var searchError: String?
    @State private var pending: HelmConfirm?

    private var words: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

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
            Group {
                // A decision still on the list is answered; a held one is only read.
                if item.isDecision && item.verdict == nil {
                    DecisionSheet(item: item)
                } else {
                    AttentionSheet(item: item)
                }
            }
            .environment(nav)
        }
    }

    private var home: some View {
        List {
            if !words.isEmpty {
                MissionSearchRows(hits: hits, error: searchError)
            } else {
                if let p = mission.plan {
                    today(p)
                    ahead(p)
                } else if let e = mission.planError {
                    HelmLoadFailed(message: e, retry: { await mission.refreshHome(store.api) })
                        .missionPlainRow()
                } else {
                    MissionLoadingRows()
                }
                browse
            }
        }
        .helmScreen()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Mission")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        .helmConfirm($pending)
        .refreshable {
            // Show the newest finished build at once; the rebuild runs on and the header tracks it.
            await mission.refreshHome(store.api)
            let api = store.api
            Task { await mission.rebuild(api) }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await mission.refreshHome(store.api)
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        .task {
            await mission.ensureFull(store.api)
            if mission.graph == nil { await mission.loadGraph(store.api) }
        }
        // Waits for a pause in typing; a newer search cancels the one on its way.
        .task(id: words) {
            hits = nil
            searchError = nil
            guard !words.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                hits = try await store.api.missionSearch(words)
            } catch is CancellationError {
            } catch {
                searchError = APIClient.describe(error)
            }
        }
        .overlay(alignment: .bottom) { toast }
        .helmAnimation(HelmMotion.smooth, value: mission.plan?.allRows.map(\.id) ?? [])
        .helmAnimation(HelmMotion.snappy, value: mission.undo)
        .helmAnimation(HelmMotion.snappy, value: mission.sent)
    }

    // MARK: Today

    @ViewBuilder private func today(_ p: MissionPlan) -> some View {
        MissionTodayHeader(mission: mission, plan: p)
        MissionFocusSection(items: p.focus)
        MissionDecisionsSection(items: p.decisions)
        MissionAgentsSection(agents: p.agents)
        MissionWeekSection(items: p.week)
        MissionLaterSection(later: p.later.count, held: p.held)
        if p.hidden > 0 {
            HiddenFooter(count: p.hidden) {
                Task { await mission.restoreAll(api: store.api) }
            }
        }
    }

    @ViewBuilder private func ahead(_ p: MissionPlan) -> some View {
        MissionAgendaSection(plan: p)
        MissionMovedSection(groups: p.movedGroups)
        MissionPaceSection(opps: p.opps, jobs: p.jobs)
    }

    @ViewBuilder private var browse: some View {
        MissionOffTrackSection(tracks: mission.data?.tracks ?? [])
        MissionBrowseSection(summary: mission.summary, graph: mission.graph,
                             papers: mission.data?.papers.count, dossiers: mission.data?.dossiers.count)
        MissionNotebookSection()
    }

    @ViewBuilder private var toast: some View {
        if let s = mission.sent {
            UndoToast(label: "Answer sent", title: s.title, button: "Open chat", identifier: "mission-answer-chat") {
                mission.sent = nil
                store.upsert(s.session)
                HelmRouter.shared.openChat(s.session.id)
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.bottom, HelmSpace.md)
            .transition(HelmMotion.appear)
        } else if let u = mission.undo {
            UndoToast(label: u.label, title: u.item.title) {
                Task { await mission.undoLast(api: store.api) }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.bottom, HelmSpace.md)
            .transition(HelmMotion.appear)
        }
    }

    // MARK: Calendar

    private var menu: some View {
        Menu {
            Button { calendar { subscribe($0) } } label: {
                Label("Subscribe in Calendar", systemImage: "calendar.badge.plus")
            }
            Button { calendar { MissionNav.copy($0.url) } } label: {
                Label("Copy calendar address", systemImage: "doc.on.doc")
            }
            Button(role: .destructive) {
                pending = HelmConfirm(title: "Make a new calendar address?",
                                      message: "The old address stops working. Calendars that use it need the new one.",
                                      button: "Replace address") { await resetCalendar() }
            } label: {
                Label("New calendar address", systemImage: "arrow.triangle.2.circlepath")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Calendar")
        .accessibilityIdentifier("mission-menu")
    }

    /// Asks the box for the feed's address, then does something with it.
    @MainActor private func calendar(_ then: @escaping @MainActor (MissionCalendar) -> Void) {
        Haptics.tap()
        let api = store.api
        Task { @MainActor in
            do {
                then(try await api.missionCalendar())
            } catch {
                HelmToast.error("Couldn't get the calendar address: \(APIClient.describe(error))")
            }
        }
    }

    /// The Calendar app takes it from here and asks before it subscribes.
    @MainActor private func subscribe(_ c: MissionCalendar) {
        guard let url = URL(string: c.webcal) else {
            HelmToast.error("The calendar address is not valid.")
            return
        }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    @MainActor private func resetCalendar() async {
        do {
            let c = try await store.api.missionCalendarReset()
            UIPasteboard.general.string = c.url
            HelmToast.success("New address copied")
        } catch {
            HelmToast.error("Couldn't make a new address: \(APIClient.describe(error))")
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
        case .later: MissionLaterView()
        case .folder(let path): FileBrowserView(path: path)
        case .notebook: NotebookHomeView()
        case .book(let id): NotebookView(bookId: id)
        case .note(let target): NoteView(target: target)
        case .source(let id, let seq): NotebookSourceView(sourceId: id, seq: seq)
        case .notebookTrash: NotebookTrashView()
        }
    }
}
