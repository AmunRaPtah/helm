import Foundation

/// Models for the Mission command centre (PROTOCOL.md "Mission (command centre)").
/// Decoded from JSONValue like the Box models: every field is optional or
/// defaulted, so a payload that grows or drops a key never fails the decode.
/// The raw JSON is what gets cached (JSONValue is Codable).

enum MissionPriority: String, CaseIterable, Identifiable {
    case high, medium, low
    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: return "Urgent"
        case .medium: return "Soon"
        case .low: return "Later"
        }
    }
}

/// A to-do. Rows in Needs you have been checked first: `why` says why it matters,
/// `action` the next move. Rows still on hold also carry a `verdict` and `reason`.
struct AttentionItem: Identifiable, Hashable {
    var id: String
    var kind: String
    var priority: MissionPriority
    var title: String
    var org: String
    var due: String?
    var stage: String?
    var ref: String?
    var body: String?
    var url: String
    /// Track id this belongs to, when the box could place it.
    var track: String?
    var why: String
    var action: String
    var effort: Int?
    var requirements: String
    var openTo: [String]
    var sources: [String]
    var vettedAt: Double?
    var kept: Bool
    var verdict: HeldVerdict?
    var reason: String
    /// "you" or "agent": whether anything in the row's own words stops an agent finishing it.
    var who: String
    /// What is in the way when it is yours ("Video", "Sign-in"). A guess, shown as a hint.
    var blocker: String
    /// The chat this was handed to.
    var chat: MissionChat?
    /// Decisions only: the work list that asked, what that list is for and when it asked.
    var list: String?
    var context: String?
    var asked: Double?

    init?(json j: JSONValue) {
        guard let id = j["id"]?.string, !id.isEmpty else { return nil }
        self.id = id
        kind = j["kind"]?.string ?? ""
        priority = MissionPriority(rawValue: j["priority"]?.string ?? "") ?? .medium
        title = j["title"]?.string ?? ""
        org = j["org"]?.string ?? ""
        due = j["due"]?.nonEmptyString
        stage = j["stage"]?.nonEmptyString
        ref = j["ref"]?.nonEmptyString
        body = j["body"]?.nonEmptyString
        url = j["url"]?.string ?? ""
        track = j["track"]?.nonEmptyString
        why = j["why"]?.string ?? ""
        action = j["action"]?.string ?? ""
        effort = j["effort"]?.int
        requirements = j["requirements"]?.string ?? ""
        openTo = j["open_to"]?.stringArray ?? []
        sources = j["sources"]?.stringArray ?? []
        vettedAt = j["vetted_at"]?.double
        kept = j["kept"]?.bool ?? false
        verdict = j["verdict"]?.string.flatMap(HeldVerdict.init(rawValue:))
        reason = j["reason"]?.string ?? ""
        who = j["who"]?.string ?? ""
        blocker = j["blocker"]?.string ?? ""
        chat = MissionChat(json: j["chat"])
        list = j["list"]?.nonEmptyString
        context = j["context"]?.nonEmptyString
        asked = j["asked"]?.double
    }

    /// Something a session is waiting on the user to decide. `body` is the question.
    var isDecision: Bool { kind == "work" }

    /// Due today or overdue, or a decision: what the tab badge counts.
    var countsForBadge: Bool {
        if isDecision { return true }
        guard let n = due.flatMap(MissionDate.daysFromToday) else { return false }
        return n <= 0
    }

    /// Kinds whose `ref` is an opportunity or job application id.
    private static let oppKinds: Set<String> = ["grants", "jobs", "campaign", "checklist", "opps500"]
    var oppId: String? {
        guard let ref, Self.oppKinds.contains(kind) else { return nil }
        return kind + "|" + ref
    }

    var link: URL? { MissionLink.url(url) }

    var icon: String { Self.icon(for: kind) }

    static func icon(for kind: String) -> String {
        switch kind {
        case "task": return "checklist"
        case "work": return "questionmark.bubble"
        case "ladder": return "stairs"
        case "grants", "opps500", "checklist": return "sparkles"
        case "jobs", "campaign": return "briefcase"
        default: return "circle"
        }
    }
}

