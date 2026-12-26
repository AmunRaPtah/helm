import Foundation

/// What a tool call is doing, for wording and icons.
enum ToolKind: Equatable {
    case terminal, read, edit, search, web, agent, todo, other

    static func of(_ name: String) -> ToolKind {
        let n = name.lowercased()
        if n.contains("todo") || n.contains("work_state") { return .todo }
        if n.contains("bash") || n.contains("shell") || n.contains("exec") || n.contains("command") { return .terminal }
        if n.contains("edit") || n.contains("write") || n.contains("patch") { return .edit }
        if n.contains("read") || n.contains("view") { return .read }
        if n.contains("grep") || n.contains("glob") || n.contains("search") || n.contains("find") { return .search }
        if n.contains("web") || n.contains("fetch") || n.contains("http") { return .web }
        if n.contains("task") || n.contains("agent") { return .agent }
        return .other
    }
}

/// Plain-language wording for a step: the agent's own description when it gave
/// one, otherwise derived from the tool and its input.
enum StepText {
    /// "Reading build.py" while it runs, "Read build.py" once it is done.
    static func title(_ call: ToolCallItem, running: Bool) -> String {
        let p = phrase(call)
        return ToolSummary.clip(running ? p.now : p.done, 90)
    }

    /// The exact thing that ran: the shell command, the path, the pattern.
    static func command(_ call: ToolCallItem) -> String {
        let o = ToolSummary.inputObject(call)
        for key in primaryKeys {
            if let v = o?[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { return v }
        }
        if o != nil { return ToolSummary.oneLine(call) }
        return call.input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The rest of the input, readable, or nil when `command` already says it all.
    static func details(_ call: ToolCallItem) -> String? {
        guard let o = ToolSummary.inputObject(call) else { return nil }
        let primary = primaryKeys.first { o[$0]?.string?.isEmpty == false }
        let quiet: Set<String> = ["description", "timeout"]
        let keys = o.keys.sorted().filter { $0 != primary && !quiet.contains($0) }
        guard !keys.isEmpty else { return nil }
        guard keys.contains(where: { o[$0]?.string?.isEmpty == false }) else { return nil }
        return keys.compactMap { key -> String? in
            guard let value = o[key]?.string, !value.isEmpty else { return nil }
            return value.contains("\n") ? "\(key):\n\(value)" : "\(key): \(value)"
        }.joined(separator: "\n\n")
    }

    /// "1:05", "1:02:09".
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Wording

    private struct Phrase {
        let now: String
        let done: String
        init(_ now: String, _ done: String) { self.now = now; self.done = done }
        init(_ same: String) { now = same; done = same }
    }

    private static let primaryKeys = ["command", "cmd", "file_path", "notebook_path", "pattern", "query", "url", "path"]

    private static func quoted(_ s: String) -> String { "\u{201C}\(ToolSummary.clip(s, 48))\u{201D}" }

    private static func phrase(_ call: ToolCallItem) -> Phrase {
        let o = ToolSummary.inputObject(call)
        let name = call.name.lowercased()
        let path = o?["file_path"]?.string ?? o?["path"]?.string ?? o?["notebook_path"]?.string
        let file = path.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
        switch ToolKind.of(call.name) {
        case .terminal:
            if let d = o?["description"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
                return Phrase(d)
            }
            return shell(o?["command"]?.string ?? o?["cmd"]?.string ?? call.input)
        case .read:
            let what = file ?? "files"
            return Phrase("Reading \(what)", "Read \(what)")
        case .edit:
            let what = file ?? "files"
            return name.contains("write") ? Phrase("Writing \(what)", "Wrote \(what)")
                                          : Phrase("Editing \(what)", "Edited \(what)")
        case .search:
            let q = o?["pattern"]?.string ?? o?["query"]?.string ?? ""
            if name.contains("web") {
                let tail = q.isEmpty ? "the web" : "the web for \(quoted(q))"
                return Phrase("Searching \(tail)", "Searched \(tail)")
            }
            if name.contains("glob") {
                let what = q.isEmpty ? "files" : q
                return Phrase("Finding \(what)", "Found \(what)")
            }
            let tail = q.isEmpty ? "the code" : "for \(quoted(q))"
            return Phrase("Searching \(tail)", "Searched \(tail)")
        case .web:
            let host = o?["url"]?.string.flatMap { URL(string: $0)?.host } ?? "a web page"
            return Phrase("Fetching \(host)", "Fetched \(host)")
        case .agent:
            if let d = o?["description"]?.string, !d.isEmpty { return Phrase("Helper: \(d)") }
            return Phrase("Briefing a helper", "Briefed a helper")
        case .todo:
            return Phrase("Updating the plan", "Updated the plan")
        case .other:
            if let skill = o?["skill"]?.string, !skill.isEmpty {
                return Phrase("Loading the \(skill) skill", "Loaded the \(skill) skill")
            }
            var what = call.name
            if name.hasPrefix("mcp__") {
                let parts = call.name.components(separatedBy: "__")
                if parts.count >= 3 { what = "\(parts[1]): \(parts[2])" }
            }
            return Phrase("Using \(what)", "Used \(what)")
        }
    }

    private static func shell(_ raw: String) -> Phrase {
        var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // "cd somewhere && real command": the second part is the interesting one.
        if line.hasPrefix("cd "), let r = line.range(of: "&&") {
            line = String(line[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let first = String(line.prefix { !"|;&\n>".contains($0) })
        let words = first.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
        let args = words.dropFirst().filter { !$0.hasPrefix("-") && !$0.isEmpty }
        func lastFile() -> String? {
            guard let w = args.last, Int(w) == nil else { return nil }
            let f = (w as NSString).lastPathComponent
            return f.isEmpty || f == "." ? nil : f
        }
        switch words.first ?? "" {
        case "cat", "head", "tail", "less", "bat":
            let what = lastFile() ?? "files"
            return Phrase("Reading \(what)", "Read \(what)")
        case "sed" where words.contains("-n"):
            let what = args.count > 1 ? (lastFile() ?? "files") : "files"
            return Phrase("Reading \(what)", "Read \(what)")
        case "ls", "tree":
            let what = lastFile() ?? "the folder"
            return Phrase("Listing \(what)", "Listed \(what)")
        case "find", "fd":
            return Phrase("Finding files", "Found files")
        case "grep", "rg":
            let tail = args.first.map { "for \(quoted($0))" } ?? "the code"
            return Phrase("Searching \(tail)", "Searched \(tail)")
        case "git":
            return Phrase("Running git \(args.first ?? "")".trimmingCharacters(in: .whitespaces),
                          "Ran git \(args.first ?? "")".trimmingCharacters(in: .whitespaces))
        default: break
        }
        let cmd = line.lowercased()
        func has(_ needles: String...) -> Bool { needles.contains { cmd.contains($0) } }
        if has("pytest", "npm test", "go test", "cargo test", "jest", "xcodebuild test", "unittest") {
            return Phrase("Running the tests", "Ran the tests")
        }
        if has("pip install", "npm install", "apt install", "apt-get install", "brew install", "uv add") {
            return Phrase("Installing packages", "Installed packages")
        }
        if cmd.hasPrefix("make") || has("run build", "tsc", "cargo b", "xcodebuild") {
            return Phrase("Building the project", "Built the project")
        }
        if has("docker") { return Phrase("Working with Docker", "Worked with Docker") }
        if has("ssh ", "scp ", "rsync ") { return Phrase("Reaching another machine", "Reached another machine") }
        if has("curl ", "wget ") { return Phrase("Calling the network", "Called the network") }
        if has("python", "node ", "bash ", "./") { return Phrase("Running a script", "Ran a script") }
        return Phrase("Running a command", "Ran a command")
    }
}
