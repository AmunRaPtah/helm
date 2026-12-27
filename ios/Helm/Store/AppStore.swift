import Foundation
import Observation

@Observable
@MainActor
final class AppStore {
    var config: ServerConfig
    private(set) var sessions: [Session]
    private(set) var harnesses: [Harness]
    private(set) var listError: String?
    private(set) var lastSync: Date?
    private(set) var isRefreshing = false
    /// Allowance used, by harness id. Nil until the server has answered once.
    private(set) var usage: [String: HarnessUsage]?
    @ObservationIgnored private var usageAsked = Date.distantPast

    /// The chat on screen, which needs no notice when its agent finishes.
    @ObservationIgnored var visibleChat: String?
    /// Messages written offline, by chat id. Kept on disk until they are sent.
    @ObservationIgnored private(set) var outbox: [String: [PendingMessage]] = [:]
    /// Chats the user stopped, so their end is not announced.
    @ObservationIgnored private var stopped: Set<String> = []

    /// Why the last pin, archive, delete or duplicate did not go through.
    var actionError: String?

    /// Local changes so far, and those still on their way. A list that was
    /// requested before a change landed would undo it on screen, so it is dropped.
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var editsInFlight = 0
    /// Deleted chats, so a late answer about one cannot bring it back.
    @ObservationIgnored private var gone: Set<String> = []
    @ObservationIgnored private var chats: [String: ChatModel] = [:]

    init() {
        config = ServerConfig.load()
        sessions = DiskCache.loadSessions()
        harnesses = DiskCache.loadHarnesses()
        outbox = DiskCache.loadOutbox()
    }

    var api: APIClient { APIClient(config: config) }

    func updateConfig(_ c: ServerConfig) {
        let changed = c.normalizedURLString != config.normalizedURLString
        c.save()
        config = ServerConfig.load()
        for chat in chats.values { chat.updateConfig(config) }
        if changed {
            chats.values.forEach { $0.stop() }
            chats.removeAll()
            sessions = []
            gone = []
            stopped = []
            usage = nil
            usageAsked = .distantPast
            // The outbox stays: the new address is often the same server, and a
            // message only goes out if its chat is in that server's list.
            DiskCache.clearAll()
            MissionStore.shared.reset()
            NotebookStore.shared.reset(server: config.normalizedURLString)
        }
    }

    // MARK: Sessions

    func refresh() async {
        guard config.isConfigured, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let before = edits
        do {
            let list = try await api.sessions()
            // Observation fires on every assignment, equal or not.
            if listError != nil { listError = nil }
            let known = lastSync != nil
            lastSync = Date()
            guard edits == before, editsInFlight == 0 else { return }
            // Polled every few seconds: only touch observers and disk on change.
            if list != sessions {
                if known { announceFinished(list) }
                sessions = list
                DiskCache.saveSessions(list)
            }
            for s in list {
                chats[s.id]?.mergeSession(s)
                if outbox[s.id]?.contains(where: \.held) == true { Task { await chat(for: s).sendHeld(reachable: true) } }
            }
        } catch is CancellationError {
        } catch {
            listError = APIClient.describe(error)
        }
    }

    /// A short notice for agents that finished while another screen was open.
    private func announceFinished(_ list: [Session]) {
        let wasRunning = Set(sessions.filter { $0.state == .running }.map(\.id))
        let ended = list.filter { wasRunning.contains($0.id) && ($0.state == .idle || $0.state == .exited) }
        let news = ended.filter { $0.id != visibleChat && !stopped.contains($0.id) }
        stopped.subtract(ended.map(\.id))
        guard let first = news.first else { return }
        if news.count == 1 {
            let title = first.displayTitle
            let short = title.count > 40 ? String(title.prefix(39)) + "\u{2026}" : title
            HelmToast.info("\(short) finished") { HelmRouter.shared.openChat(first.id) }
        } else {
            HelmToast.info("\(news.count) chats finished") { HelmRouter.shared.tabRequest = HelmTab.chats }
        }
    }

    func expectStop(_ id: String) { stopped.insert(id) }

    /// False once the chat was deleted or the server changed under it.
    func owns(_ chat: ChatModel) -> Bool { chats[chat.session.id] === chat }

    func setOutbox(_ messages: [PendingMessage], for id: String) {
        outbox[id] = messages.isEmpty ? nil : messages
        DiskCache.saveOutbox(outbox)
    }

    func refreshHarnesses() async {
        guard config.isConfigured else { return }
        if let h = try? await api.harnesses(), !h.isEmpty {
            harnesses = h
            DiskCache.saveHarnesses(h)
        }
    }

    /// Asks at most every 20 seconds: every opened chat and finished turn calls this.
    func refreshUsage() async {
        guard config.isConfigured, Date().timeIntervalSince(usageAsked) > 20 else { return }
        usageAsked = Date()
        let url = config.normalizedURLString
        do {
            let u = try await api.usage()
            if url == config.normalizedURLString, u != usage { usage = u }
        } catch { usageAsked = .distantPast }
    }

    /// Fresher numbers that arrived with a chat's own events.
    func noteUsage(_ harness: String, _ u: HarnessUsage) {
        guard usage?[harness] != u else { return }
        usage = (usage ?? [:]).merging([harness: u]) { _, new in new }
    }

    func harness(_ id: String) -> Harness? { harnesses.first { $0.id == id } }

