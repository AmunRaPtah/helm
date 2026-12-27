import Foundation
import Observation

struct PendingMessage: Identifiable, Equatable, Codable {
    var id = UUID()
    var text: String
    var attachments: [String]
    var failed = false
    /// Written without a connection: never sent yet, goes out by itself later.
    var held = false
    /// Set once the runner has queued it behind the running turn.
    var queueId: String?
    /// Tried before without an answer, so the server may already have it.
    /// Optional so an outbox saved by an older version still loads.
    var maybeLanded: Bool?
    /// Newest event known when it was first sent: its echo comes after this.
    var sinceSeq: Int?
    var clientId: String { id.uuidString }
}

struct Attachment: Identifiable, Equatable {
    let id = UUID()
    var filename: String
    var path: String?
    var error: String?
    /// Kept until the upload succeeds, so a failed one can be retried.
    var data: Data? = nil
    var mimeType = "application/octet-stream"
    var isUploading: Bool { path == nil && error == nil }
    var isFailed: Bool { error != nil }
}

/// State for one open chat: transcript, live stream, composer.
@Observable
@MainActor
final class ChatModel {
    private(set) var session: Session
    private(set) var transcript = Transcript()
    private(set) var pending: [PendingMessage] = []
    var draft = ""
    var attachments: [Attachment] = []
    var banner: String?
    private(set) var isResuming = false
    /// Bumped when the turn finishes live, so the view can play a haptic.
    private(set) var turnCompletions = 0
    /// Slash commands the harness accepts.
    private(set) var commands: [SlashCommand] = []
    /// Bumped to put the cursor in the message field.
    private(set) var focusRequests = 0
    /// Fetching the newest page of history with nothing cached to show yet.
    private(set) var isLoadingHistory = false
    /// The server has history older than what is loaded.
    private(set) var hasOlder = false
    private(set) var isLoadingOlder = false
    /// Time of the newest event seen. Kept apart from `session` so streaming
    /// doesn't invalidate every view that reads the session.
    private(set) var lastActivity: Double
    /// The step whose output sheet is open.
    var outputTarget: OutputTarget?
    /// seqs of trimmed tool payloads being fetched in full.
    private(set) var expanding: Set<Int> = []

    let stream: SessionStream
    /// The assistant message streaming right now (per-frame state lives there).
    let live = LiveMessage()

    static let pageSize = 150
    /// Events kept in the on-disk cache per chat (after merging deltas).
    private static let cacheLimit = 300
    /// Longest gap between cache writes while events flow.
    private static let saveInterval: UInt64 = 10_000_000_000

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var rawEvents: [HelmEvent] = []
    /// Newest seq applied (deltas included; Transcript.maxSeq skips live deltas).
    @ObservationIgnored private var seenSeq = 0
    @ObservationIgnored private var isSendingHeld = false
    /// Times events were skipped when the chat opened (an echo may be among
    /// them), and how many of those have been looked through.
    @ObservationIgnored private var skips = 0
    @ObservationIgnored private var skipsChecked = 0
    @ObservationIgnored private var isCheckingSkipped = false
    /// Messages handed to the server whose answer isn't in yet.
    @ObservationIgnored private var inFlight: Set<UUID> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var cacheLoaded = false
    @ObservationIgnored private var titleTask: Task<Void, Never>?
    @ObservationIgnored private var openedAt = Date().timeIntervalSince1970
    @ObservationIgnored private var turnStartedAt: Double?
    /// `updated` as last reported by the server, for judging staleness.
    @ObservationIgnored private var serverUpdated: Double

    init(session: Session, store: AppStore) {
        self.session = session
        self.serverUpdated = session.updated
        self.lastActivity = session.updated
        self.store = store
        self.stream = SessionStream(sessionId: session.id, config: store.config)
        // The disk cache is read off the main actor in start(), not here: a
        // big chat decoded synchronously here froze the app on open.
        stream.onEvents = { [weak self] batch in self?.ingest(batch) }
        stream.onLive = { [weak self] in
            Task { await self?.sendHeld() }
            Task { await self?.checkSkipped() }
        }
        pending = store.outbox[session.id] ?? []
    }

    var api: APIClient { APIClient(config: stream.config) }

