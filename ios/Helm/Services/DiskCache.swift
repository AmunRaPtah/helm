import Foundation

/// JSON files in Application Support/Helm so the app opens instantly offline.
enum DiskCache {
    struct EventLog: Codable {
        var lastSeq: Int
        var events: [HelmEvent]
    }

    private static let queue = DispatchQueue(label: "org.zyco.helm.diskcache", qos: .utility)
    private static let outboxQueue = DispatchQueue(label: "org.zyco.helm.outbox", qos: .userInitiated)

    private static var root: URL? = {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("Helm", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("events", isDirectory: true),
                                                 withIntermediateDirectories: true)
        return dir
    }()

    private static func url(_ name: String) -> URL? { root?.appendingPathComponent(name) }
    private static func eventsURL(_ id: String) -> URL? {
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return root?.appendingPathComponent("events/\(safe).json")
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL?) -> T? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, to url: URL?, on queue: DispatchQueue = DiskCache.queue) {
        guard let url else { return }
        queue.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadSessions() -> [Session] { load([Session].self, from: url("sessions.json")) ?? [] }
    static func saveSessions(_ s: [Session]) { save(s, to: url("sessions.json")) }

    static func loadHarnesses() -> [Harness] { load([Harness].self, from: url("harnesses.json")) ?? [] }
    static func saveHarnesses(_ h: [Harness]) { save(h, to: url("harnesses.json")) }

    /// Messages written without a connection, by chat id.
    static func loadOutbox() -> [String: [PendingMessage]] { load([String: [PendingMessage]].self, from: url("outbox.json")) ?? [:] }
    /// On its own queue: a big chat being cached must not hold up a message.
    static func saveOutbox(_ o: [String: [PendingMessage]]) { save(o, to: url("outbox.json"), on: outboxQueue) }
    /// Returns once every `saveOutbox` so far has been written.
    static func outboxWritten() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            outboxQueue.async { done.resume() }
        }
    }

    static func loadNotebook() -> JSONValue? { load(JSONValue.self, from: url("notebook.json")) }
    static func saveNotebook(_ v: JSONValue) { save(v, to: url("notebook.json")) }
    static func loadNotes() -> [NoteFull] { load([NoteFull].self, from: url("notes.json")) ?? [] }
    static func saveNotes(_ n: [NoteFull]) { save(n, to: url("notes.json")) }
    /// Notes written here that the box does not have yet.
    /// By server address, then note id.
    static func loadNoteDrafts() -> [String: [String: NoteDraft]] {
        guard let u = url("note-drafts.json"), FileManager.default.fileExists(atPath: u.path) else { return [:] }
        if let d = load([String: [String: NoteDraft]].self, from: u) { return d }
        // Unreadable: set it aside, so the next save doesn't write over someone's text.
        try? FileManager.default.moveItem(at: u, to: u.deletingLastPathComponent()
            .appendingPathComponent("note-drafts-unread-\(Int(Date().timeIntervalSince1970)).json"))
        return [:]
    }
    static func saveNoteDrafts(_ d: [String: [String: NoteDraft]]) { save(d, to: url("note-drafts.json"), on: outboxQueue) }

    static func loadMissionSummary() -> JSONValue? { load(JSONValue.self, from: url("mission-summary.json")) }
    static func saveMissionSummary(_ v: JSONValue) { save(v, to: url("mission-summary.json")) }

    static func loadMissionPlan() -> JSONValue? { load(JSONValue.self, from: url("mission-plan.json")) }
    static func saveMissionPlan(_ v: JSONValue) { save(v, to: url("mission-plan.json")) }

    static func loadMission() -> JSONValue? { load(JSONValue.self, from: url("mission.json")) }
    static func saveMission(_ v: JSONValue) { save(v, to: url("mission.json")) }

    static func loadMissionGraph() -> JSONValue? { load(JSONValue.self, from: url("mission-graph.json")) }
    static func saveMissionGraph(_ v: JSONValue) { save(v, to: url("mission-graph.json")) }

    static func loadEvents(_ id: String) -> EventLog? { load(EventLog.self, from: eventsURL(id)) }
    static func saveEvents(_ id: String, _ log: EventLog) { save(log, to: eventsURL(id)) }

    /// Saves the newest `limit` events of a chat. All the work (merging
    /// deltas, trimming, encoding) happens on the cache queue, off the main actor.
    static func saveEventTail(_ id: String, events: [HelmEvent], lastSeq: Int, limit: Int) {
        guard let url = eventsURL(id) else { return }
        queue.async {
            let log = EventLog(lastSeq: lastSeq, events: compactEvents(events).suffix(limit).map(trimmed))
            guard let data = try? JSONEncoder().encode(log) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private static let trimAbove = 6_000
    private static let trimKeep = 2_000

    /// Cuts a long tool payload to its start and end, in the same shape the
    /// server uses for history, so opening it fetches the whole text again.
    private static func trimmed(_ e: HelmEvent) -> HelmEvent {
        let key: String
        switch e.type {
        case "tool_result": key = "output"
        case "tool_call": key = "input"
        default: return e
        }
        guard e.fullLength == nil, e.seq != nil, case .object(var o) = e.raw,
              case .string(let text)? = o[key], text.utf8.count > trimAbove else { return e }
        let n = text.count
        guard n > trimAbove else { return e }
        let note = "\n\n\u{2026} \(n - 2 * trimKeep) characters trimmed \u{2026}\n\n"
        o[key] = .string(String(text.prefix(trimKeep)) + note + String(text.suffix(trimKeep)))
        o["truncated"] = .bool(true)
        o["full_len"] = .number(Double(n))
        return HelmEvent(raw: .object(o))
    }

    /// Drops deltas a final `assistant` superseded and merges runs of deltas of
    /// one message into a single event (text joined, seq/ts of the last), the
    /// same shape as a `compact=1` history load.
    static func compactEvents(_ events: [HelmEvent]) -> [HelmEvent] {
        var finals = Set<String>()
        for e in events where e.type == "assistant" {
            if let id = e.msgId { finals.insert(id) }
        }
        var out: [HelmEvent] = []
        out.reserveCapacity(events.count)
        var pendingText: String?
        for e in events {
            if e.type == "assistant_delta" {
                if let id = e.msgId, finals.contains(id) { continue }
                if let last = out.last, last.type == "assistant_delta", last.msgId == e.msgId,
                   case .object(var o) = last.raw {
                    let text = (pendingText ?? last.text) + e.text
                    pendingText = text
                    o["text"] = .string(text)
                    if o["seq_first"] == nil, let first = last.raw["seq"] { o["seq_first"] = first }
                    if let seq = e.raw["seq"] { o["seq"] = seq }
                    if let ts = e.raw["ts"] { o["ts"] = ts }
                    out[out.count - 1] = HelmEvent(raw: .object(o))
                    continue
                }
            }
            pendingText = nil
            out.append(e)
        }
        return out
    }

    static func deleteEvents(_ id: String) {
        guard let u = eventsURL(id) else { return }
        queue.async { try? FileManager.default.removeItem(at: u) }
    }

    /// Everything that can be fetched again. Unsent messages and notes stay.
    static func clearAll() {
        guard let r = root else { return }
        queue.async {
            try? FileManager.default.removeItem(at: r.appendingPathComponent("events"))
            try? FileManager.default.removeItem(at: r.appendingPathComponent("sessions.json"))
            try? FileManager.default.removeItem(at: r.appendingPathComponent("mission-summary.json"))
            try? FileManager.default.removeItem(at: r.appendingPathComponent("mission.json"))
            try? FileManager.default.removeItem(at: r.appendingPathComponent("mission-plan.json"))
            try? FileManager.default.removeItem(at: r.appendingPathComponent("mission-graph.json"))
            try? FileManager.default.removeItem(at: r.appendingPathComponent("notebook.json"))
            try? FileManager.default.removeItem(at: r.appendingPathComponent("notes.json"))
            try? FileManager.default.createDirectory(at: r.appendingPathComponent("events"), withIntermediateDirectories: true)
        }
    }
}
