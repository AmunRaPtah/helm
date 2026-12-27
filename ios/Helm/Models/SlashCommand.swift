import Foundation

/// One entry of `GET /sessions/{id}/commands`. `name` has no leading slash.
struct SlashCommand: Hashable, Identifiable {
    /// What a tap does.
    enum Run: String {
        /// Sends it as it is.
        case now
        /// Needs words after it: goes into the composer.
        case text
        /// Needs one of `choices`.
        case choices
        /// Opens the model picker.
        case model
    }

    var name: String
    var description: String
    var hint: String
    var group: String
    var run: Run
    var choices: [String]

    var id: String { name }

    init?(json: JSONValue) {
        guard let raw = json["name"]?.string else { return nil }
        self.init(name: raw)
        guard !name.isEmpty else { return nil }
        description = json["description"]?.string ?? ""
        hint = json["hint"]?.string ?? ""
        group = json["group"]?.string ?? group
        choices = json["choices"]?.stringArray ?? []
        run = json["run"]?.string.flatMap(Run.init(rawValue:)) ?? .text
        if run == .choices, choices.isEmpty { run = .text }
    }

    /// From a server that lists names only.
    init(name raw: String) {
        name = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        description = ""
        hint = ""
        group = "Commands"
        run = .text
        choices = []
    }

    /// Matches on the name first, then on what it does.
    static func search(_ all: [SlashCommand], _ query: String) -> [SlashCommand] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        let starts = all.filter { $0.name.lowercased().hasPrefix(q) }
        let inside = all.filter { !$0.name.lowercased().hasPrefix(q) && $0.name.lowercased().contains(q) }
        let about = all.filter { !$0.name.lowercased().contains(q) && $0.description.lowercased().contains(q) }
        return starts + inside + about
    }
}