    func session(_ id: String) -> Session? { sessions.first { $0.id == id } }

    func isDeleted(_ id: String) -> Bool { gone.contains(id) }

    func upsert(_ session: Session) {
        guard !gone.contains(session.id) else { return }
        var s = session
        if let i = sessions.firstIndex(where: { $0.id == s.id }) {
            // Single-session answers carry no preview or step; keep the list's.
            if s.preview == nil { s.preview = sessions[i].preview }
            if s.step == nil, s.state == .running { s.step = sessions[i].step }
            sessions[i] = s
        } else { sessions.insert(s, at: 0) }
        sessions.sort { $0.updated > $1.updated }
        DiskCache.saveSessions(sessions)
    }

    func create(_ n: APIClient.NewSession) async throws -> Session {
        let s = try await api.createSession(n)
        edits += 1
        upsert(s)
        if let cwd = n.cwd { Recents.add(cwd) }
        return s
    }

    /// Removes the chat and its history from the server for good.
    func delete(_ id: String) async {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let removed = sessions.remove(at: index)
        gone.insert(id)
        edits += 1
        editsInFlight += 1
        defer { editsInFlight -= 1; edits += 1 }
        do {
            try await api.delete(id, purge: true)
            chats[id]?.stop()
            chats[id] = nil
            DiskCache.deleteEvents(id)
            if outbox[id] != nil { setOutbox([], for: id) }
            DiskCache.saveSessions(sessions)
        } catch {
            gone.remove(id)
            upsert(removed)
            actionError = APIClient.describe(error)
        }
    }

    func rename(_ id: String, to title: String) async throws {
        try await edit(id, \.title, to: title) { try await self.api.rename(id, title: title) }
    }

    func setModel(_ id: String, to model: HarnessModel) async throws {
        try await edit(id, \.modelChoice, to: .init(id: model.id, label: model.name)) {
            try await self.api.setModel(id, model.id)
        }
    }

    /// The agent itself reported which model it is on.
    func noteModel(_ id: String, _ choice: Session.ModelChoice) {
        guard var s = session(id), s.modelChoice != choice else { return }
        s.modelChoice = choice
        edits += 1
        upsert(s)
        chats[id]?.mergeSession(s)
    }

    func setPinned(_ id: String, _ on: Bool) async {
        do { try await edit(id, \.pinned, to: on) { try await self.api.setFlag(id, .pinned, on) } }
        catch { actionError = APIClient.describe(error) }
    }

    func setArchived(_ id: String, _ on: Bool) async {
        do { try await edit(id, \.archived, to: on) { try await self.api.setFlag(id, .archived, on) } }
        catch { actionError = APIClient.describe(error) }
    }

    /// Stops the current turn; the chat stays.
    func interrupt(_ id: String) async {
        expectStop(id)
        do {
            try await api.interrupt(id)
            await refresh()
        } catch { actionError = APIClient.describe(error) }
    }

    /// A new, empty chat with the same agent, model and folder.
    func duplicate(_ s: Session) async -> Session? {
        do {
            let model = harness(s.harness)?.modelInfo.isEmpty == false ? s.activeModel ?? s.model : nil
            return try await create(.init(harness: s.harness, profile: s.profile, model: model,
                                          cwd: s.cwd, text: nil))
        } catch {
            actionError = APIClient.describe(error)
            return nil
        }
    }

    /// Shows a change at once, then confirms it with the server or takes it back.
    private func edit<V: Equatable>(_ id: String, _ key: WritableKeyPath<Session, V>, to value: V,
                         _ call: () async throws -> Session) async throws {
        guard var s = session(id) else {
            // Open chat that the list does not know (yet).
            let fresh = try await call()
            upsert(fresh)
            chats[id]?.mergeSession(fresh)
            return
        }
        let old = s[keyPath: key]
        s[keyPath: key] = value
        edits += 1
        editsInFlight += 1
        defer { editsInFlight -= 1; edits += 1 }
        upsert(s)
        chats[id]?.mergeSession(s)
        do {
            let fresh = try await call()
            settle(id, key, from: value, to: fresh[keyPath: key])
        } catch {
            settle(id, key, from: value, to: old)
            throw error
        }
    }

    /// Writes only the edited field, and only if nothing changed it since: the
    /// answer's other fields may predate another edit that is still on its way.
    private func settle<V: Equatable>(_ id: String, _ key: WritableKeyPath<Session, V>, from sent: V, to final: V) {
        guard var s = session(id), s[keyPath: key] == sent, sent != final else { return }
        s[keyPath: key] = final
        upsert(s)
        chats[id]?.mergeSession(s)
    }

    /// Reads one chat again, unless a local change overtakes the answer.
    func reload(_ id: String) async {
        let before = edits
        guard let s = try? await api.session(id), edits == before, editsInFlight == 0 else { return }
        upsert(s)
        chats[id]?.mergeSession(s)
    }

    func chat(for session: Session) -> ChatModel {
        if let c = chats[session.id] { return c }
        let c = ChatModel(session: session, store: self)
        chats[session.id] = c
        return c
    }
}

/// Recently used working directories for the cwd picker.
enum Recents {
    private static let key = "helm.recentDirs"
    static var all: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ path: String) {
        var list = all.filter { $0 != path }
        list.insert(path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(8)), forKey: key)
    }
}
