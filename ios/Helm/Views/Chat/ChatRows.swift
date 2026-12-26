import Foundation

/// One tool call inside a turn.
struct ActivityStep: Identifiable, Equatable {
    let id: String
    let number: Int
    let call: ToolCallItem
    /// Reasoning the agent did just before this step.
    let thoughts: [String]
    let ts: Double?
}

/// Everything the agent did for one turn, shown as a single card.
struct TurnCard: Equatable {
    enum Phase: Equatable { case live, done, failed, stopped }

    let id: String
    var steps: [ActivityStep] = []
    var phase: Phase = .done
    var startedAt: Double?
    var endedAt: Double?
    /// The start of the turn is on an older page, so counts and time are unknown.
    var isPartial = false
    var isLast = false
    /// False when "Show every tool call" lists the steps on their own.
    var showsSteps = true

    var elapsed: Double? {
        guard !isPartial, let startedAt, let endedAt, endedAt >= startedAt else { return nil }
        return endedAt - startedAt
    }
}

/// A chat-list row: a plain item, a run of system events, a date divider, or
/// the activity card of one turn.
enum ChatRow: Identifiable {
    case item(ChatItem)
    case system(id: String, items: [ChatItem])
    case date(id: String, Date)
    case activity(TurnCard)

    var id: String {
        switch self {
        case .item(let i): return i.id
        case .system(let id, _), .date(let id, _): return id
        case .activity(let turn): return turn.id
        }
    }

    /// What to scroll back to after older history is loaded above. A card is
    /// found by one of its steps, because its own id changes once the start
    /// of its turn is known.
    var anchor: String? {
        switch self {
        case .item(let i): return i.id
        case .activity(let turn): return turn.steps.last?.id
        case .system, .date: return nil
        }
    }

    func contains(anchor: String) -> Bool {
        switch self {
        case .item(let i): return i.id == anchor
        case .activity(let turn): return turn.steps.contains { $0.id == anchor }
        case .system, .date: return false
        }
    }

    /// - Parameters:
    ///   - live: the agent is working right now, so the last turn is open.
    ///   - liveSince: when the session last changed state (server time).
    ///   - hasOlder: more history exists above the first item.
    static func build(_ items: [ChatItem], groupTools: Bool, live: Bool,
                      liveSince: Double?, hasOlder: Bool) -> [ChatRow] {
        var b = RowBuilder(groupTools: groupTools, live: live, liveSince: liveSince, hasOlder: hasOlder)
        for item in items { b.add(item) }
        return b.finish()
    }
}

/// Splits the transcript into turns. A turn starts at a user message, or when
/// the agent carries on by itself after reporting usage (its end-of-turn mark).
private struct RowBuilder {
    let groupTools: Bool
    let live: Bool
    let liveSince: Double?
    let hasOlder: Bool

    /// A quiet stretch longer than this gets a new date divider.
    private static let dateGap: Double = 3600

    private struct Turn {
        var card: TurnCard
        /// Where the card goes: right after the last tool call.
        var slot: Int?
        /// Thinking since the last step, with the row it came before. Joins
        /// the next step, or becomes rows of its own when there is none.
        var thinking: [(item: ChatItem, at: Int)] = []
        var closed = false
        var closedAt: Double?
        var errorAtEnd = false
        var proseAtEnd = false
        var interrupted = false
    }

    private var rows: [ChatRow] = []
    private var turn: Turn?
    private var isFirstTurn = true
    private var lastTs: Double?
    private var dividerDue = false

    init(groupTools: Bool, live: Bool, liveSince: Double?, hasOlder: Bool) {
        self.groupTools = groupTools
        self.live = live
        self.liveSince = liveSince
        self.hasOlder = hasOlder
    }

    mutating func add(_ item: ChatItem) {
        if let ts = item.ts {
            if let last = lastTs, Self.needsDivider(from: last, to: ts) { dividerDue = true }
            lastTs = ts
        }
        switch item.kind {
        case .user:
            closeTurn(isLast: false)
            appendRow(.item(item), for: item)
            open(id: item.id, ts: item.ts, partial: false)
        case .assistant:
            ensureOpen(item)
            appendRow(.item(item), for: item)
            turn?.proseAtEnd = true
            clearEnding(item)
        case .thinking:
            ensureOpen(item)
            if groupTools, turn?.card.steps.isEmpty == false {
                turn?.thinking.append((item, rows.count))
            } else {
                appendRow(.item(item), for: item)
            }
            touch(item.ts)
        case .tool(let call):
            ensureOpen(item)
            addStep(item, call)
        case .system(let s):
            appendSystem(item, s)
        }
    }

