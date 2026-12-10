import Foundation

/// Mission dashboard endpoints (helmd mission.py). See PROTOCOL.md "Mission (box-wide dashboard)".
/// These return the raw JSON so MissionStore can cache exactly what the server sent.
extension APIClient {
    func missionSummary() async throws -> JSONValue {
        try await request("GET", "/mission/summary")
    }

    /// Everything: summary plus projects, opps, papers, dossiers, tasks (~170 KB).
    func mission() async throws -> JSONValue {
        var req = try makeRequest("GET", "/mission", query: [], auth: true)
        req.timeoutInterval = 45
        return try await perform(req, body: nil)
    }

    /// Starts a rebuild (~40 s). Returns {ok, building}.
    @discardableResult
    func missionRefresh() async throws -> JSONValue {
        try await request("POST", "/mission/refresh")
    }

    /// action: dismiss | snooze | restore | restore-all. days (1-90) only applies to snooze.
    func missionAttention(_ id: String, action: String, days: Int? = nil) async throws {
        var query: [URLQueryItem] = []
        if let days { query.append(URLQueryItem(name: "days", value: String(days))) }
        _ = try await request("POST", "/mission/attention/\(encode(id))/\(action)", query: query)
    }
}
