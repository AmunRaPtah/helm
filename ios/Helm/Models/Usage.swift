import Foundation

/// How much of an agent's allowance is used, from `GET /usage`.
struct HarnessUsage: Hashable {
    struct Window: Hashable, Identifiable {
        var id: String
        var name: String
        /// 0 to 1.
        var used: Double
        var resetsAt: Double?

        var percent: Int { Int((min(1, max(0, used)) * 100).rounded()) }
        var resetDate: Date? { resetsAt.map { Date(timeIntervalSince1970: $0) } }
    }

    var windows: [Window]
    var note: String?
    /// Nothing will run until the account is topped up.
    var blocked: Bool

    var weekly: Window? { windows.first { $0.id == "week" } }
    /// The rolling 5-hour window.
    var session: Window? { windows.first { $0.id == "session" } }

    init(json: JSONValue) {
        windows = (json["windows"]?.array ?? []).compactMap { w in
            guard let id = w["id"]?.string, let used = w["used"]?.double else { return nil }
            return Window(id: id, name: w["name"]?.string ?? id, used: used, resetsAt: w["resets_at"]?.double)
        }
        note = json["note"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        blocked = json["blocked"]?.bool ?? false
    }
}
