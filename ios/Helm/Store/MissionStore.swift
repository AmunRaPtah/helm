import Foundation
import Observation

/// Mission's state: the plan (the Today page), the summary (tab badge and tallies),
/// the full payload (tracks, applications, held to-dos, papers) and the graph, all
/// cached on disk so the tab opens instantly offline.
@MainActor @Observable
final class MissionStore {
    static let shared = MissionStore()

    /// A dismissal or snooze that can still be taken back from the toast.
    struct Undo: Identifiable, Equatable {
        let id = UUID()
        let item: AttentionItem
        let label: String
    }

    /// An answer that has gone out, while the toast still offers its chat.
    struct Sent: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let session: Session
    }

    private(set) var summary: MissionSummary?
    private(set) var plan: MissionPlan?
    /// The plan's last failure (home screen).
    private(set) var planError: String?
    private(set) var data: MissionData?
    /// The summary's last failure (home screen).
    private(set) var error: String?
    /// The full payload's last failure (every pushed screen). Kept apart from `error`
    /// because the summary poll clears that one every 30 seconds.
    private(set) var fullError: String?
    private(set) var lastSync: Date?
    private(set) var rebuilding = false
    private(set) var loadingFull = false
    private(set) var graph: MissionGraph?
    private(set) var graphError: String?
    var undo: Undo?
    var sent: Sent?
    /// Rows and tracks ("t:" and the track id) with a hand-off on its way to the box.
    private(set) var sending: Set<String> = []

    @ObservationIgnored private var undoTimer: Task<Void, Never>?
    @ObservationIgnored private var sentTimer: Task<Void, Never>?
    /// Goes up with every change made here, so a plan fetched before it is not shown after it.
    @ObservationIgnored private var planEdits = 0
    @ObservationIgnored private var fullFetched: Date?

    /// Goes up when the server changes, so late answers from the old one are dropped.
    @ObservationIgnored private var era = 0

    private init() {
        if let j = DiskCache.loadMission() { data = MissionData(json: j) }
        if let j = DiskCache.loadMissionSummary() { summary = MissionSummary(json: j) }
        else { summary = data?.summary }
        if let j = DiskCache.loadMissionGraph() { graph = MissionGraph(json: j) }
        if let j = DiskCache.loadMissionPlan() { plan = MissionPlan(json: j) }
    }

    /// The tab badge: due today or overdue plus decisions, or the urgent count from an older box.
    var badge: Int { summary?.planBadge ?? summary?.urgent ?? 0 }

    /// Polls the summary while the app is active so the tab badge stays current.
    func run(api: APIClient) async {
        while !Task.isCancelled {
            await refreshSummary(api)
            try? await Task.sleep(nanoseconds: 60_000_000_000)
        }
    }

    func refreshSummary(_ api: APIClient) async {
        let mine = era
        do {
            let j = try await api.missionSummary()
            guard mine == era else { return }
            summary = MissionSummary(json: j)
            DiskCache.saveMissionSummary(j)
            error = nil
            lastSync = Date()
        } catch is CancellationError {
        } catch {
            if mine == era { self.error = APIClient.describe(error) }
        }
    }

    func refreshPlan(_ api: APIClient) async {
        let mine = era, edits = planEdits
        do {
            let j = try await api.missionPlan()
            // A row dismissed while this was on its way would come back for a moment.
            guard mine == era, edits == planEdits else { return }
            plan = MissionPlan(json: j)
            DiskCache.saveMissionPlan(j)
            planError = nil
            lastSync = Date()
        } catch is CancellationError {
        } catch {
            if mine == era { planError = APIClient.describe(error) }
        }
    }

    /// The home screen: the plan, and the summary for the badge and the tallies.
    func refreshHome(_ api: APIClient) async {
        await refreshPlan(api)
        await refreshSummary(api)
    }

    /// Fetches the full payload unless it was fetched in the last couple of minutes
    /// (sub-screens call this on appear, so going back and forth stays cheap).
    func ensureFull(_ api: APIClient, maxAge: TimeInterval = 120) async {
        if data != nil, let t = fullFetched, Date().timeIntervalSince(t) < maxAge { return }
        await loadFull(api)
    }

    func loadFull(_ api: APIClient) async {
        guard !loadingFull else { return }
        loadingFull = true
        let mine = era
        defer { if mine == era { loadingFull = false } }
        do {
            let j = try await api.mission()
            guard mine == era else { return }
            let d = MissionData(json: j)
            data = d
            fullFetched = Date()
            summary = d.summary
            DiskCache.saveMission(j)
            error = nil
            fullError = nil
            lastSync = Date()
        } catch is CancellationError {
        } catch {
            if mine == era { fullError = APIClient.describe(error) }
        }
    }

    /// Pull-to-refresh: asks the box to rebuild, then polls the summary every 4 s
    /// until a new build lands (or ~90 s pass), then reloads the full payload.
    func rebuild(_ api: APIClient) async {
        guard !rebuilding else { return }
        rebuilding = true
        defer { rebuilding = false }
        let before = summary?.generated ?? 0
        let mine = era
        do {
            let r = try await api.missionRefresh()
            if r["ok"]?.bool == false {
                HelmToast.error(r["error"]?.string ?? "The box couldn't start a rebuild.")
                return
            }
        } catch is CancellationError {
            return
        } catch {
            HelmToast.error("Couldn't start a rebuild: \(APIClient.describe(error))")
            await refreshSummary(api)
            return
        }
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard mine == era else { return }
            await refreshSummary(api)
            if let s = summary, s.generated != before, !s.building { break }
        }
        guard mine == era else { return }
        await refreshPlan(api)
        if data != nil { await loadFull(api) }
    }

    // MARK: Needs you

    func dismiss(_ item: AttentionItem, api: APIClient) async {
        await act(item, action: "dismiss", days: nil, label: "Done", api: api)
    }

    func snooze(_ item: AttentionItem, days: Int, api: APIClient) async {
        let label = days == 1 ? "Snoozed until tomorrow" : "Snoozed for \(days) days"
        await act(item, action: "snooze", days: days, label: label, api: api)
    }

    /// Moves a held to-do onto the list, overruling the check. Stays there until unkept.
    func keep(_ item: AttentionItem, api: APIClient) async {
        let at = data?.held.firstIndex { $0.id == item.id }
        data?.held.removeAll { $0.id == item.id }
        let mine = era
        do {
            try await api.missionAttention(item.id, action: "keep")
            guard mine == era else { return }
            Haptics.success()
            HelmToast.success("Moved to your list")
            await loadFull(api)
            await refreshPlan(api)
        } catch {
            guard mine == era else { return }
            // Only this row: others may have changed meanwhile.
            if let at, var d = data, !d.held.contains(where: { $0.id == item.id }) {
                d.held.insert(item, at: min(at, d.held.count))
                data = d
            }
            HelmToast.error("Couldn't keep \u{201C}\(item.title)\u{201D}: \(APIClient.describe(error))")
        }
    }

    /// Hands a kept to-do back to the check.
    func unkeep(_ item: AttentionItem, api: APIClient) async {
        do {
            try await api.missionAttention(item.id, action: "unkeep")
            Haptics.success()
            HelmToast.success("Back to the usual checks")
        } catch {
            HelmToast.error("Couldn't change \u{201C}\(item.title)\u{201D}: \(APIClient.describe(error))")
        }
        await loadFull(api)
        await refreshPlan(api)
    }

    // MARK: Hand to an agent

    /// Hands a to-do to an agent, or finds the chat it already has. Returns the chat to open.
    func handOff(_ item: AttentionItem, api: APIClient) async -> Session? {
        guard !sending.contains(item.id) else { return nil }
        sending.insert(item.id)
        defer { sending.remove(item.id) }
        let mine = era
        do {
            let s = try await api.missionStart(item.id)
            guard mine == era else { return nil }
            Haptics.success()
            planEdits += 1
            plan?.setChat(MissionChat(session: s), on: item.id)
            Task { await self.refreshHome(api) }
            return s
        } catch {
            guard mine == era else { return nil }
            HelmToast.error("Couldn't hand \u{201C}\(item.title)\u{201D} to an agent: \(APIClient.describe(error))")
            await refreshPlan(api)
            return nil
        }
    }

    /// Puts an agent on a track's next step, or finds the chat already doing it.
    func continueTrack(_ track: MissionTrack, api: APIClient) async -> Session? {
        let key = "t:" + track.id
        guard !sending.contains(key) else { return nil }
        sending.insert(key)
        defer { sending.remove(key) }
        let mine = era
        do {
            let s = try await api.missionTrackStart(track.id)
            guard mine == era else { return nil }
            Haptics.success()
            if var d = data, let i = d.tracks.firstIndex(where: { $0.id == track.id }) {
                d.tracks[i].chat = MissionChat(session: s)
                data = d
            }
            Task { await self.refreshPlan(api) }
            return s
        } catch {
            guard mine == era else { return nil }
            HelmToast.error("Couldn't start an agent on \u{201C}\(track.name)\u{201D}: \(APIClient.describe(error))")
            return nil
        }
    }

    /// Answers a decision. The row leaves at once; the toast offers the chat that carries it on.
    func answer(_ item: AttentionItem, text: String, api: APIClient) async {
        let at = summary?.attention.firstIndex { $0.id == item.id }
        let spot = hideLocally(item)
        sending.insert(item.id)
        defer { sending.remove(item.id) }
        let mine = era
        do {
            let s = try await api.missionAnswer(item.id, text: text)
            guard mine == era else { return }
            Haptics.success()
            showSent(Sent(title: item.title, session: s))
            await refreshHome(api)
        } catch {
            guard mine == era else { return }
            putBack(item, at: at, spot: spot)
            HelmToast.error("Couldn't send your answer: \(APIClient.describe(error))")
        }
    }

    // MARK: Graph

    func loadGraph(_ api: APIClient) async {
        let mine = era
        do {
            let j = try await api.missionGraph()
            guard mine == era else { return }
            graph = MissionGraph(json: j)
            DiskCache.saveMissionGraph(j)
            graphError = nil
        } catch is CancellationError {
        } catch {
            if mine == era { graphError = APIClient.describe(error) }
        }
    }

    /// Draws a link between two nodes. True once the box has it.
    @discardableResult
    func connect(_ a: String, _ b: String, note: String? = nil, api: APIClient) async -> Bool {
        await changeGraph("Couldn't connect them", done: "Connected", api: api) {
            try await api.missionLink(a, b, note: note)
        }
    }

    func reject(_ s: MissionGraph.Suggestion, api: APIClient) async {
        await changeGraph("Couldn't hide that suggestion", done: "Won't suggest it again", api: api) {
            try await api.missionLink(s.a, s.b, reject: true)
        }
    }

    func unlink(_ id: String, api: APIClient) async {
        await changeGraph("Couldn't remove the link", done: "Link removed", api: api) {
            try await api.missionUnlink(id)
            return .null
        }
    }

    @discardableResult
    private func changeGraph(_ failure: String, done: String, api: APIClient,
                             _ change: () async throws -> JSONValue) async -> Bool {
        do {
            let r = try await change()
            if r["ok"]?.bool == false {
                HelmToast.error("\(failure): \(r["error"]?.string ?? "the box refused it")")
                return false
            }
        } catch {
            HelmToast.error("\(failure): \(APIClient.describe(error))")
            return false
        }
        Haptics.success()
        HelmToast.success(done)
        await loadGraph(api)
        return true
    }

    private func act(_ item: AttentionItem, action: String, days: Int?, label: String, api: APIClient) async {
        let at = summary?.attention.firstIndex { $0.id == item.id }
        let spot = hideLocally(item)
        let mine = era
        Haptics.success()
        do {
            try await api.missionAttention(item.id, action: action, days: days)
            guard mine == era else { return }
            showUndo(Undo(item: item, label: label))
            await refreshHome(api)  // also re-caches both without the row
        } catch {
            guard mine == era else { return }
            putBack(item, at: at, spot: spot)
            HelmToast.error("Couldn't update \u{201C}\(item.title)\u{201D}: \(APIClient.describe(error))")
        }
    }

    /// Only this row: others may have been dismissed meanwhile.
    private func putBack(_ item: AttentionItem, at: Int?, spot: MissionPlan.Spot?) {
        if var s = summary, !s.attention.contains(where: { $0.id == item.id }) {
            if let at { s.attention.insert(item, at: min(at, s.attention.count)) }
            s.attentionHidden = max(0, s.attentionHidden - 1)
            if item.priority == .high { s.urgent += 1 }
            if let b = s.planBadge, item.countsForBadge { s.planBadge = b + 1 }
            summary = s
        }
        if let spot, var p = plan {
            planEdits += 1
            p.insert(item, at: spot)
            p.hidden = max(0, p.hidden - 1)
            plan = p
        }
    }

    func undoLast(api: APIClient) async {
        guard let u = undo else { return }
        undo = nil
        undoTimer?.cancel()
        do {
            try await api.missionAttention(u.item.id, action: "restore")
        } catch {
            HelmToast.error("Couldn't undo: \(APIClient.describe(error))")
        }
        await refreshHome(api)
    }

    func restoreAll(api: APIClient) async {
        // restore-all needs any well-formed id; the server ignores which.
        let anyId = plan?.allRows.first?.id ?? summary?.attention.first?.id ?? "0000000000"
        do {
            try await api.missionAttention(anyId, action: "restore-all")
            undo = nil
            Haptics.success()
        } catch {
            HelmToast.error("Couldn't restore: \(APIClient.describe(error))")
        }
        await refreshHome(api)
    }

    /// Takes a row off the summary and the plan before the box has agreed. Returns
    /// where it sat in the plan.
    @discardableResult
    private func hideLocally(_ item: AttentionItem) -> MissionPlan.Spot? {
        if var s = summary {
            s.attention.removeAll { $0.id == item.id }
            s.attentionHidden += 1
            if item.priority == .high { s.urgent = max(0, s.urgent - 1) }
            if let b = s.planBadge, item.countsForBadge { s.planBadge = max(0, b - 1) }
            summary = s
        }
        guard var p = plan, let spot = p.remove(item.id) else { return nil }
        planEdits += 1
        p.hidden += 1
        plan = p
        return spot
    }

    private func showSent(_ s: Sent) {
        undo = nil
        undoTimer?.cancel()
        sent = s
        sentTimer?.cancel()
        sentTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.sent?.id == s.id { self?.sent = nil }
        }
    }

    private func showUndo(_ u: Undo) {
        sent = nil
        undo = u
        undoTimer?.cancel()
        undoTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.undo?.id == u.id { self?.undo = nil }
        }
    }

    /// Server changed: drop everything from the old one.
    func reset() {
        era += 1
        loadingFull = false
        summary = nil
        plan = nil
        planError = nil
        data = nil
        error = nil
        sent = nil
        sending = []
        planEdits += 1
        fullError = nil
        graph = nil
        graphError = nil
        undo = nil
        lastSync = nil
        fullFetched = nil
    }
}
