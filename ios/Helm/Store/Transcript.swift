import Foundation

struct ToolCallItem: Equatable {
    var name: String
    var input: String
    var output: String?
    var isError: Bool
    /// seq of the tool_call / tool_result events, for fetching a trimmed payload in full.
    var callSeq: Int? = nil
    var resultSeq: Int? = nil
    /// Full length when a `compact=1` load cut the payload to head + tail.
    var inputFullLength: Int? = nil
    var outputFullLength: Int? = nil
    /// When the result arrived, seconds since 1970.
    var resultTs: Double? = nil
}

struct SystemItem: Equatable {
    enum Style: Equatable { case info, status, usage, error }
    var text: String
    var style: Style

    /// The agent's note that the user stopped the turn. Older servers said "interrupted".
    var saysStopped: Bool {
        let t = text.lowercased()
        return t.hasPrefix("interrupted") || t.hasPrefix("stopped")
    }
}

struct ChatItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case user(text: String, attachments: [String])
        case assistant(text: String, isFinal: Bool)
        case thinking(text: String)
        case tool(ToolCallItem)
        case system(SystemItem)
    }

    let id: String
    var kind: Kind
    var ts: Double?

    var copyText: String {
        switch kind {
        case .user(let t, _), .assistant(let t, _), .thinking(let t): return t
        case .tool(let c): return [c.name, c.input, c.output ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        case .system(let s): return s.text
        }
    }

    var isUser: Bool { if case .user = kind { return true } else { return false } }
}

/// Folds the event stream into renderable chat items. Unknown event types are
/// ignored; events are applied idempotently by seq.
struct Transcript {
    private(set) var items: [ChatItem] = []
    /// What a turn is waiting for before any output, e.g. "Starting the free GPU, 90s".
    private(set) var progress: String?
    private var index: [String: Int] = [:]
    private(set) var maxSeq = 0
    private(set) var lastState: SessionState?
    private(set) var stateChangedAt: Double?

    init() {}

    /// Rebuilds from a seq-ordered event list (history loads and older pages).
    init(events: [HelmEvent]) {
        for e in events { apply(e) }
    }

    var isEmpty: Bool { items.isEmpty }

    /// Whether the turn this item belongs to is over: a new message, the
    /// end-of-turn mark or an interruption came after it.
    func turnEnded(after id: String) -> Bool {
        for item in items.reversed() {
            if item.id == id { return false }
            switch item.kind {
            case .user: return true
            case .system(let s) where s.style == .usage || s.saysStopped: return true
            default: continue
            }
        }
        return false
    }

    static func messageKey(_ e: HelmEvent) -> String {
        "msg-\(e.msgId ?? "seq-\(e.seq ?? 0)")"
    }

