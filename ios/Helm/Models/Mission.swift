import Foundation

/// Models for the Mission dashboard (PROTOCOL.md "Mission (box-wide dashboard)").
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

    init?(json j: JSONValue) {
        guard let id = j["id"]?.string, !id.isEmpty else { return nil }
        self.id = id
        kind = j["kind"]?.string ?? ""
        priority = MissionPriority(rawValue: j["priority"]?.string ?? "") ?? .medium
        title = j["title"]?.string ?? ""
        org = j["org"]?.string ?? ""
        due = j["due"]?.nonEmptyString
        stage = j["stage"]?.string
        ref = j["ref"]?.string
        body = j["body"]?.nonEmptyString
    }

    /// `src:<grants|jobs|campaign|checklist>` summary rows.
    var sourceRef: String? {
        guard let r = ref, r.hasPrefix("src:") else { return nil }
        return String(r.dropFirst(4))
    }

    var icon: String {
        switch kind {
        case "box": return "server.rack"
        case "task": return "checklist"
        case "grants": return "banknote"
        case "jobs": return "briefcase"
        case "campaign": return "paperplane"
        case "checklist": return "list.bullet.rectangle"
        default: return "circle"
        }
    }
}

struct MissionHealth {
    var diskUsedPct: Double?
    var diskFreeGB: Double?
    var memAvailGB: Double?
    var memTotalGB: Double?
    var swapUsedGB: Double?
    var load: Double?
    var cores: Int?
    var containers: Int?
    var services: Int?
    var tmux: Int?
    var failed: [String]

    init(json j: JSONValue?) {
        diskUsedPct = j?["disk_used_pct"]?.double
        diskFreeGB = j?["disk_free_gb"]?.double
        memAvailGB = j?["mem_avail_gb"]?.double
        memTotalGB = j?["mem_total_gb"]?.double
        swapUsedGB = j?["swap_used_gb"]?.double
        load = j?["load"]?.double
        cores = j?["cores"]?.int
        containers = j?["containers"]?.int
        services = j?["services"]?.int
        tmux = j?["tmux"]?.int
        failed = j?["failed"]?.stringArray ?? []
    }

    var memUsedPct: Double? {
        guard let t = memTotalGB, t > 0, let a = memAvailGB else { return nil }
        return (t - a) / t * 100
    }

    /// Load as a percentage of cores (100 = one runnable task per core).
    var loadPct: Double? {
        guard let l = load, let c = cores, c > 0 else { return nil }
        return l / Double(c) * 100
    }
}

struct MissionFunnel: Identifiable {
    struct Step: Identifiable {
        var label: String
        var count: Int
        var id: String { label }
    }
    var name: String
    var steps: [Step]
    var id: String { name }

    var title: String {
        switch name {
        case "grants": return "Grants"
        case "jobs": return "Jobs"
        case "campaign": return "Campaign"
        default: return name.capitalized
        }
    }

    /// The last step is the outcome (Submitted / Applied).
    var outcome: Step? { steps.last }

    static func list(_ j: JSONValue?) -> [MissionFunnel] {
        guard case .object(let o)? = j else { return [] }
        let order = ["grants", "jobs", "campaign"]
        let names = order.filter { o[$0] != nil } + o.keys.filter { !order.contains($0) }.sorted()
        return names.map { (name: String) -> MissionFunnel in
            let steps: [Step] = (o[name]?.array ?? []).compactMap { (pair: JSONValue) -> Step? in
                // [label, count] pairs; tolerate {label, count} objects too.
                if let a = pair.array, a.count >= 2, let l = a[0].string {
                    return Step(label: l, count: a[1].int ?? 0)
                }
                if let l = pair["label"]?.string { return Step(label: l, count: pair["count"]?.int ?? 0) }
                return nil
            }
            return MissionFunnel(name: name, steps: steps)
        }
    }
}

struct MissionCounts {
    var projects: Int?
    var activeWeek: Int?
    var live: Int?
    var oppsOpen: Int?
    var submitted: Int?
    var papers: Int?

    init(json j: JSONValue?) {
        projects = j?["projects"]?.int
        activeWeek = j?["active_week"]?.int
        live = j?["live"]?.int
        oppsOpen = j?["opps_open"]?.int
        submitted = j?["submitted"]?.int
        papers = j?["papers"]?.int
    }
}

/// GET /mission/summary (also the header part of GET /mission).
struct MissionSummary {
    var generated: Double
    var stale: Bool
    var building: Bool
    var buildSeconds: Double?
    var errors: [String: String]
    var attention: [AttentionItem]
    var attentionHidden: Int
    var urgent: Int
    var funnels: [MissionFunnel]
    var goals: [String: Int]
    var health: MissionHealth
    var counts: MissionCounts