/// Why a to-do is not in Needs you.
enum HeldVerdict: String, CaseIterable, Identifiable {
    case checking, hold, stale, duplicate, drop
    var id: String { rawValue }

    var title: String {
        switch self {
        case .checking: return "Being checked"
        case .hold: return "On hold"
        case .stale: return "Out of date"
        case .duplicate: return "Duplicates"
        case .drop: return "Not worth it"
        }
    }

    var icon: String {
        switch self {
        case .checking: return "magnifyingglass"
        case .hold: return "pause.circle"
        case .stale: return "clock.arrow.circlepath"
        case .duplicate: return "square.on.square"
        case .drop: return "xmark.circle"
        }
    }
}

enum MissionLink {
    static func url(_ s: String) -> URL? {
        let u = s.trimmingCharacters(in: .whitespaces)
        guard u.hasPrefix("http") else { return nil }
        return URL(string: u)
    }
}

/// How a line of R&D work is going, worked out on the box from its activity and to-dos.
enum TrackStatus: String, CaseIterable, Identifiable {
    case waiting, drifting, moving, steady, quiet, paused, done
    var id: String { rawValue }

    var title: String {
        switch self {
        case .waiting: return "Waiting on you"
        case .drifting: return "Drifting"
        case .moving: return "Moving"
        case .steady: return "Steady"
        case .quiet: return "Quiet"
        case .paused: return "Paused"
        case .done: return "Done"
        }
    }

    var icon: String {
        switch self {
        case .waiting: return "hand.raised.fill"
        case .drifting: return "exclamationmark.triangle.fill"
        case .moving: return "arrow.up.right"
        case .steady: return "equal"
        case .quiet: return "moon"
        case .paused: return "pause.fill"
        case .done: return "checkmark"
        }
    }

    var needsLook: Bool { self == .waiting || self == .drifting }
}

/// One R&D category in the summary: how many tracks, and how many in each status.
struct TrackTally: Identifiable, Hashable {
    var category: String
    var total: Int
    var status: [String: Int]
    var id: String { category }

    init?(json j: JSONValue) {
        guard let c = j["category"]?.string else { return nil }
        category = c
        total = j["total"]?.int ?? 0
        var s: [String: Int] = [:]
        if case .object(let o)? = j["status"] {
            for (k, v) in o { if let n = v.int { s[k] = n } }
        }
        status = s
    }
}

/// The career numbers behind the home tiles.
struct CareerTally: Hashable {
    var goal: Int
    var submitted: Int
    /// Counted towards the campaign goal; `submitted` also includes older applications.
    var campaignSubmitted: Int
    var waiting: Int
    var due30: Int
    var progress: Int
    var won: Int
    var ladderDone: Int
    var ladderTotal: Int
    var ladderOverdue: Int

    init(json j: JSONValue?) {
        goal = j?["goal"]?.int ?? 0
        submitted = j?["submitted"]?.int ?? 0
        campaignSubmitted = j?["campaign_submitted"]?.int ?? 0
        waiting = j?["waiting"]?.int ?? 0
        due30 = j?["due30"]?.int ?? 0
        progress = j?["progress"]?.int ?? 0
        won = j?["won"]?.int ?? 0
        ladderDone = j?["ladder_done"]?.int ?? 0
        ladderTotal = j?["ladder_total"]?.int ?? 0
        ladderOverdue = j?["ladder_overdue"]?.int ?? 0
    }
}

/// GET /mission/summary (also the header part of GET /mission).
struct MissionSummary {
    var generated: Double
    var stale: Bool
    var building: Bool
    var errors: [String: String]
    var attention: [AttentionItem]
    var attentionHidden: Int
    var urgent: Int
    /// Due today or overdue, plus decisions. Missing from an older box.
    var planBadge: Int?
    /// To-dos kept out of Needs you. The list itself is in the full payload.
    var heldCount: Int
    var tracks: [TrackTally]
    var opps: CareerTally
    var jobs: CareerTally

