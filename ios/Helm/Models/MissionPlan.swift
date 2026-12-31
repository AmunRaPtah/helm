import Foundation

/// Models for the Today page (PROTOCOL.md "Today, hand-offs, search and calendar").
/// Decoded like the rest of Mission: every field optional or defaulted, unknown
/// values kept as they came.

/// The chat a to-do, a decision or a track was handed to.
struct MissionChat: Hashable {
    var id: String
    var state: SessionState
    var title: String
    var updated: Double?
    var harness: String

    init?(json j: JSONValue?) {
        guard let j, let id = j["id"]?.nonEmptyString else { return nil }
        self.id = id
        state = SessionState(lenient: j["state"]?.string)
        title = j["title"]?.string ?? ""
        updated = j["updated"]?.double
        harness = j["harness"]?.string ?? ""
    }

    /// A chat that was just started from here, before the next build names it.
    init(session s: Session) {
        id = s.id
        state = s.state
        title = s.title
        updated = s.updated
        harness = s.harness
    }

    var isWorking: Bool { state == .running || state == .starting }
}

/// GET /mission/plan: what to do today, what waits on a decision, what agents are
/// doing, and the weeks ahead.
struct MissionPlan {
    /// A row handed to an agent, with the chat it went to. `item` is a row id, or
    /// "t:" and a track id for a chat started on a track.
    struct Agent: Identifiable, Hashable {
        var item: String
        var title: String
        var answer: String
        var started: Double?
        var chat: MissionChat
        var id: String { item }

        init?(json j: JSONValue) {
            guard let chat = MissionChat(json: j["chat"]) else { return nil }
            self.chat = chat
            item = j["item"]?.nonEmptyString ?? chat.id
            title = j["title"]?.nonEmptyString ?? chat.title
            answer = j["answer"]?.string ?? ""
            started = j["started"]?.double
        }

        var trackId: String? { item.hasPrefix("t:") ? String(item.dropFirst(2)) : nil }
    }

    /// Something that happened in the last two days.
    struct Move: Hashable {
        var at: Double
        var text: String
        var kind: String
        var track: String?
        var name: String

        init?(json j: JSONValue) {
            guard let t = j["text"]?.nonEmptyString else { return nil }
            text = t
            at = j["at"]?.double ?? 0
            kind = j["kind"]?.string ?? ""
            track = j["track"]?.nonEmptyString
            name = j["name"]?.nonEmptyString ?? "Other"
        }
    }

    /// Moves under one name, newest first.
    struct MoveGroup: Identifiable, Hashable {
        var name: String
        var track: String?
        var moves: [Move]
        var id: String { name }
    }

    /// One thing on a day of the agenda. A milestone's `id` is a track id.
    struct DayItem: Hashable {
        var id: String
        var title: String
        var kind: String
        var who: String
        var priority: MissionPriority
        var track: String?

        init?(json j: JSONValue) {
            guard let id = j["id"]?.nonEmptyString else { return nil }
            self.id = id
            title = j["title"]?.string ?? ""
            kind = j["kind"]?.string ?? ""
            who = j["who"]?.string ?? ""
            priority = MissionPriority(rawValue: j["priority"]?.string ?? "") ?? .medium
            track = j["track"]?.nonEmptyString
        }

        var isMilestone: Bool { kind == "milestone" }
    }

    struct Day: Identifiable, Hashable {
        var date: String
        var left: Int
        var items: [DayItem]
        var id: String { date }

        init?(json j: JSONValue) {
            guard let d = j["date"]?.nonEmptyString else { return nil }
            date = d
            items = (j["items"]?.array ?? []).compactMap(DayItem.init(json:))
            left = j["left"]?.int ?? MissionDate.daysFromToday(d) ?? 0
        }
    }

    /// Applications sent against the goal, and how fast they are going out.
    struct Pace: Hashable {
        var submitted: Int
        var goal: Int
        var thisWeek: Int
        var lastWeek: Int
        /// nil when there is no pace to go by or the goal is met.
        var weeksLeft: Int?
        var waiting: Int

        init?(json j: JSONValue?) {
            guard let j, case .object = j else { return nil }
            submitted = j["submitted"]?.int ?? 0
            goal = j["goal"]?.int ?? 0
            thisWeek = j["this_week"]?.int ?? 0
            lastWeek = j["last_week"]?.int ?? 0
            weeksLeft = j["weeks_left"]?.int
            waiting = j["waiting"]?.int ?? 0
        }
    }

    /// Where a row sat, so a failed action can put it back.
    struct Spot {
        let bucket: Int
        let index: Int
    }

    var generated: Double
    var stale: Bool
    var building: Bool
    var errors: [String: String]
    var headline: String
    var focus: [AttentionItem]
    var week: [AttentionItem]
    var later: [AttentionItem]
    var decisions: [AttentionItem]
    var agents: [Agent]
    var moved: [Move]
    var days: [Day]
    var opps: Pace?
    var jobs: Pace?
    /// Minutes of work in `focus`, and how many of its rows have no estimate.
    var loadMinutes: Int
    var loadUnknown: Int
    var held: Int
    var hidden: Int

