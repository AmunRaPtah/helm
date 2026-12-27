import Foundation

// MARK: - Graph

/// GET /mission/graph: tracks, live applications and notes, and what ties them together.
struct MissionGraph {
    struct Node: Identifiable, Hashable {
        var id: String
        var label: String
        var type: String
        var theme: String
        var last: Double?
        var info: String
        var status: TrackStatus?
        /// Track id, for `track` nodes.
        var ref: String?
        var path: String?
    }
    struct Edge: Hashable {
        var a: String
        var b: String
        var why: String
        /// Set on links the user drew, which are the ones that can be removed.
        var linkId: String?
        var mine: Bool

        func other(_ id: String) -> String? { a == id ? b : (b == id ? a : nil) }
    }
    struct Suggestion: Identifiable, Hashable {
        var a: String
        var b: String
        var why: String
        var id: String { a + "\u{0}" + b }
    }

    var nodes: [Node]
    var edges: [Edge]
    var suggested: [Suggestion]

    init(json j: JSONValue) {
        var seen = Set<String>()
        let ns = (j["nodes"]?.array ?? []).compactMap { n -> Node? in
            guard let id = n["id"]?.nonEmptyString, seen.insert(id).inserted else { return nil }
            return Node(id: id, label: n["label"]?.nonEmptyString ?? id, type: n["type"]?.string ?? "",
                        theme: n["theme"]?.nonEmptyString ?? "Notes", last: n["last"]?.double, info: n["info"]?.string ?? "",
                        status: n["status"]?.string.flatMap(TrackStatus.init(rawValue:)),
                        ref: n["ref"]?.nonEmptyString, path: n["path"]?.nonEmptyString)
        }
        let known = Set(ns.map(\.id))
        nodes = ns
        edges = (j["edges"]?.array ?? []).compactMap { e in
            guard let a = e["a"]?.string, let b = e["b"]?.string, a != b,
                  known.contains(a), known.contains(b) else { return nil }
            return Edge(a: a, b: b, why: e["why"]?.string ?? "", linkId: e["id"]?.nonEmptyString,
                        mine: e["mine"]?.bool ?? false)
        }
        suggested = (j["suggested"]?.array ?? []).compactMap { s in
            guard let a = s["a"]?.string, let b = s["b"]?.string,
                  known.contains(a), known.contains(b) else { return nil }
            return Suggestion(a: a, b: b, why: s["why"]?.string ?? "")
        }
    }

    func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

    /// Connections of a node, the user's own first, then by the other end's name.
    func neighbours(of id: String) -> [(edge: Edge, node: Node)] {
        let byId = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        return edges.compactMap { e in e.other(id).flatMap { byId[$0] }.map { (edge: e, node: $0) } }
            .sorted { l, r in
                l.edge.mine != r.edge.mine ? l.edge.mine
                    : l.node.label.localizedCaseInsensitiveCompare(r.node.label) == .orderedAscending
            }
    }
}