    init(json j: JSONValue) {
        generated = j["generated"]?.double ?? 0
        stale = j["stale"]?.bool ?? false
        building = j["building"]?.bool ?? false
        var errs: [String: String] = [:]
        if case .object(let o)? = j["errors"] {
            for (k, v) in o { if let s = v.string, !s.isEmpty { errs[k] = s } }
        }
        errors = errs
        let att = (j["attention"]?.array ?? []).compactMap(AttentionItem.init(json:))
        attention = att
        attentionHidden = j["attention_hidden"]?.int ?? 0
        urgent = j["urgent"]?.int ?? att.filter { $0.priority == .high }.count
        planBadge = j["plan"]?["badge"]?.int
        // A count in the summary, the rows themselves in the full payload.
        heldCount = j["held"]?.array?.count ?? j["held"]?.int ?? 0
        tracks = (j["tracks"]?.array ?? []).compactMap(TrackTally.init(json:))
        opps = CareerTally(json: j["career"]?["opps"])
        jobs = CareerTally(json: j["career"]?["jobs"])
    }

    var generatedDate: Date? { generated > 0 ? Date(timeIntervalSince1970: generated) : nil }

    /// Server flag, or old enough on this device (cached offline) to be past the
    /// server's 45-minute threshold.
    func isStale(now: Date = Date()) -> Bool {
        guard let d = generatedDate else { return true }
        return stale || now.timeIntervalSince(d) > 45 * 60
    }
}

/// A track: one line of research, publication or venture work, which may span
/// several folders on the box.
struct MissionTrack: Identifiable, Hashable {
    struct Event: Hashable {
        var at: Double
        var text: String
        var kind: String
    }
    struct Need: Hashable {
        var text: String
        var due: String?
    }

    var id: String
    var name: String
    var category: String
    var theme: String
    var field: String
    var desc: String
    var paths: [String]
    var status: TrackStatus
    var reason: String
    var stage: String
    var stageIndex: Int?
    var stageGuessed: Bool
    var next: String
    var due: String?
    var health: String
    var last: Double?
    /// Activity per week, oldest first.
    var weeks: [Int]
    var commits30: Int
    var live: [String]
    var tasksDone: Int
    var tasksTotal: Int
    var recent: [Event]
    var needs: [Need]
    /// The chat an agent is carrying this track on in.
    var chat: MissionChat?

    init?(json j: JSONValue) {
        let path = j["path"]?.nonEmptyString
        guard let id = j["id"]?.nonEmptyString ?? path else { return nil }
        self.id = id
        name = j["name"]?.nonEmptyString ?? id
        category = j["category"]?.nonEmptyString ?? "Research"
        theme = j["theme"]?.string ?? ""
        field = j["field"]?.string ?? ""
        desc = j["desc"]?.string ?? ""
        let all = j["paths"]?.stringArray ?? []
        paths = all.isEmpty ? [path].compactMap { $0 } : all
        status = TrackStatus(rawValue: j["status"]?.string ?? "") ?? .quiet
        reason = j["reason"]?.string ?? ""
        stage = j["stage"]?.string ?? ""
        stageIndex = j["stage_index"]?.int
        stageGuessed = j["stage_guessed"]?.bool ?? false
        next = j["next"]?.string ?? ""
        due = j["due"]?.nonEmptyString
        health = j["health"]?.string ?? ""
        last = j["last"]?.double
        weeks = (j["weeks"]?.array ?? []).map { $0.int ?? 0 }
        commits30 = j["commits30"]?.int ?? 0
        live = j["live"]?.stringArray ?? []
        tasksDone = j["tasks_done"]?.int ?? 0
        tasksTotal = j["tasks_total"]?.int ?? 0
        recent = (j["recent"]?.array ?? []).compactMap { e in
            guard let t = e["text"]?.nonEmptyString else { return nil }
            return Event(at: e["at"]?.double ?? 0, text: t, kind: e["kind"]?.string ?? "")
        }
        needs = (j["needs"]?.array ?? []).compactMap { n in
            guard let t = n["text"]?.nonEmptyString else { return nil }
            return Need(text: t, due: n["due"]?.nonEmptyString)
        }
        chat = MissionChat(json: j["chat"])
    }