    mutating func finish() -> [ChatRow] {
        // The agent started again but has produced nothing yet.
        let restarted = live && turn?.closed == true && (liveSince ?? 0) > (turn?.closedAt ?? .infinity)
        let idle = live && turn == nil
        closeTurn(isLast: !restarted)
        if restarted || idle {
            rows.append(.activity(TurnCard(id: "turn-live", phase: .live, startedAt: liveSince,
                                           isLast: true, showsSteps: groupTools)))
        }
        return Self.mergingSystemRuns(rows)
    }

    // MARK: Pieces

    private mutating func addStep(_ item: ChatItem, _ call: ToolCallItem) {
        guard var t = turn else { return }
        t.card.steps.append(ActivityStep(id: item.id, number: t.card.steps.count + 1, call: call,
                                         thoughts: t.thinking.compactMap { Self.thought($0.item) }, ts: item.ts))
        t.thinking = []
        t.proseAtEnd = false
        turn = t
        clearEnding(item)
        touch(call.resultTs)
        if groupTools {
            turn?.slot = rows.count
        } else {
            appendRow(.item(item), for: item)
        }
    }

    private mutating func appendSystem(_ item: ChatItem, _ s: SystemItem) {
        if s.style == .error {
            turn?.errorAtEnd = true
            touch(item.ts)
            appendRow(.item(item), for: item)
            return
        }
        appendRow(.system(id: "events-" + item.id, items: [item]), for: item)
        if s.style == .usage {
            turn?.closed = true
            turn?.closedAt = item.ts
            touch(item.ts)
        } else if s.text.lowercased().hasPrefix("interrupted") {
            turn?.interrupted = true
            touch(item.ts)
        }
    }

    private mutating func appendRow(_ row: ChatRow, for item: ChatItem) {
        if dividerDue, let ts = item.ts {
            rows.append(.date(id: "date-" + item.id, Date(timeIntervalSince1970: ts)))
            dividerDue = false
        }
        rows.append(row)
    }

    private mutating func open(id: String, ts: Double?, partial: Bool) {
        // A partial turn's first loaded item says nothing about when it began.
        turn = Turn(card: TurnCard(id: "turn-" + id, startedAt: partial ? nil : ts, endedAt: ts,
                                   isPartial: partial, showsSteps: groupTools))
        isFirstTurn = false
    }

    private mutating func ensureOpen(_ item: ChatItem) {
        if let t = turn, !t.closed { return }
        let partial = turn == nil && isFirstTurn && hasOlder
        closeTurn(isLast: false)
        open(id: item.id, ts: item.ts, partial: partial)
    }

    /// New work after an error or an interruption means the turn carried on.
    private mutating func clearEnding(_ item: ChatItem) {
        turn?.errorAtEnd = false
        turn?.interrupted = false
        touch(item.ts)
    }

    private mutating func touch(_ ts: Double?) {
        guard let ts else { return }
        let latest = max(turn?.card.endedAt ?? ts, ts)
        turn?.card.endedAt = latest
    }

    private mutating func closeTurn(isLast: Bool) {
        guard var t = turn else { return }
        turn = nil
        t.card.isLast = isLast
        let brokeOnStep = t.card.steps.last?.call.isError == true && !t.proseAtEnd
        if isLast && live && !t.closed {
            t.card.phase = .live
        } else if t.interrupted {
            t.card.phase = .stopped
        } else if t.errorAtEnd || brokeOnStep {
            t.card.phase = .failed
        } else if !t.closed && !t.proseAtEnd
                    && t.card.steps.contains(where: { $0.call.output == nil && !$0.call.isError }) {
            // The agent went away mid-step without saying how the turn ended.
            t.card.phase = .stopped
        }
        let hasSteps = groupTools && !t.card.steps.isEmpty
        let needsCard = t.card.phase == .live || (isLast && t.card.phase == .failed)
        guard hasSteps || needsCard else { return }
        // Back to front, so earlier positions stay valid. The card's slot comes first of all.
        for thought in t.thinking.reversed() { rows.insert(.item(thought.item), at: thought.at) }
        rows.insert(.activity(t.card), at: t.slot ?? rows.count)
    }

    private static func thought(_ item: ChatItem) -> String? {
        if case .thinking(let text) = item.kind { return text }
        return nil
    }

    private static func mergingSystemRuns(_ rows: [ChatRow]) -> [ChatRow] {
        var out: [ChatRow] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            if case .system(_, let more) = row, case .system(let id, let have)? = out.last {
                out[out.count - 1] = .system(id: id, items: have + more)
            } else {
                out.append(row)
            }
        }
        return out
    }

    private static func needsDivider(from a: Double, to b: Double) -> Bool {
        if b - a > dateGap { return true }
        guard b > a else { return false }
        return !Calendar.current.isDate(Date(timeIntervalSince1970: a), inSameDayAs: Date(timeIntervalSince1970: b))
    }
}