    /// Returns true if anything visible changed.
    @discardableResult
    mutating func apply(_ e: HelmEvent) -> Bool {
        if let s = e.seq {
            if s <= maxSeq { return false }
            maxSeq = s
        }
        let fallbackId = "seq-\(e.seq ?? (items.count + 1_000_000))"
        switch e.type {
        case "status", "assistant", "assistant_delta", "thinking", "tool_call", "error", "system": progress = nil
        default: break
        }

        switch e.type {
        case "user":
            append(ChatItem(id: "user-\(fallbackId)", kind: .user(text: e.text, attachments: e.attachments), ts: e.ts))

        case "assistant_delta":
            let key = "msg-\(e.msgId ?? fallbackId)"
            if let i = index[key], case .assistant(let t, let final) = items[i].kind {
                if final { return false }
                items[i].kind = .assistant(text: t + e.text, isFinal: false)
            } else {
                append(ChatItem(id: key, kind: .assistant(text: e.text, isFinal: false), ts: e.ts))
            }

        case "assistant":
            let key = "msg-\(e.msgId ?? fallbackId)"
            if let i = index[key] {
                items[i].kind = .assistant(text: e.text, isFinal: true)
            } else {
                append(ChatItem(id: key, kind: .assistant(text: e.text, isFinal: true), ts: e.ts))
            }

        case "thinking":
            let key = "think-\(e.msgId ?? fallbackId)"
            if let i = index[key], case .thinking(let t) = items[i].kind {
                // Same msg_id again: a fuller summary replaces, otherwise it's a chunk.
                items[i].kind = .thinking(text: e.text.hasPrefix(t) ? e.text : t + e.text)
            } else {
                append(ChatItem(id: key, kind: .thinking(text: e.text), ts: e.ts))
            }

        case "tool_call":
            let key = "tool-\(e.callId ?? fallbackId)"
            let full = e.truncated ? e.fullLength : nil
            if let i = index[key], case .tool(var c) = items[i].kind {
                c.name = e.name
                c.input = e.input
                c.callSeq = e.seq
                c.inputFullLength = full
                items[i].kind = .tool(c)
            } else {
                append(ChatItem(id: key, kind: .tool(ToolCallItem(name: e.name, input: e.input, output: nil, isError: false,
                                                                 callSeq: e.seq, inputFullLength: full)), ts: e.ts))
            }

        case "tool_result":
            let key = "tool-\(e.callId ?? fallbackId)"
            let full = e.truncated ? e.fullLength : nil
            if let i = index[key], case .tool(var c) = items[i].kind {
                c.output = e.output
                c.isError = e.isError
                c.resultSeq = e.seq
                c.outputFullLength = full
                c.resultTs = e.ts
                items[i].kind = .tool(c)
            } else {
                let name = e.raw["name"]?.string ?? "tool result"
                append(ChatItem(id: key, kind: .tool(ToolCallItem(name: name, input: "", output: e.output, isError: e.isError,
                                                                 resultSeq: e.seq, outputFullLength: full,
                                                                 resultTs: e.ts)), ts: e.ts))
            }

        case "status":
            let state = SessionState(lenient: e.state)
            let prev = lastState
            lastState = state
            stateChangedAt = e.ts
            let detail = (e.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if state == .exited {
                append(system(fallbackId, detail.isEmpty ? "Session exited" : "Exited: \(detail)", .status, e.ts))
            } else if state == .running, !detail.isEmpty {
                progress = detail
            } else if !detail.isEmpty {
                append(system(fallbackId, detail, .status, e.ts))
            } else {
                return prev != state
            }

        case "usage":
            append(system(fallbackId, Self.usageText(e), .usage, e.ts))

        case "error":
            append(system(fallbackId, e.text.isEmpty ? "Error" : e.text, .error, e.ts))

        case "system":
            guard !e.text.isEmpty else { return false }
            append(system(fallbackId, e.text, .info, e.ts))

        default:
            return false
        }
        return true
    }

    // MARK: Live streaming

    /// First delta of a message streamed live: makes sure its row exists and
    /// returns its id and the text it already has. Later deltas of the same
    /// message bypass the transcript (LiveMessage holds them), so the history
    /// isn't re-laid out per token. nil if the message is already final.
    mutating func beginLive(_ e: HelmEvent) -> (id: String, text: String)? {
        if let s = e.seq { maxSeq = max(maxSeq, s) }
        progress = nil
        let key = Self.messageKey(e)
        if let i = index[key] {
            guard case .assistant(let t, let final) = items[i].kind, !final else { return nil }
            return (key, t)
        }
        append(ChatItem(id: key, kind: .assistant(text: "", isFinal: false), ts: e.ts))
        return (key, "")
    }

    func isFinal(_ id: String) -> Bool {
        guard let i = index[id], case .assistant(_, let final) = items[i].kind else { return false }
        return final
    }

    /// Writes live text back into a message that is still not final.
    mutating func setLiveText(_ id: String, _ text: String) {
        guard let i = index[id], case .assistant(let old, false) = items[i].kind, old != text else { return }
        items[i].kind = .assistant(text: text, isFinal: false)
    }

    /// Swaps a trimmed tool payload for the full event fetched on demand.
    mutating func applyFull(_ e: HelmEvent) {
        let key = "tool-\(e.callId ?? "seq-\(e.seq ?? 0)")"
        guard let i = index[key], case .tool(var c) = items[i].kind else { return }
        if e.type == "tool_call" {
            c.input = e.input
            c.inputFullLength = nil
        } else if e.type == "tool_result" {
            c.output = e.output
            c.outputFullLength = nil
        }
        items[i].kind = .tool(c)
    }

    // MARK: Helpers

    private func system(_ id: String, _ text: String, _ style: SystemItem.Style, _ ts: Double?) -> ChatItem {
        ChatItem(id: "sys-\(id)", kind: .system(SystemItem(text: text, style: style)), ts: ts)
    }

    private mutating func append(_ item: ChatItem) {
        if let i = index[item.id] { items[i] = item; return }
        index[item.id] = items.count
        items.append(item)
    }

    static func usageText(_ e: HelmEvent) -> String {
        var parts: [String] = []
        if let i = e.inputTokens { parts.append("\(compact(i)) in") }
        if let o = e.outputTokens { parts.append("\(compact(o)) out") }
        if let c = e.costUSD { parts.append(String(format: "$%.4f", c)) }
        return parts.isEmpty ? "Turn complete" : parts.joined(separator: " · ")
    }

    static func compact(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000) }
        return String(n)
    }
}