    func matches(_ q: String) -> Bool {
        [name, category, theme, field, desc, stage].contains { $0.localizedCaseInsensitiveContains(q) }
    }
}

/// A project folder on the box that no track claims yet.
struct UnfiledFolder: Identifiable, Hashable {
    var name: String
    var path: String
    var id: String { path }

    init?(json j: JSONValue) {
        guard let p = j["path"]?.nonEmptyString else { return nil }
        path = p
        name = j["name"]?.nonEmptyString ?? (p as NSString).lastPathComponent
    }
}

enum OppStage: String, CaseIterable, Identifiable, Hashable {
    case all, needs, todo, drafted, overdue, missed, submitted
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All open"
        case .needs: return "Needs you"
        case .todo: return "To do"
        case .drafted: return "Drafted"
        case .overdue: return "Overdue"
        case .missed: return "Missed"
        case .submitted: return "Submitted"
        }
    }
}

struct MissionOpp: Identifiable, Hashable {
    var src: String
    var stage: String
    var oppId: String
    var title: String
    var org: String
    var kind: String
    var amount: String
    var deadline: String?
    var deadlineNote: String
    var url: String
    var fit: String
    var score: Double?
    var when: String
    var note: String
    var flags: [String]
    var folder: String?
    var subs: [OppSub]
    var dropped: Bool
    var area: OppArea
    /// Kind of opportunity ("Fellowships", "Events"), the dashboard's grouping.
    var group: String
    /// "", or progress | won | lost.
    var outcome: String
    /// What the application is waiting on, in one sentence.
    var step: String
    var id: String { src + "|" + oppId }

    init?(json j: JSONValue) {
        guard let oid = j["id"]?.string, !oid.isEmpty else { return nil }
        oppId = oid
        src = j["src"]?.string ?? ""
        stage = j["stage"]?.string ?? ""
        title = j["title"]?.string ?? oid
        org = j["org"]?.string ?? ""
        kind = j["kind"]?.string ?? ""
        amount = j["amount"]?.string ?? ""
        deadline = j["deadline"]?.nonEmptyString
        deadlineNote = j["deadline_note"]?.string ?? ""
        url = j["url"]?.string ?? ""
        fit = j["fit"]?.string ?? ""
        score = j["score"]?.double
        when = j["when"]?.string ?? ""
        note = j["note"]?.string ?? ""
        flags = j["flags"]?.array?.compactMap { $0.string } ?? []
        folder = j["folder"]?.nonEmptyString
        subs = (j["subs"]?.array ?? []).compactMap(OppSub.init(json:))
        dropped = j["dropped"]?.bool ?? false
        area = OppArea(rawValue: j["area"]?.string ?? "")
            ?? (["jobs", "campaign"].contains(src) ? .job : .opportunity)
        group = j["group"]?.string ?? ""
        outcome = j["outcome"]?.string ?? ""
        step = j["step"]?.string ?? ""
    }

    var isOpen: Bool { !dropped && stage != "submitted" && stage != "closed" }
    var folderPath: String? { folder.map { "/root/application-career/" + $0 } }
    var link: URL? { MissionLink.url(url) }
    var daysLeft: Int? { deadline.flatMap(MissionDate.daysFromToday) }

    func matches(_ s: OppStage) -> Bool {
        switch s {
        case .all: return isOpen
        case .submitted: return stage == "submitted"
        case .missed: return isOpen && (daysLeft ?? 0) < -14
        default: return !dropped && stage == s.rawValue
        }
    }
}

struct OppSub: Hashable {
    var text: String
    var done: Bool

    init?(json j: JSONValue) {
        if case .string(let t) = j { text = t; done = false; return }
        guard let t = j["text"]?.string else { return nil }
        text = t
        done = j["done"]?.bool ?? false
    }
}