    init(json j: JSONValue) {
        generated = j["generated"]?.double ?? 0
        stale = j["stale"]?.bool ?? false
        building = j["building"]?.bool ?? false
        buildSeconds = j["build_seconds"]?.double
        var errs: [String: String] = [:]
        if case .object(let o)? = j["errors"] {
            for (k, v) in o { if let s = v.string, !s.isEmpty { errs[k] = s } }
        }
        errors = errs
        let att = (j["attention"]?.array ?? []).compactMap(AttentionItem.init(json:))
        attention = att
        attentionHidden = j["attention_hidden"]?.int ?? 0
        urgent = j["urgent"]?.int ?? att.filter { $0.priority == .high }.count
        funnels = MissionFunnel.list(j["funnels"])
        var g: [String: Int] = [:]
        if case .object(let o)? = j["goals"] {
            for (k, v) in o { if let n = v.int { g[k] = n } }
        }
        goals = g
        health = MissionHealth(json: j["health"])
        counts = MissionCounts(json: j["counts"])
    }

    var generatedDate: Date? { generated > 0 ? Date(timeIntervalSince1970: generated) : nil }

    /// Server flag, or old enough on this device (cached offline) to be past the
    /// server's 45-minute threshold.
    func isStale(now: Date = Date()) -> Bool {
        guard let d = generatedDate else { return true }
        return stale || now.timeIntervalSince(d) > 45 * 60
    }
}

struct MissionProject: Identifiable, Hashable {
    var name: String
    var path: String
    var theme: String
    var desc: String
    var last: Double?
    var commits: Int
    var commits30: Int
    var git: Bool
    var live: [String]
    var id: String { path }

    init?(json j: JSONValue) {
        guard let path = j["path"]?.string, !path.isEmpty else { return nil }
        self.path = path
        name = j["name"]?.string ?? (path as NSString).lastPathComponent
        theme = j["theme"]?.string ?? "Unsorted"
        desc = j["desc"]?.string ?? ""
        last = j["last"]?.double
        commits = j["commits"]?.int ?? 0
        commits30 = j["commits30"]?.int ?? 0
        git = j["git"]?.bool ?? false
        live = j["live"]?.stringArray ?? []
    }

    var lastDate: Date? { last.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil } }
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
    }


    var isOpen: Bool { !dropped && stage != "submitted" && stage != "closed" }
    var folderPath: String? { folder.map { "/root/application-career/" + $0 } }
    var link: URL? {
        let u = url.trimmingCharacters(in: .whitespaces)
        guard u.hasPrefix("http"), let url = URL(string: u) else { return nil }
        return url
    }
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

struct MissionTask: Identifiable, Hashable {
    var id: String
    var title: String
    var body: String
    var priority: MissionPriority
    var due: String?
    var source: String

    init?(json j: JSONValue) {
        guard let id = j["id"]?.string else { return nil }
        self.id = id
        title = j["title"]?.string ?? id
        body = j["body"]?.string ?? ""
        priority = MissionPriority(rawValue: j["priority"]?.string ?? "") ?? .medium
        due = j["due"]?.nonEmptyString
        source = j["source"]?.string ?? ""
    }
}

/// GET /mission: the summary plus every list.
struct MissionData {
    var summary: MissionSummary
    var projects: [MissionProject]
    var opps: [MissionOpp]
    var papers: [MissionPaper]
    var dossiers: [MissionDossier]
    var tasks: [MissionTask]
    var stages: [String]
    var themeOrder: [String]

    init(json j: JSONValue) {
        summary = MissionSummary(json: j)
        projects = (j["projects"]?.array ?? []).compactMap(MissionProject.init(json:))
        opps = (j["opps"]?.array ?? []).compactMap(MissionOpp.init(json:))
        papers = (j["papers"]?.array ?? []).compactMap(MissionPaper.init(json:))
        dossiers = (j["dossiers"]?.array ?? []).compactMap(MissionDossier.init(json:))
        tasks = (j["tasks"]?.array ?? []).compactMap(MissionTask.init(json:))
        stages = j["stages"]?.stringArray ?? []
        themeOrder = j["theme_order"]?.stringArray ?? []
    }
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

private extension JSONValue {
    var nonEmptyString: String? {
        guard let s = string, !s.isEmpty else { return nil }
        return s
    }
}

extension MissionTask {
    /// The same task as a Needs-you row, for the shared task sheet.
    var asAttention: AttentionItem? {
        var o: [String: JSONValue] = [
            "id": .string(id), "kind": .string("task"), "priority": .string(priority.rawValue),
            "title": .string(title), "body": .string(body),
        ]
        if let due { o["due"] = .string(due) }
        return AttentionItem(json: .object(o))
    }
}
