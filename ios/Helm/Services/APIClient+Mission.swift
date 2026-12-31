import Foundation

/// Mission endpoints (helmd mission.py). See PROTOCOL.md "Mission (command centre)".
/// These return the raw JSON so MissionStore can cache exactly what the server sent.
extension APIClient {
    func missionSummary() async throws -> JSONValue {
        try await request("GET", "/mission/summary")
    }

    /// Everything: summary plus tracks, applications, held to-dos, papers and dossiers (~450 KB).
    func mission() async throws -> JSONValue {
        var req = try makeRequest("GET", "/mission", query: [], auth: true)
        req.timeoutInterval = 45
        return try await perform(req, body: nil)
    }

    /// Starts a rebuild (usually under 30 s). Returns {ok, building}.
    @discardableResult
    func missionRefresh() async throws -> JSONValue {
        try await request("POST", "/mission/refresh")
    }

    /// action: dismiss | snooze | keep | unkeep | restore | restore-all. days (1-90) only applies to snooze.
    func missionAttention(_ id: String, action: String, days: Int? = nil) async throws {
        var query: [URLQueryItem] = []
        if let days { query.append(URLQueryItem(name: "days", value: String(days))) }
        _ = try await request("POST", "/mission/attention/\(encode(id))/\(action)", query: query)
    }

    /// The Today page in one call: focus, decisions, agents, agenda, pace.
    func missionPlan() async throws -> JSONValue {
        try await request("GET", "/mission/plan")
    }

    /// Hands a to-do to an agent. Returns the chat: a new one, or the one it already has.
    func missionStart(_ id: String) async throws -> Session {
        try missionChat(try await request("POST", "/mission/attention/\(encode(id))/start", body: .object([:])))
    }

    /// Answers a decision. The chat records the answer and carries on; the row leaves the list.
    func missionAnswer(_ id: String, text: String) async throws -> Session {
        try missionChat(try await request("POST", "/mission/attention/\(encode(id))/answer",
                                          body: .object(["text": .string(text)])))
    }

    /// Puts an agent on a track's next step. While that chat runs, returns it again.
    func missionTrackStart(_ id: String) async throws -> Session {
        try missionChat(try await request("POST", "/mission/tracks/\(encode(id))/start", body: .object([:])))
    }

    private func missionChat(_ v: JSONValue) throws -> Session {
        if let s = v["session"].flatMap(Session.init(json:)) { return s }
        throw APIError.decoding(v["error"]?.nonEmptyString ?? "the box sent no chat")
    }

    /// Every word must match. Best first.
    func missionSearch(_ q: String) async throws -> [MissionHit] {
        MissionHit.list(try await request("GET", "/mission/search", query: [URLQueryItem(name: "q", value: q)]))
    }

    /// The address of the calendar feed. It carries its own key, so a calendar app can subscribe.
    func missionCalendar() async throws -> MissionCalendar {
        try calendarAddress(try await request("GET", "/mission/calendar"))
    }

    /// Replaces the key: the old address stops working.
    func missionCalendarReset() async throws -> MissionCalendar {
        try calendarAddress(try await request("POST", "/mission/calendar/reset"))
    }

    private func calendarAddress(_ v: JSONValue) throws -> MissionCalendar {
        if let c = MissionCalendar(json: v) { return c }
        throw APIError.decoding("the box sent no calendar address")
    }

    func missionGraph() async throws -> JSONValue {
        try await request("GET", "/mission/graph")
    }

    /// Connects two graph nodes, or with `reject` hides that suggestion for good.
    func missionLink(_ a: String, _ b: String, note: String? = nil, reject: Bool = false) async throws -> JSONValue {
        var body: [String: JSONValue] = ["a": .string(a), "b": .string(b)]
        if let note, !note.isEmpty { body["note"] = .string(note) }
        if reject { body["reject"] = .bool(true) }
        return try await request("POST", "/mission/links", body: .object(body))
    }

    func missionUnlink(_ id: String) async throws {
        _ = try await request("DELETE", "/mission/links/\(encode(id))")
    }
}
