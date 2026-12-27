import Foundation

// MARK: - Career

struct CareerWeeks {
    static func read(_ j: JSONValue?) -> [Int] { (j?["weeks"]?.array ?? []).map { $0.int ?? 0 } }
}

/// The Opportunities dashboard.
struct OppsBoard {
    struct Group: Identifiable, Hashable {
        var name: String
        var open: Int
        var submitted: Int
        var waiting: Int
        var won: Int
        var id: String { name }
    }

    var tally: CareerTally
    var open: Int
    var lost: Int
    var groups: [Group]
    var weeks: [Int]

    init(json j: JSONValue?) {
        tally = CareerTally(json: j)
        open = j?["open"]?.int ?? 0
        lost = j?["lost"]?.int ?? 0
        weeks = CareerWeeks.read(j)
        groups = (j?["groups"]?.array ?? []).compactMap { g in
            guard let n = g["name"]?.nonEmptyString else { return nil }
            return Group(name: n, open: g["open"]?.int ?? 0, submitted: g["submitted"]?.int ?? 0,
                         waiting: g["waiting"]?.int ?? 0, won: g["won"]?.int ?? 0)
        }
    }
}

/// The Jobs dashboard: applications, the career ladder, upskilling and freelance work.
struct JobsBoard {
    struct Source: Identifiable, Hashable {
        var name: String
        var count: Int
        var id: String { name }
    }
    struct Step: Identifiable, Hashable {
        var id: Int
        var text: String
        var due: String?
        var done: Bool
        var overdue: Bool
        var decision: Bool
        var proof: String
        var group: String
        var phase: String
    }
    struct Course: Identifiable, Hashable {
        var id: Int
        var title: String
        var cost: String
        var hours: String
        var state: String
        var due: String?
    }
    struct Platform: Identifiable, Hashable {
        var id: Int
        var name: String
        var submitted: Int
        var waiting: Int
        var note: String
        var pay: String
    }
    struct Metric: Identifiable, Hashable {
        var id: Int
        var name: String
        var baseline: String
        var target: String
    }

    var tally: CareerTally
    var drafted: Int
    var matches: Int
    var sources: [Source]
    var weeks: [Int]
    var status: [String]
    var steps: [Step]
    var ladderDone: Int
    var ladderTotal: Int
    var ladderOverdue: Int
    var courses: [Course]
    var platforms: [Platform]
    var metrics: [Metric]

    init(json j: JSONValue?) {
        tally = CareerTally(json: j)
        drafted = j?["drafted"]?.int ?? 0
        matches = j?["matches"]?.int ?? 0
        weeks = CareerWeeks.read(j)
        sources = (j?["sources"]?.array ?? []).compactMap { s in
            s["name"]?.nonEmptyString.map { Source(name: $0, count: s["count"]?.int ?? 0) }
        }
        let l = j?["ladder"]
        status = l?["status"]?.stringArray ?? []
        ladderDone = l?["done"]?.int ?? 0
        ladderTotal = l?["total"]?.int ?? 0
        ladderOverdue = l?["overdue"]?.int ?? 0
        steps = (l?["steps"]?.array ?? []).enumerated().compactMap { i, s in
            guard let t = s["text"]?.nonEmptyString else { return nil }
            return Step(id: i, text: t, due: s["due"]?.nonEmptyString, done: s["done"]?.bool ?? false,
                        overdue: s["overdue"]?.bool ?? false, decision: s["decision"]?.bool ?? false,
                        proof: s["proof"]?.string ?? "", group: s["group"]?.string ?? "",
                        phase: s["phase"]?.nonEmptyString ?? "Steps")
        }
        courses = (j?["upskilling"]?.array ?? []).enumerated().compactMap { i, u in
            guard let t = u["title"]?.nonEmptyString else { return nil }
            return Course(id: i, title: t, cost: u["cost"]?.string ?? "", hours: u["hours"]?.string ?? "",
                          state: u["state"]?.string ?? "", due: u["due"]?.nonEmptyString)
        }
        platforms = (j?["freelance"]?.array ?? []).enumerated().compactMap { i, f in
            guard let n = f["name"]?.nonEmptyString else { return nil }
            return Platform(id: i, name: n, submitted: f["submitted"]?.int ?? 0, waiting: f["waiting"]?.int ?? 0,
                            note: f["note"]?.string ?? "", pay: f["pay"]?.string ?? "")
        }
        metrics = (j?["metrics"]?.array ?? []).enumerated().compactMap { i, m in
            guard let n = m["name"]?.nonEmptyString else { return nil }
            return Metric(id: i, name: n, baseline: m["baseline"]?.string ?? "", target: m["target"]?.string ?? "")
        }
    }

    /// Phases in the order the ladder lists them.
    var phases: [String] {
        var seen = Set<String>()
        return steps.map(\.phase).filter { seen.insert($0).inserted }
    }
}

/// Which career dashboard an application belongs to.
enum OppArea: String, Hashable {
    case opportunity, job
}
