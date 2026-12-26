import Foundation
import Observation

/// The Mission dashboard's state: the summary (home screen and tab badge) and
/// the full payload (projects, opportunities, research), both cached on disk so
/// the tab opens instantly offline.
@MainActor @Observable
final class MissionStore {
    static let shared = MissionStore()

    /// A dismissal or snooze that can still be taken back from the toast.
    struct Undo: Identifiable, Equatable {
        let id = UUID()
        let item: AttentionItem
        let label: String
    }

    private(set) var summary: MissionSummary?
    private(set) var data: MissionData?
    /// The summary's last failure (home screen).
    private(set) var error: String?
    /// The full payload's last failure (every pushed screen). Kept apart from `error`
    /// because the summary poll clears that one every 30 seconds.
    private(set) var fullError: String?
    private(set) var lastSync: Date?
    private(set) var rebuilding = false
    private(set) var loadingFull = false
    var undo: Undo?

    @ObservationIgnored private var undoTimer: Task<Void, Never>?
    @ObservationIgnored private var fullFetched: Date?

    private init() {
        if let j = DiskCache.loadMission() { data = MissionData(json: j) }
        if let j = DiskCache.loadMissionSummary() { summary = MissionSummary(json: j) }
        else { summary = data?.summary }
    }

    var urgent: Int { summary?.urgent ?? 0 }

    /// Polls the summary while the app is active so the tab badge stays current.
    func run(api: APIClient) async {
        while !Task.isCancelled {
            await refreshSummary(api)
            try? await Task.sleep(nanoseconds: 60_000_000_000)
        }
    }

    func refreshSummary(_ api: APIClient) async {
        do {
            let j = try await api.missionSummary()
            summary = MissionSummary(json: j)
            DiskCache.saveMissionSummary(j)
            error = nil
            lastSync = Date()
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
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
        defer { loadingFull = false }
        do {
            let j = try await api.mission()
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
            fullError = APIClient.describe(error)
        }
    }

    /// Pull-to-refresh: asks the box to rebuild, then polls the summary every 4 s
    /// until a new build lands (or ~90 s pass), then reloads the full payload.
    func rebuild(_ api: APIClient) async {
        guard !rebuilding else { return }
        rebuilding = true
        defer { rebuilding = false }
        let before = summary?.generated ?? 0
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
            await refreshSummary(api)
            if let s = summary, s.generated != before, !s.building { break }
        }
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

    private func act(_ item: AttentionItem, action: String, days: Int?, label: String, api: APIClient) async {
        let backup = summary
        hideLocally(item)
        Haptics.success()
        do {
            try await api.missionAttention(item.id, action: action, days: days)
            showUndo(Undo(item: item, label: label))
            await refreshSummary(api)  // also re-caches the summary without the row
        } catch {
            summary = backup
            HelmToast.error("Couldn't update \u{201C}\(item.title)\u{201D}: \(APIClient.describe(error))")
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
        await refreshSummary(api)
    }

    func restoreAll(api: APIClient) async {
        // restore-all needs any well-formed id; the server ignores which.
        let anyId = summary?.attention.first?.id ?? "0000000000"
        do {
            try await api.missionAttention(anyId, action: "restore-all")
            undo = nil
            Haptics.success()
        } catch {
            HelmToast.error("Couldn't restore: \(APIClient.describe(error))")
        }
        await refreshSummary(api)
    }

    private func hideLocally(_ item: AttentionItem) {
        guard var s = summary else { return }
        s.attention.removeAll { $0.id == item.id }
        s.attentionHidden += 1
        if item.priority == .high { s.urgent = max(0, s.urgent - 1) }
        summary = s
    }

    private func showUndo(_ u: Undo) {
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
        summary = nil
        data = nil
        error = nil
        fullError = nil
        undo = nil
        lastSync = nil
        fullFetched = nil
    }
}
