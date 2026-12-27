import Foundation

/// Markdown edits behind the note toolbar. Plain text in and out, so nothing here needs a view.
/// Ranges are UTF-16, as UITextView counts them.
enum NoteFormat {
    enum Kind { case check, bullet, heading }

    struct Change: Equatable {
        let range: NSRange
        let text: String
        /// Where the cursor or selection goes afterwards.
        let selection: NSRange
    }

    private static let item = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:([-*+]) \[[ xX]\] |([-*+]) |(\d{1,6})([.)]) )(.*)$"#)
    private static let marker = try! NSRegularExpression(
        pattern: #"^([ \t]*)((?:[-*+] \[[ xX]\]|[-*+]|\d{1,6}[.)]|#{1,6})(?: |$))?"#)
    private static let box = try! NSRegularExpression(pattern: #"^([ \t]*)[-*+] \[([ xX])\](?: (.*))?$"#)

    /// Return inside a list: starts the next item, or ends the list when the item is empty.
    /// Nil means an ordinary new line.
    static func newline(in text: String, at caret: Int) -> Change? {
        let ns = text as NSString
        let line = contentRange(ns, at: caret)
        let s = ns.substring(with: line) as NSString
        guard let m = item.firstMatch(in: s as String, range: NSRange(location: 0, length: s.length)) else { return nil }
        let rest = m.range(at: 6)
        guard caret >= line.location + rest.location else { return nil }
        if s.substring(with: rest).trimmingCharacters(in: .whitespaces).isEmpty {
            return Change(range: line, text: "", selection: NSRange(location: line.location, length: 0))
        }
        var next = s.substring(with: m.range(at: 1))
        if m.range(at: 2).location != NSNotFound {
            next += s.substring(with: m.range(at: 2)) + " [ ] "
        } else if m.range(at: 3).location != NSNotFound {
            next += s.substring(with: m.range(at: 3)) + " "
        } else {
            next += "\((Int(s.substring(with: m.range(at: 4))) ?? 0) + 1)" + s.substring(with: m.range(at: 5)) + " "
        }
        let insert = "\n" + next
        return Change(range: NSRange(location: caret, length: 0), text: insert,
                      selection: NSRange(location: caret + (insert as NSString).length, length: 0))
    }

    /// Puts a marker on every selected line, or takes it off when they all have it.
    static func toggle(_ kind: Kind, in text: String, selection: NSRange) -> Change {
        eachLine(in: text, selection: selection) { lines in
            let split = lines.map(parts)
            let used = split.filter { !($0.marker.isEmpty && $0.rest.isEmpty) || lines.count == 1 }
            let off = !used.isEmpty && used.allSatisfy { has(kind, $0.marker) }
            return split.map { p in
                if p.marker.isEmpty && p.rest.isEmpty && lines.count > 1 { return p.indent }
                return p.indent + (off ? "" : mark(kind)) + p.rest
            }
        }
    }

    static func indent(_ deeper: Bool, in text: String, selection: NSRange) -> Change {
        eachLine(in: text, selection: selection) { lines in
            lines.map { l in
                if deeper { return "  " + l }
                if l.hasPrefix("\t") { return String(l.dropFirst()) }
                return String(l.dropFirst(min(2, l.prefix { $0 == " " }.count)))
            }
        }
    }

    static func bold(in text: String, selection: NSRange) -> Change {
        let inner = (text as NSString).substring(with: selection)
        if inner.count > 4, inner.hasPrefix("**"), inner.hasSuffix("**") {
            let plain = String(inner.dropFirst(2).dropLast(2))
            return Change(range: selection, text: plain,
                          selection: NSRange(location: selection.location, length: (plain as NSString).length))
        }
        return Change(range: selection, text: "**\(inner)**",
                      selection: NSRange(location: selection.location + 2, length: selection.length))
    }

    // MARK: Reading

    enum Piece: Identifiable {
        case text(line: Int, String)
        case check(line: Int, depth: Int, done: Bool, String)

        var id: Int {
            switch self {
            case .text(let l, _): return l
            case .check(let l, _, _, _): return l
            }
        }
    }

    /// A note as blocks of Markdown with its checkboxes set apart, so they can be ticked while reading.
    static func pieces(_ text: String) -> [Piece] {
        var out: [Piece] = [], run: [String] = [], start = 0, fence: String?
        func flush() {
            if run.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                out.append(.text(line: start, run.joined(separator: "\n")))
            }
            run = []
        }
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if let f = fence {
                if t.hasPrefix(f) { fence = nil }
            } else if t.hasPrefix("```") || t.hasPrefix("~~~") {
                fence = String(t.prefix(3))
            } else if let c = checkbox(line) {
                flush()
                out.append(.check(line: i, depth: min(c.indent / 2, 5), done: c.done, c.text))
                continue
            }
            if run.isEmpty { start = i }
            run.append(line)
        }
        flush()
        return out
    }

    /// Ticks or unticks the checkbox on a line. The text comes back unchanged if there is none.
    static func tick(_ text: String, line: Int) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line), let c = checkbox(lines[line]),
              let open = lines[line].range(of: "[") else { return text }
        let at = open.upperBound
        lines[line].replaceSubrange(at...at, with: c.done ? " " : "x")
        return lines.joined(separator: "\n")
    }

    /// What was written, without empty lines and list markers.
    static func withoutMarkers(_ text: String) -> String {
        text.components(separatedBy: "\n")
            .map { parts($0).rest.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    // MARK: Parts

    private static func checkbox(_ line: String) -> (indent: Int, done: Bool, text: String)? {
        let ns = line as NSString
        guard let m = box.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let rest = m.range(at: 3)
        return (m.range(at: 1).length, ns.substring(with: m.range(at: 2)) != " ",
                rest.location == NSNotFound ? "" : ns.substring(with: rest))
    }

    private static func parts(_ line: String) -> (indent: String, marker: String, rest: String) {
        let ns = line as NSString
        guard let m = marker.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return ("", "", line) }
        let mark = m.range(at: 2)
        return (ns.substring(with: m.range(at: 1)),
                mark.location == NSNotFound ? "" : ns.substring(with: mark),
                ns.substring(from: m.range.location + m.range.length))
    }

    private static func mark(_ k: Kind) -> String {
        switch k {
        case .check: return "- [ ] "
        case .bullet: return "- "
        case .heading: return "## "
        }
    }

    private static func has(_ k: Kind, _ marker: String) -> Bool {
        switch k {
        case .check: return marker.contains("[")
        case .bullet: return !marker.contains("[") && marker.first.map { "-*+".contains($0) } ?? false
        case .heading: return marker.hasPrefix("#")
        }
    }

    /// The line around a position, without its line break.
    private static func contentRange(_ ns: NSString, at i: Int) -> NSRange {
        var start = 0, end = 0
        ns.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: min(i, ns.length), length: 0))
        return NSRange(location: start, length: end - start)
    }

    private static func eachLine(in text: String, selection: NSRange, _ edit: ([String]) -> [String]) -> Change {
        let ns = text as NSString
        let first = contentRange(ns, at: selection.location)
        // A selection that ends just after a line break does not include the next line.
        let tail = selection.length > 0 ? selection.location + selection.length - 1 : selection.location
        let last = contentRange(ns, at: max(tail, first.location))
        let range = NSRange(location: first.location, length: max(last.location + last.length, first.location + first.length) - first.location)
        let old = ns.substring(with: range)
        let new = edit(old.components(separatedBy: "\n")).joined(separator: "\n")
        let length = (new as NSString).length
        if selection.length == 0 {
            // Keep the cursor on the same character of the line.
            let fromEnd = range.location + range.length - selection.location
            return Change(range: range, text: new,
                          selection: NSRange(location: range.location + max(0, length - fromEnd), length: 0))
        }
        return Change(range: range, text: new, selection: NSRange(location: range.location, length: length))
    }
}