    var state: SessionState {
        // The latest status event is fresher than the polled session object,
        // unless the session was updated after it.
        if let s = transcript.lastState, (transcript.stateChangedAt ?? 0) >= serverUpdated - 1 { return s }
        return session.state
    }

    /// When the current run began, in server time. After a reconnect the polled
    /// session can say "running" before the stream does; the last status event
    /// then marks the end of the previous turn, not the start of this one.
    var liveSince: Double? {
        transcript.lastState == .running ? transcript.stateChangedAt : serverUpdated
    }

    var isRunning: Bool { state == .running || state == .starting }
    var isExited: Bool { state == .exited }
    /// The runner is (re)starting, e.g. helmd reviving a dead runner on send.
    var isReconnecting: Bool { state == .starting }
    var hasFailedAttachments: Bool { attachments.contains { $0.isFailed } }
    var canSend: Bool {
        !isExited && !attachments.contains { $0.isUploading } && !hasFailedAttachments
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachments.contains { $0.path != nil })
    }

    /// Something is in the composer, even if it can't be sent yet.
    var hasDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    /// The conversation stopped on an error and nothing has happened since.
    var endedInError: Bool {
        guard !isRunning else { return false }
        for item in transcript.items.reversed() {
            guard case .system(let s) = item.kind else { return false }
            if s.style == .error { return true }
        }
        return false
    }

    /// When the current turn began, for a turn whose first message isn't loaded.
    var turnStart: Date { Date(timeIntervalSince1970: turnStartedAt ?? openedAt) }

    /// The last message can be sent again: nothing is running or on its way.
    var canResendLast: Bool { !isRunning && !isExited && pending.isEmpty && lastUserMessage != nil }

    private var lastUserMessage: PendingMessage? {
        for item in transcript.items.reversed() {
            if case .user(let text, let attachments) = item.kind {
                return PendingMessage(text: text, attachments: attachments)
            }
        }
        return nil
    }

    // MARK: Lifecycle

    func start() {
        openedAt = Date().timeIntervalSince1970
        Task { [weak self] in await self?.loadCommands() }
        Task { [weak self] in await self?.store?.refreshUsage() }
        if session.awaitsAutoTitle, transcript.items.contains(where: \.isUser) { scheduleTitleRefresh() }
        guard !stream.isRunning, openTask == nil else { return }
        if transcript.isEmpty { isLoadingHistory = true }
        openTask = Task { [weak self] in
            await self?.open()
        }
    }

    /// The list grows once the agent has started, so it is read again each time it is shown.
    func loadCommands() async {
        guard let c = try? await api.commands(session.id), !c.isEmpty, c != commands else { return }
        commands = c
    }

    /// Cache (read off-main), then the newest page if the cache is missing or
    /// far behind, then the live stream from the newest seq. Never replays the
    /// whole event file.
    private func open() async {
        defer { isLoadingHistory = false }
        if !cacheLoaded { await loadCache() }
        if Task.isCancelled { return }
        if rawEvents.isEmpty || session.lastSeq - seenSeq > Self.pageSize {
            await loadLatest()
        }
        if Task.isCancelled { return }
        openTask = nil
        if rawEvents.isEmpty, session.lastSeq > Self.pageSize {
            // The page didn't load: still only tail the newest part.
            hasOlder = true
            skips += 1
            stream.start(after: session.lastSeq - Self.pageSize)
        } else {
            stream.start(after: seenSeq)
        }
    }

    private func loadCache() async {
        let id = session.id
        let loaded = await Task.detached(priority: .userInitiated) { () -> (DiskCache.EventLog, Transcript)? in
            guard let log = DiskCache.loadEvents(id), !log.events.isEmpty else { return nil }
            return (log, Transcript(events: log.events))
        }.value
        if Task.isCancelled { return }
        cacheLoaded = true
        guard let loaded, rawEvents.isEmpty else { return }
        let (log, built) = loaded
        rawEvents = log.events
        transcript = built
        seenSeq = max(seenSeq, log.lastSeq, built.maxSeq)
        hasOlder = (log.events.first?.seq ?? 0) > 1
        restoreQueue(from: log.events)
        dropDelivered()
        if session.awaitsAutoTitle, built.items.contains(where: \.isUser) { scheduleTitleRefresh() }
    }

    func stop() {
        openTask?.cancel()
        openTask = nil
        commitLive()
        stream.stop()
        persistNow()
    }

    func updateConfig(_ c: ServerConfig) {
        stream.config = c
        if stream.isRunning { stream.reconnectNow() }
    }

    func mergeSession(_ s: Session) {
        // Only the list shows these, and they change with every step.
        var s = s
        s.preview = nil
        s.step = nil
        serverUpdated = s.updated
        guard s != session else { return }
        let wasExited = session.state == .exited
        session = s
        if wasExited, s.state != .exited, stream.isRunning { stream.reconnectNow() }
    }

    func refreshSession() async {
        await store?.reload(session.id)
    }

    /// helmd titles a chat about a second after its first message; pick it up.
    private func scheduleTitleRefresh() {
        guard titleTask == nil else { return }
        titleTask = Task { [weak self] in
            for delay in [3.0, 7.0, 15.0] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.refreshSession()
                if !self.session.awaitsAutoTitle { break }
            }
            self?.titleTask = nil
        }
    }

    // MARK: History

    /// Opens on the newest page of history.
    private func loadLatest() async {
        isLoadingHistory = rawEvents.isEmpty
        defer { isLoadingHistory = false }
        guard let page = try? await api.eventsTail(session.id, tail: Self.pageSize), !Task.isCancelled else { return }
        guard let first = page.first?.seq else {
            if rawEvents.isEmpty { hasOlder = false }
            return
        }
        // Only replace the cache when the page starts past it (a hole). If they
        // overlap, the cache is close enough and the stream fills the gap.
        guard rawEvents.isEmpty || first > seenSeq else { return }
        rawEvents = page
        skips += 1
        hasOlder = first > 1
        await rebuild()
        seenSeq = max(seenSeq, page.compactMap(\.seq).max() ?? 0)
        restoreQueue(from: page)
        dropDelivered()
        schedulePersist()
    }

    /// Prepends older history: at least a screenful of rows, up to four pages.
    /// Returns false when nothing was added.
    @discardableResult
    func loadOlder() async -> Bool {
        guard hasOlder, !isLoadingOlder, var cursor = rawEvents.first?.pageCursor else { return false }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        // Old caches have no seq_first: the head may be a merged run whose seq is
        // its last delta, so the older page repeats part of it. Drop those.
        let legacyHead = rawEvents.first.flatMap { $0.type == "assistant_delta" && $0.seqFirst == nil ? $0.msgId : nil }
        var older: [HelmEvent] = []
        do {
            for _ in 0..<4 {
                let fetched = try await api.eventsTail(session.id, tail: Self.pageSize, before: cursor)
                var page = fetched.filter { ($0.seq ?? 0) < cursor }
                guard let next = page.first?.pageCursor, next < cursor else { hasOlder = false; break }
                cursor = next
                hasOlder = next > 1
                if older.isEmpty, let id = legacyHead {
                    page.removeAll { $0.type == "assistant_delta" && $0.msgId == id }
                }
                older = page + older
                let shown = older.reduce(0) { $0 + (["user", "assistant", "tool_call"].contains($1.type) ? 1 : 0) }
                if !hasOlder || shown >= 12 { break }
            }
        } catch {
            if !(error is CancellationError) { banner = APIClient.describe(error) }
            if older.isEmpty { return false }
        }
        guard !older.isEmpty else { return false }
        rawEvents = older + rawEvents
        await rebuild()
        return true
    }

    /// Refolds the transcript from rawEvents off the main actor. Events that
    /// stream in meanwhile are only ever appended, so they're replayed on top.
    private func rebuild() async {
        let events = rawEvents
        var built = await Task.detached(priority: .userInitiated) { Transcript(events: events) }.value
        if rawEvents.count > events.count {
            for e in rawEvents[events.count...] { built.apply(e) }
        }
        transcript = built
    }

    /// Fetches a tool payload that a compact load trimmed.
    func loadFull(seq: Int) async {
        if let failure = await fetchFull(seq: seq) { banner = failure }
    }

    /// Same, but hands back what went wrong for the caller to show.
    func fetchFull(seq: Int) async -> String? {
        guard !expanding.contains(seq) else { return nil }
        expanding.insert(seq)
        defer { expanding.remove(seq) }
        do {
            let full = try await api.event(session.id, seq: seq)
            transcript.applyFull(full)
            return nil
        } catch {
            return APIClient.describe(error)
        }
    }

    // MARK: Events

    private func ingest(_ batch: [HelmEvent]) {
        var accepted = false
        for e in batch {
            if let s = e.seq {
                if s <= seenSeq { continue }
                seenSeq = s
            }
            accepted = true
            rawEvents.append(e)
            if e.type == "assistant_delta" {
                ingestDelta(e)
                continue
            }
            let wasRunning = isRunning
            if endsLive(e) { commitLive() }
            transcript.apply(e)
            if e.type == "assistant", live.itemId == Transcript.messageKey(e) { live.finish() }
            switch e.type {
            case "user":
                reconcilePending(e)
                turnStartedAt = e.ts
                if session.awaitsAutoTitle { scheduleTitleRefresh() }
            case "queued": markQueued(e)
            case "dequeued": pending.removeAll { $0.queueId == e.queueId || $0.clientId == e.clientId }
            case "model":
                // An old switch replayed from history says nothing about now.
                if (e.ts ?? 0) >= serverUpdated - 1, let id = e.raw["model"]?.string {
                    store?.noteModel(session.id, .init(id: id, label: e.raw["label"]?.string ?? id))
                }
            case "limits":
                if (e.ts ?? 0) >= openedAt - 2, let u = e.raw["usage"] {
                    store?.noteUsage(session.harness, HarnessUsage(json: u))
                }
            default: break
            }
            if e.type == "status" {
                if !wasRunning, isRunning { turnStartedAt = turnStartedAt ?? e.ts }
                if wasRunning, !isRunning {
                    commitLive()
                    if (e.ts ?? 0) >= openedAt - 2 { completeTurn() }
                }
            }
        }
        if let last = batch.last?.ts, last > lastActivity { lastActivity = last }
        if accepted { schedulePersist() }
    }

    /// Deltas of the streaming message go to `live`, not the transcript.
    private func ingestDelta(_ e: HelmEvent) {
        let key = Transcript.messageKey(e)
        if live.itemId == key {
            live.append(e.text)
            return
        }
        commitLive()
        guard let row = transcript.beginLive(e) else { return }
        live.begin(id: row.id, base: row.text)
        live.append(e.text)
    }

    /// Events after which the streaming message is no longer the newest thing.
    private func endsLive(_ e: HelmEvent) -> Bool {
        guard let id = live.itemId else { return false }
        switch e.type {
        case "user", "thinking", "tool_call", "tool_result", "error", "system": return true
        case "assistant": return Transcript.messageKey(e) != id
        case "status": return SessionState(lenient: e.state) != .running
        default: return false
        }
    }

    /// Writes the streamed text back into its row and ends the live view.
    private func commitLive() {
        guard let id = live.itemId else { return }
        let text = live.finish()
        transcript.setLiveText(id, text)
    }

    private func completeTurn() {
        turnCompletions += 1
        turnStartedAt = nil
        Task { [weak self] in await self?.store?.refreshUsage() }
    }

    private func reconcilePending(_ e: HelmEvent) {
        guard !pending.isEmpty else { return }
        defer { saveOutbox() }
        if let i = pending.firstIndex(where: { ($0.queueId != nil && $0.queueId == e.queueId) || $0.clientId == e.clientId }) {
            pending.remove(at: i)
            return
        }
        // Carries ids that aren't ours: sent from another device, so leave our bubbles alone.
        guard e.clientId == nil, e.queueId == nil else { return }
        // Messages from older servers carry no ids: match on text. A held one was never sent.
        let t = e.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = pending.firstIndex(where: { !$0.held && t.hasPrefix($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
            pending.remove(at: i)
        } else if let i = pending.firstIndex(where: { !$0.failed && !$0.held }) {
            // Never clear a failed bubble: it was not delivered.
            pending.remove(at: i)
        }
    }

    private func markQueued(_ e: HelmEvent) {
        if let i = pending.firstIndex(where: { $0.clientId == e.clientId }) {
            // The server has it, whatever became of the answer to our request.
            pending[i].queueId = e.queueId
            if pending[i].sinceSeq == nil { pending[i].sinceSeq = e.seq }
            pending[i].failed = false
            pending[i].held = false
            saveOutbox()
        } else if !pending.contains(where: { $0.queueId == e.queueId }) {
            // Queued from another device, or before the app was relaunched.
            pending.append(PendingMessage(id: UUID(uuidString: e.clientId ?? "") ?? UUID(),
                                          text: e.text, attachments: e.attachments, queueId: e.queueId, sinceSeq: e.seq))
        }
    }

    /// Rebuild the queue from cached events: queued items not yet run or cancelled.
    private func restoreQueue(from events: [HelmEvent]) {
        var done = Set<String>()
        for e in events where e.type == "user" || e.type == "dequeued" {
            if let q = e.queueId { done.insert(q) }
        }
        for e in events where e.type == "queued" {
            if let q = e.queueId, !done.contains(q) { markQueued(e) }
        }
    }

    /// Every event after `seq`, oldest first. Nil when a page didn't load.
    private func eventsSince(_ seq: Int) async -> [HelmEvent]? {
        var all: [HelmEvent] = []
        var cursor: Int?
        while !Task.isCancelled {
            guard let page = try? await api.eventsTail(session.id, tail: 500, before: cursor) else { return nil }
            all = page + all
            guard let next = page.first?.pageCursor, next > seq + 1, next < (cursor ?? Int.max) else { return all }
            cursor = next
        }
        return nil
    }

    /// Opening a chat after a long absence skips to its newest page. What
    /// happened to our messages in between is looked up here, once connected.
    /// Keeps trying while the chat is connected; a new connection starts it again.
    private func checkSkipped() async {
        guard !isCheckingSkipped else { return }
        isCheckingSkipped = true
        defer { isCheckingSkipped = false }
        var delay: UInt64 = 2
        while skipsChecked != skips, stream.isRunning, !stream.isOffline, store?.owns(self) == true {
            // More may be skipped while the pages load; that gets its own pass.
            let target = skips
            guard let since = pending.compactMap(\.sinceSeq).min() else {
                skipsChecked = target
                return
            }
            guard let events = await eventsSince(since) else {
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(delay * 2, 60)
                continue
            }
            skipsChecked = target
            // Events the stream brought while the pages loaded count too.
            restoreQueue(from: events + rawEvents)
            dropDelivered(events + rawEvents)
        }
    }

    /// Clears every message whose echo (or cancellation) arrived with a page of
    /// history instead of the live stream.
    private func dropDelivered(_ events: [HelmEvent]? = nil) {
        guard !pending.isEmpty else { return }
        let done = (events ?? rawEvents).filter { $0.type == "user" || $0.type == "dequeued" }
        let ids = Set(done.compactMap(\.clientId)), queueIds = Set(done.compactMap(\.queueId))
        let left = pending.filter { p in
            !ids.contains(p.clientId) && !(p.queueId.map(queueIds.contains) ?? false)
        }
        guard left.count != pending.count else { return }
        pending = left
        saveOutbox()
    }

    // MARK: Actions

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let paths = attachments.compactMap(\.path)
        guard canSend else { return }
        draft = ""
        attachments = []
        await deliver(PendingMessage(text: text, attachments: paths))
    }

    /// Sends a command as its own message; whatever is being written stays.
    func run(_ command: SlashCommand, _ argument: String? = nil) async {
        guard !isExited else { return }
        let text = "/" + ([command.name] + [argument].compactMap { $0 }).joined(separator: " ")
        await deliver(PendingMessage(text: text, attachments: []))
    }

    /// Puts a command that needs words in the message field, ready to finish.
    /// Words already written become the command's text.
    func compose(_ command: SlashCommand) {
        draft = "/\(command.name) " + (draft.hasPrefix("/") ? "" : draft)
        focusRequests += 1
    }

    func switchModel(to m: HarnessModel) async {
        do {
            try await store?.setModel(session.id, to: m)
            banner = nil
            Haptics.success()
        } catch {
            banner = "Couldn't switch to \(m.name). \(APIClient.describe(error))"
            Haptics.warning()
        }
    }

    /// Everything goes through the queue in `sendHeld`, one at a time, so
    /// messages reach the server in the order they were written.
    private func deliver(_ msg: PendingMessage) async {
        var msg = msg
        msg.held = true
        pending.append(msg)
        Haptics.send()
        saveOutbox()
        guard !stream.isOffline, await !sendHeld() else { return }
        // The stream still thought it was connected; make it find out, and
        // send this once it is back.
        if stream.isRunning { stream.reconnectNow() } else { start() }
    }

    /// Sends one message. False only when it certainly never reached the server,
    /// and then it is held again; any other failure marks it failed, so nothing is ever sent twice unasked.
    /// Later messages don't wait for a failed one: what happens to it is the user's call.
    private func attempt(_ msg: PendingMessage) async -> Bool {
        inFlight.insert(msg.id)
        saveOutbox()
        // On disk as "Not sent" before the server can have it: if the app dies
        // from here on, the message is neither lost nor sent again by itself.
        await DiskCache.outboxWritten()
        guard store?.owns(self) == true else {
            inFlight.remove(msg.id)
            return true
        }
        do {
            try await api.send(session.id, text: msg.text, attachments: msg.attachments, clientId: msg.clientId)
            inFlight.remove(msg.id)
            saveOutbox()
            banner = nil
            if !stream.isRunning, store?.visibleChat == session.id { start() }
        } catch APIError.unreachable(_) {
            inFlight.remove(msg.id)
            hold(msg.id)
            return false
        } catch {
            inFlight.remove(msg.id)
            // Already echoed or queued: it did land, only the answer was lost.
            if let i = pending.firstIndex(where: { $0.id == msg.id && $0.queueId == nil }) {
                pending[i].failed = true
                banner = APIClient.describe(error)
                Haptics.warning()
            }
            saveOutbox()
        }
        return true
    }

    private func hold(_ id: UUID) {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[i].held = true
        saveOutbox()
    }

    /// Keeps everything the server hasn't confirmed. One on its way is stored as
    /// "Not sent": if the app dies before the answer, the message comes back
    /// with Retry instead of going out a second time.
    private func saveOutbox() {
        // Deleted, or replaced after a server change: no longer ours to write.
        guard store?.owns(self) == true else { return }
        let out = pending.compactMap { p -> PendingMessage? in
            if p.held || p.failed { return p }
            guard inFlight.contains(p.id), p.queueId == nil else { return nil }
            var kept = p
            kept.failed = true
            return kept
        }
        guard !out.isEmpty || store?.outbox[session.id] != nil else { return }
        store?.setOutbox(out, for: session.id)
    }

    /// Sends what is waiting, oldest first. Called for every new message, when
    /// the stream is back, and by the chat list once the server answers it
    /// (`reachable`). False when the server turned out to be unreachable.
    @discardableResult
    func sendHeld(reachable: Bool = false) async -> Bool {
        guard !isSendingHeld, reachable || !stream.isOffline else { return true }
        isSendingHeld = true
        defer { isSendingHeld = false }
        // Checked for each message: the chat can end, or go away, in between.
        while !isExited, store?.owns(self) == true, let msg = pending.first(where: \.held) {
            if msg.maybeLanded == true {
                // An earlier try got no answer. The server doesn't spot repeats,
                // so ask it first; the stream may not have replayed the echo yet.
                guard let recent = await eventsSince(msg.sinceSeq ?? Int.max - 1) else { return false }
                if landed(msg, in: recent) {
                    settle(msg, from: recent + rawEvents)
                    continue
                }
            }
            if landed(msg, in: rawEvents) {
                settle(msg, from: rawEvents)
                continue
            }
            // Cancelled, or the chat ended, while asking.
            guard !isExited, let i = pending.firstIndex(where: { $0.id == msg.id && $0.held }) else { continue }
            pending[i].held = false
            if msg.sinceSeq == nil { pending[i].sinceSeq = max(seenSeq, session.lastSeq) }
            guard await attempt(msg) else { return false }
        }
        return true
    }

    private func landed(_ msg: PendingMessage, in events: [HelmEvent]) -> Bool {
        events.contains { $0.clientId == msg.clientId && ($0.type == "user" || $0.type == "queued") }
    }

    /// The server has this one: drop our bubble, unless it still waits in the
    /// server's queue, where it must stay visible and can be cancelled.
    private func settle(_ msg: PendingMessage, from events: [HelmEvent]) {
        pending.removeAll { $0.id == msg.id }
        restoreQueue(from: events)
        saveOutbox()
    }

    /// Resends a failed message as-is, without touching whatever is in the composer.
    /// Keeps the id, so if the first attempt did land its echo still clears this bubble.
    /// In a chat that has ended it waits for Resume.
    func retry(_ p: PendingMessage) async {
        // A second tap finds it already on its way.
        guard pending.contains(where: { $0.id == p.id && $0.failed }) else { return }
        pending.removeAll { $0.id == p.id }
        await deliver(PendingMessage(id: p.id, text: p.text, attachments: p.attachments,
                                     maybeLanded: true, sinceSeq: p.sinceSeq))
    }

    /// "Retry" on a failed turn: sends the last message again.
    func resendLast() async {
        guard canResendLast, let message = lastUserMessage else { return }
        await deliver(message)
    }

    func discard(_ p: PendingMessage) {
        pending.removeAll { $0.id == p.id }
        saveOutbox()
    }

    /// Cancel a message waiting behind the running turn.
    func cancelQueued(_ p: PendingMessage) async {
        guard let q = p.queueId else { return }
        Haptics.tap()
        let frame: JSONValue = .object(["type": .string("dequeue"), "queue_id": .string(q)])
        if await stream.sendFrame(frame) { return }
        do { try await api.dequeue(session.id, queueId: q) } catch { banner = APIClient.describe(error) }
    }

    func interrupt() async {
        Haptics.send()
        store?.expectStop(session.id)
        if await stream.sendFrame(.object(["type": .string("interrupt")])) { return }
        do { try await api.interrupt(session.id) } catch { banner = APIClient.describe(error) }
    }

    func resume() async {
        isResuming = true
        defer { isResuming = false }
        do {
            let s = try await api.resume(session.id)
            mergeSession(s)
            store?.upsert(s)
            banner = nil
            stream.reconnectNow()
            // Written before the chat ended: they waited for this.
            await sendHeld(reachable: true)
        } catch {
            banner = APIClient.describe(error)
        }
    }

    func setCategory(_ category: String) async {
        do {
            let s = try await api.setCategory(session.id, category: category)
            mergeSession(s)
            store?.upsert(s)
        } catch {
            banner = APIClient.describe(error)
        }
    }

    func upload(data: Data, filename: String, mimeType: String) async {
        let a = Attachment(filename: filename, data: data, mimeType: mimeType)
        attachments.append(a)
        await uploadAttachment(a.id, data: data, filename: filename, mimeType: mimeType)
    }

    /// Re-uploads an attachment whose upload failed.
    func retryUpload(_ a: Attachment) async {
        guard let i = attachments.firstIndex(where: { $0.id == a.id }), attachments[i].isFailed,
              let data = attachments[i].data else { return }
        attachments[i].error = nil
        let mimeType = attachments[i].mimeType
        Haptics.tap()
        await uploadAttachment(a.id, data: data, filename: a.filename, mimeType: mimeType)
    }

    private func uploadAttachment(_ id: UUID, data: Data, filename: String, mimeType: String) async {
        do {
            let path = try await api.upload(sessionId: session.id, data: data, filename: filename, mimeType: mimeType)
            if let i = attachments.firstIndex(where: { $0.id == id }) {
                attachments[i].path = path
                attachments[i].data = nil
            }
        } catch {
            if let i = attachments.firstIndex(where: { $0.id == id }) { attachments[i].error = APIClient.describe(error) }
        }
    }

    func removeAttachment(_ a: Attachment) { attachments.removeAll { $0.id == a.id } }

    // MARK: Persistence

    /// At most one write per saveInterval while events flow; stop() and
    /// backgrounding write immediately.
    private func schedulePersist() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.saveInterval)
            guard !Task.isCancelled else { return }
            self?.persistNow()
        }
    }

    /// Hands a snapshot (copy-on-write, O(1) here) to the cache queue, which
    /// merges deltas, keeps the newest events and encodes off the main actor.
    func persistNow() {
        saveTask?.cancel()
        saveTask = nil
        // Nothing loaded yet (stopped mid-open): keep whatever is on disk.
        guard !rawEvents.isEmpty else { return }
        DiskCache.saveEventTail(session.id, events: rawEvents, lastSeq: seenSeq, limit: Self.cacheLimit)
    }
}