    init(json j: JSONValue) {
        generated = j["generated"]?.double ?? 0
        stale = j["stale"]?.bool ?? false
        building = j["building"]?.bool ?? false
        var errs: [String: String] = [:]
        if case .object(let o)? = j["errors"] {
            for (k, v) in o { if let s = v.string, !s.isEmpty { errs[k] = s } }
        }
        errors = errs
        headline = j["headline"]?.string ?? ""
        focus = Self.rows(j["focus"])
        week = Self.rows(j["week"])
        later = Self.rows(j["later"])
        decisions = Self.rows(j["decisions"])
        agents = (j["agents"]?.array ?? []).compactMap(Agent.init(json:))
        moved = (j["moved"]?.array ?? []).compactMap(Move.init(json:))
        days = (j["days"]?.array ?? []).compactMap(Day.init(json:)).filter { !$0.items.isEmpty }
        opps = Pace(json: j["pace"]?["opps"])
        jobs = Pace(json: j["pace"]?["jobs"])
        loadMinutes = j["load"]?["minutes"]?.int ?? 0
        loadUnknown = j["load"]?["unknown"]?.int ?? 0
        held = j["counts"]?["held"]?.int ?? 0
        hidden = j["counts"]?["hidden"]?.int ?? 0
    }

    private static func rows(_ j: JSONValue?) -> [AttentionItem] {
        (j?.array ?? []).compactMap(AttentionItem.init(json:))
    }

    var generatedDate: Date? { generated > 0 ? Date(timeIntervalSince1970: generated) : nil }

    /// Server flag, or old enough on this device (cached offline) to be past the
    /// server's 45-minute threshold.
    func isStale(now: Date = Date()) -> Bool {
        guard let d = generatedDate else { return true }
        return stale || now.timeIntervalSince(d) > 45 * 60
    }

    /// Nothing to do, nothing to decide and nothing running.
    var isClear: Bool {
        focus.isEmpty && week.isEmpty && later.isEmpty && decisions.isEmpty && agents.isEmpty
    }

    var movedGroups: [MoveGroup] {
        var out: [MoveGroup] = []
        for m in moved {
            if let i = out.firstIndex(where: { $0.name == m.name }) {
                out[i].moves.append(m)
            } else {
                out.append(MoveGroup(name: m.name, track: m.track, moves: [m]))
            }
        }
        return out
    }

    // MARK: Rows

    private static var buckets: [WritableKeyPath<MissionPlan, [AttentionItem]>] {
        [\.focus, \.week, \.later, \.decisions]
    }

    var allRows: [AttentionItem] { focus + decisions + week + later }

    func row(_ id: String) -> AttentionItem? { allRows.first { $0.id == id } }

    /// Takes a row off the page. Returns where it was.
    @discardableResult
    mutating func remove(_ id: String) -> Spot? {
        for (n, bucket) in Self.buckets.enumerated() {
            if let i = self[keyPath: bucket].firstIndex(where: { $0.id == id }) {
                self[keyPath: bucket].remove(at: i)
                return Spot(bucket: n, index: i)
            }
        }
        return nil
    }

    mutating func insert(_ item: AttentionItem, at spot: Spot) {
        let all = Self.buckets
        guard row(item.id) == nil, all.indices.contains(spot.bucket) else { return }
        let bucket = all[spot.bucket]
        self[keyPath: bucket].insert(item, at: min(spot.index, self[keyPath: bucket].count))
    }

    /// Marks a row as handed to this chat until the next build says so itself.
    mutating func setChat(_ chat: MissionChat, on id: String) {
        for bucket in Self.buckets {
            if let i = self[keyPath: bucket].firstIndex(where: { $0.id == id }) {
                self[keyPath: bucket][i].chat = chat
            }
        }
    }
}

/// One result of GET /mission/search.
struct MissionHit: Identifiable, Hashable {
    /// todo | decision | track | opp | paper | dossier | held | note | source, or anything newer.
    var type: String
    var title: String
    var itemId: String?
    var sub: String
    var due: String?
    var url: String
    var path: String?
    var folder: String?
    var track: String?
    var area: String?
    var book: String?
    /// Place in the answer, which is already best first.
    var id: Int

    init?(json j: JSONValue, index: Int) {
        guard let t = j["title"]?.string else { return nil }
        title = t
        id = index
        type = j["type"]?.string ?? ""
        itemId = j["id"]?.nonEmptyString
        sub = j["sub"]?.string ?? ""
        due = j["due"]?.nonEmptyString
        url = j["url"]?.string ?? ""
        path = j["path"]?.nonEmptyString
        folder = j["folder"]?.nonEmptyString
        track = j["track"]?.nonEmptyString
        area = j["area"]?.nonEmptyString
        book = j["book"]?.nonEmptyString
    }

    static func list(_ j: JSONValue) -> [MissionHit] {
        (j["hits"]?.array ?? []).enumerated().compactMap { MissionHit(json: $1, index: $0) }
    }

    /// The order groups are shown in. Types this build doesn't know come last.
    static let order = ["todo", "decision", "track", "opp", "paper", "dossier", "note", "source", "held"]

    static func groupTitle(_ type: String) -> String {
        switch type {
        case "todo": return "To-dos"
        case "decision": return "Decisions"
        case "track": return "Tracks"
        case "opp": return "Applications and jobs"
        case "paper": return "Papers"
        case "dossier": return "Dossiers"
        case "note": return "Notes"
        case "source": return "Sources"
        case "held": return "Held back"
        default: return "Other"
        }
    }

    var icon: String {
        switch type {
        case "todo": return "checklist"
        case "decision": return "questionmark.bubble"
        case "track": return "flask"
        case "opp": return area == "job" ? "briefcase" : "sparkles"
        case "paper": return "doc.text"
        case "dossier": return "folder"
        case "note": return "note.text"
        case "source": return "doc.text.magnifyingglass"
        case "held": return "tray"
        default: return "circle"
        }
    }
}

/// GET /mission/calendar: where a calendar app can subscribe.
struct MissionCalendar: Hashable {
    var url: String
    var webcal: String

    init?(json j: JSONValue) {
        guard let w = j["webcal"]?.nonEmptyString ?? j["url"]?.nonEmptyString else { return nil }
        webcal = w
        url = j["url"]?.nonEmptyString ?? w
    }
}
