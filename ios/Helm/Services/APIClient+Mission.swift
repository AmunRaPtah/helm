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
