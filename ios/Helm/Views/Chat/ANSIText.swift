import SwiftUI

/// Terminal output split into lines, with ANSI colours turned into text
/// attributes. Built off the main thread; the sheet only draws visible lines.
struct ANSIText: Sendable {
    struct Line: Identifiable, Sendable {
        let id: Int
        let text: AttributedString
    }

    var lines: [Line] = []
    /// Widest line in character cells, so the scroll width is known up front.
    var columns = 0

    /// Longer lines (minified files, blobs) are cut on screen; Copy keeps them whole.
    static let maxColumns = 2_000

    static func parse(_ raw: String) -> ANSIText {
        var out = ANSIText()
        var style = Style()
        var text = raw.replacingOccurrences(of: "\r+\n", with: "\n", options: .regularExpression)
        while text.hasSuffix("\n") { text.removeLast() }
        for (i, piece) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let (line, width) = parseLine(piece, &style)
            out.lines.append(Line(id: i + 1, text: line))
            out.columns = max(out.columns, width)
        }
        return out
    }

    /// The text without any escape codes, for copying.
    static func plain(_ raw: String) -> String {
        guard raw.contains("\u{1B}") else { return raw }
        var out = String.UnicodeScalarView()
        var it = raw.unicodeScalars.makeIterator()
        while let c = it.next() {
            if c == "\u{1B}" { _ = skipEscape(&it) } else { out.append(c) }
        }
        return String(out)
    }

    // MARK: Parsing

    private struct Style: Equatable {
        var ink: Color?
        var bold = false
        var dim = false
        var underline = false
    }

    /// Reads past one escape sequence. Returns the parameters of a colour code, else nil.
    private static func skipEscape<I: IteratorProtocol>(_ it: inout I) -> String? where I.Element == Unicode.Scalar {
        guard let next = it.next() else { return nil }
        switch next {
        case "[":
            var params = ""
            while let p = it.next() {
                if (0x40...0x7E).contains(p.value) { return p == "m" ? params : nil }
                params.unicodeScalars.append(p)
            }
        case "]":
            // Window titles and links: skip to the terminator.
            while let p = it.next() {
                if p == "\u{07}" { break }
                if p == "\u{1B}" { _ = it.next(); break }
            }
        case "(", ")", "*", "+", "#":
            // Character set choice: one more character names the set.
            _ = it.next()
        default: break
        }
        return nil
    }

    private static func parseLine(_ piece: Substring, _ style: inout Style) -> (AttributedString, Int) {
        var result = AttributedString()
        var width = 0
        var run = ""
        var redraws = false
        func flush(_ s: Style) {
            guard !run.isEmpty else { return }
            result += styled(run, s)
            run = ""
        }
        func restart() {
            guard redraws else { return }
            redraws = false
            result = AttributedString()
            run = ""
            width = 0
        }
        var it = piece.unicodeScalars.makeIterator()
        while let c = it.next() {
            switch c {
            case "\u{1B}":
                if let params = skipEscape(&it) {
                    flush(style)
                    apply(params, to: &style)
                }
            case "\r":
                // A progress bar redraws its line: keep the last state, but only
                // drop the old one when something is written over it.
                redraws = true
            case "\t":
                restart()
                let n = 8 - width % 8
                if width < maxColumns { run += String(repeating: " ", count: n) }
                width += n
            default:
                guard c.value >= 0x20, c.value != 0x7F else { continue }
                restart()
                if width < maxColumns { run.unicodeScalars.append(c) }
                width += c.value < 0x1100 ? 1 : 2
            }
        }
        if width > maxColumns { run += "\u{2026}" }
        flush(style)
        return (result, min(width, maxColumns + 1))
    }

    private static func styled(_ s: String, _ style: Style) -> AttributedString {
        var a = AttributedString(s)
        if let ink = style.ink { a.foregroundColor = style.dim ? ink.opacity(0.7) : ink }
        else if style.dim { a.foregroundColor = HelmColor.muted }
        if style.bold { a.inlinePresentationIntent = .stronglyEmphasized }
        if style.underline { a.underlineStyle = .single }
        return a
    }

    private static func apply(_ params: String, to s: inout Style) {
        let codes = params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        guard !codes.isEmpty else { s = Style(); return }
        var i = 0
        while i < codes.count {
            let code = codes[i]
            switch code {
            case 0: s = Style()
            case 1: s.bold = true
            case 2: s.dim = true
            case 4: s.underline = true
            case 22: s.bold = false; s.dim = false
            case 24: s.underline = false
            case 30...37: s.ink = palette(code - 30)
            case 90...97: s.ink = palette(code - 90)
            case 39: s.ink = nil
            case 38, 48:
                var color: Color?
                if i + 2 < codes.count, codes[i + 1] == 5 {
                    color = indexed(codes[i + 2])
                    i += 2
                } else if i + 4 < codes.count, codes[i + 1] == 2 {
                    color = rgb(codes[i + 2], codes[i + 3], codes[i + 4])
                    i += 4
                }
                if code == 38, let color { s.ink = color }
            default: break
            }
            i += 1
        }
    }

    /// The eight terminal colours, drawn with the app's own palette.
    private static func palette(_ n: Int) -> Color? {
        switch n {
        case 0: return HelmColor.muted
        case 1: return HelmColor.danger
        case 2: return HelmColor.success
        case 3: return HelmColor.warning
        case 4: return HelmColor.Category.blue
        case 5: return HelmColor.Category.violet
        case 6: return HelmColor.Category.teal
        default: return nil
        }
    }

    private static func indexed(_ n: Int) -> Color? {
        switch n {
        case 0...7: return palette(n)
        case 8...15: return palette(n - 8)
        case 16...231:
            let v = n - 16
            let level = [0, 95, 135, 175, 215, 255]
            return rgb(level[v / 36], level[(v / 6) % 6], level[v % 6])
        case 232...255:
            let g = 8 + (n - 232) * 10
            return rgb(g, g, g)
        default: return nil
        }
    }

    /// Colours too dark for the near-black background fall back to muted.
    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> Color? {
        let red = Double(min(max(r, 0), 255)), green = Double(min(max(g, 0), 255)), blue = Double(min(max(b, 0), 255))
        guard 0.2126 * red + 0.7152 * green + 0.0722 * blue > 90 else { return HelmColor.muted }
        return Color(red: red / 255, green: green / 255, blue: blue / 255)
    }
}
