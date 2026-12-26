import Foundation

enum SessionState: String, Codable {
    case starting, idle, running, exited, unknown

    init(lenient raw: String?) {
        self = raw.flatMap { SessionState(rawValue: $0.lowercased()) } ?? .unknown
    }
}

enum PermissionMode: String, CaseIterable, Identifiable, Codable {
    case bypass, acceptEdits, `default`, plan
    var id: String { rawValue }

    var label: String {
        switch self {
        case .bypass: return "Bypass"
        case .acceptEdits: return "Accept edits"
        case .default: return "Ask"
        case .plan: return "Plan"
        }
    }

    var symbol: String {
        switch self {
        case .bypass: return "bolt.shield"
        case .acceptEdits: return "pencil.and.outline"
        case .default: return "hand.raised"
        case .plan: return "list.bullet.clipboard"
        }
    }
}

/// The tool call a running chat is on.
struct SessionStep: Codable, Hashable {
    var name: String
    var input: String
}

/// Session object from PROTOCOL.md. Only `id` is required; every other field
/// falls back to a sensible default if missing or mistyped.
struct Session: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var harness: String
    var profile: String?
    var model: String?
    var cwd: String
    var permission: String
    var state: SessionState
    var created: Double
    var updated: Double
    var lastSeq: Int
    var nativeSessionId: String?
    var tmux: String
    /// "pc" when the agent runs on the Windows PC; nil/"box" otherwise.
    var host: String?
    /// Grouping label (the Mission theme of the project folder, or "General").
    var category: String?
    /// "auto" (model-written), "fallback", "user" (renamed by hand) or nil.
    var titleSource: String?
    var pinned: Bool
    var archived: Bool
    /// Last thing said, one plain line. Only the list endpoint sends it.
    var preview: String?
    /// What a running chat is doing. Only the list endpoint sends it.
    var step: SessionStep?

    init?(json: JSONValue) {
        guard let id = json["id"]?.string, !id.isEmpty else { return nil }
        self.id = id
        title = json["title"]?.string ?? ""
        harness = json["harness"]?.string ?? "unknown"
        profile = json["profile"]?.string
        model = json["model"]?.string
        cwd = json["cwd"]?.string ?? ""
        permission = json["permission"]?.string ?? "bypass"
        state = SessionState(lenient: json["state"]?.string)
        created = json["created"]?.double ?? 0
        updated = json["updated"]?.double ?? created
        lastSeq = json["last_seq"]?.int ?? 0
        nativeSessionId = json["native_session_id"]?.string
        tmux = json["tmux"]?.string ?? "hx-\(id)"
        host = json["host"]?.string ?? json["meta"]?["host"]?.string
        let cat = json["category"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        category = (cat?.isEmpty ?? true) ? nil : cat
        titleSource = json["title_source"]?.string
        pinned = json["pinned"] == .bool(true)
        archived = json["archived"] == .bool(true)
        preview = json["preview"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        step = json["step"]?["name"]?.string.map { SessionStep(name: $0, input: json["step"]?["input"]?.string ?? "") }
    }

    init(from decoder: Decoder) throws {
        let v = try JSONValue(from: decoder)
        guard let s = Session(json: v) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "session without id"))
        }
        self = s
    }

    enum CodingKeys: String, CodingKey {
        case id, title, harness, profile, model, cwd, permission, state, created, updated, tmux, host, category
        case pinned, archived, preview, step
        case titleSource = "title_source"
        case lastSeq = "last_seq"
        case nativeSessionId = "native_session_id"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(harness, forKey: .harness)
        try c.encodeIfPresent(profile, forKey: .profile)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encode(cwd, forKey: .cwd)
        try c.encode(permission, forKey: .permission)
        try c.encode(state.rawValue, forKey: .state)
        try c.encode(created, forKey: .created)
        try c.encode(updated, forKey: .updated)
        try c.encode(lastSeq, forKey: .lastSeq)
        try c.encodeIfPresent(nativeSessionId, forKey: .nativeSessionId)
        try c.encode(tmux, forKey: .tmux)
        try c.encodeIfPresent(host, forKey: .host)
        try c.encodeIfPresent(category, forKey: .category)
        try c.encodeIfPresent(titleSource, forKey: .titleSource)
        try c.encode(pinned, forKey: .pinned)
        try c.encode(archived, forKey: .archived)
        try c.encodeIfPresent(preview, forKey: .preview)
        try c.encodeIfPresent(step, forKey: .step)
    }

    /// Said before every delete: it cannot be undone.
    static let deleteWarning = "This permanently removes the chat and its history from the server. Project files are kept."

    var isPC: Bool { host == "pc" || harness == "pc" }

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "New chat" : t
    }

    var cwdBasename: String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? cwd : name
    }

    /// Working directory with the home folder shortened: "~/projects/helm".
    var shortCwd: String {
        guard let r = cwd.range(of: #"^(/root|/home/[^/]+|/Users/[^/]+|[A-Za-z]:[\\/]Users[\\/][^\\/]+)(?=$|[\\/])"#,
                                options: .regularExpression) else { return cwd }
        return "~" + cwd[r.upperBound...]
    }

    /// Agent and model as people say them: "Claude Opus 5.6", "Codex gpt-5.4".
    var agentLabel: String {
        let agent = HarnessStyle.of(harness).shortName
        guard var m = model?.trimmingCharacters(in: .whitespaces), !m.isEmpty, m.lowercased() != "default" else { return agent }
        guard ["claude", "pc"].contains(harness.lowercased()) else { return "\(agent) \(m)" }
        if let bracket = m.firstIndex(of: "[") { m = String(m[..<bracket]) }
        var words: [String] = []
        var version: [String] = []
        for part in m.split(separator: "-") where part.lowercased() != "claude" {
            if part.allSatisfy(\.isNumber) {
                if part.count < 5 { version.append(String(part)) } // longer is a release date
            } else {
                words.append(part.prefix(1).uppercased() + part.dropFirst())
            }
        }
        if !version.isEmpty { words.append(version.joined(separator: ".")) }
        return ([agent] + words).joined(separator: " ")
    }

    var updatedDate: Date { Date(timeIntervalSince1970: updated) }
    var createdDate: Date { Date(timeIntervalSince1970: created > 0 ? created : updated) }
    var categoryName: String { category ?? "General" }
    /// The server will still replace this title (no model-written or hand-set title yet).
    var awaitsAutoTitle: Bool { titleSource != "auto" && titleSource != "user" }
    var tmuxAttachCommand: String { "tmux attach -t \(tmux)" }
}