struct MissionPaper: Identifiable, Hashable {
    var title: String
    var path: String
    var project: String
    var stage: String
    var inferred: Bool
    var last: Double?
    var files: Int
    /// Track this manuscript belongs to.
    var track: String?
    var id: String { path + "|" + title }

    init?(json j: JSONValue) {
        guard let path = j["path"]?.string else { return nil }
        self.path = path
        title = j["title"]?.string ?? (path as NSString).lastPathComponent
        project = j["project"]?.string ?? ""
        stage = j["stage"]?.string ?? "Idea"
        inferred = j["inferred"]?.bool ?? false
        last = j["last"]?.double
        files = j["files"]?.int ?? 0
        track = j["track"]?.nonEmptyString
    }
}

struct MissionDossier: Identifiable, Hashable {
    var cat: String
    var name: String
    var path: String
    var files: Int
    var last: Double?
    var id: String { path }

    init?(json j: JSONValue) {
        guard let path = j["path"]?.string else { return nil }
        self.path = path
        cat = j["cat"]?.string ?? "other"
        name = j["name"]?.string ?? (path as NSString).lastPathComponent
        files = j["files"]?.int ?? 0
        last = j["last"]?.double
    }
}

/// GET /mission: the summary plus every list.
struct MissionData {
    var summary: MissionSummary
    var tracks: [MissionTrack]
    var unfiled: [UnfiledFolder]
    var opps: [MissionOpp]
    var held: [AttentionItem]
    var oppsBoard: OppsBoard
    var jobsBoard: JobsBoard
    var papers: [MissionPaper]
    var dossiers: [MissionDossier]
    var stages: [String]
    var categories: [String]

    init(json j: JSONValue) {
        summary = MissionSummary(json: j)
        let tr = (j["projects"]?.array ?? []).compactMap(MissionTrack.init(json:))
        tracks = tr
        unfiled = (j["unfiled"]?.array ?? []).compactMap(UnfiledFolder.init(json:))
        opps = (j["opps"]?.array ?? []).compactMap(MissionOpp.init(json:))
        held = (j["held"]?.array ?? []).compactMap(AttentionItem.init(json:))
        oppsBoard = OppsBoard(json: j["career"]?["opps"])
        jobsBoard = JobsBoard(json: j["career"]?["jobs"])
        papers = (j["papers"]?.array ?? []).compactMap(MissionPaper.init(json:))
        dossiers = (j["dossiers"]?.array ?? []).compactMap(MissionDossier.init(json:))
        stages = j["stages"]?.stringArray ?? []
        let order = j["theme_order"]?.stringArray ?? []
        categories = order + Set(tr.map(\.category)).subtracting(order).sorted()
    }

    func track(_ id: String) -> MissionTrack? { tracks.first { $0.id == id } }
}

/// yyyy-MM-dd deadlines, counted in whole days from today on this device.
enum MissionDate {
    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func date(_ s: String) -> Date? { parser.date(from: String(s.prefix(10))) }

    static func daysFromToday(_ s: String) -> Int? {
        guard let d = date(s) else { return nil }
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: d)).day
    }

    private static let dayMonth: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale.current
        f.dateFormat = "EEE d MMM"
        return f
    }()

    /// A day of the agenda: "Sat 3 Jan, in 3 days".
    static func dayTitle(_ s: String, left: Int) -> String {
        let day = date(s).map { dayMonth.string(from: $0) } ?? s
        switch left {
        case 0: return "\(day), today"
        case 1: return "\(day), tomorrow"
        default: return left > 1 ? "\(day), in \(left) days" : day
        }
    }

    /// "today", "in 3d", "5d ago", or the date itself when far out.
    static func label(_ s: String) -> String {
        guard let n = daysFromToday(s) else { return s }
        switch n {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        case 2...60: return "in \(n)d"
        case -60 ... -2: return "\(-n)d ago"
        default: return String(s.prefix(10))
        }
    }
}

extension JSONValue {
    var nonEmptyString: String? {
        guard let s = string, !s.isEmpty else { return nil }
        return s
    }
}
