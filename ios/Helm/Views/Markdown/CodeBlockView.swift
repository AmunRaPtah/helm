import SwiftUI

struct CodeBlockView: View {
    let language: String
    let code: String
    /// Still being written: plain text under a shimmer, highlighted once done.
    var streaming = false
    @State private var copied = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HelmRadius.control, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView(.horizontal, showsIndicators: true) {
                codeText
                    .font(HelmFont.mono(.footnote))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(12)
            }
        }
        .background(HelmColor.surface, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(HelmColor.hairlineStrong, lineWidth: 1))
        .overlay {
            if streaming { CodeShimmer(shape: shape) }
        }
    }

    @ViewBuilder
    private var codeText: some View {
        if streaming {
            Text(code).foregroundStyle(HelmColor.textPrimary)
        } else {
            Text(SyntaxHighlighter.highlight(code, language: language))
        }
    }

    private var header: some View {
        HStack(spacing: HelmSpace.sm) {
            Text(language.isEmpty ? "code" : language.lowercased())
                .font(HelmFont.mono(.caption2, weight: .medium))
                .tracking(0.6)
                .foregroundStyle(HelmColor.textTertiary)
            Spacer()
            Button {
                UIPasteboard.general.string = code
                Haptics.tap()
                copied = true
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    copied = false
                }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(HelmFont.mono(.caption2, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(copied ? HelmColor.lime : HelmColor.textSecondary)
            .helmAnimation(HelmMotion.snappy, value: copied)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.025))
        .overlay(alignment: .bottom) {
            Rectangle().fill(HelmColor.hairline).frame(height: 1)
        }
    }
}

/// A lime glint travelling round the border of a code block being written.
private struct CodeShimmer: View {
    let shape: RoundedRectangle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || scenePhase != .active)) { tl in
            let p = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
            shape.strokeBorder(
                LinearGradient(colors: [.clear, HelmColor.lime.opacity(0.55), .clear],
                               startPoint: UnitPoint(x: p * 1.6 - 0.6, y: 0),
                               endPoint: UnitPoint(x: p * 1.6 - 0.2, y: 1)),
                lineWidth: 1.2)
        }
        .allowsHitTesting(false)
    }
}

/// Small lexer-based highlighter: comments, strings, numbers, keywords, types.
/// Not a parser; good enough to make code scannable.
enum SyntaxHighlighter {
    private static let keyword = HelmColor.lime.opacity(0.92)
    private static let string = Color(hex: 0xF2C27B)
    private static let number = Color(hex: 0x8FD3FF)
    private static let comment = HelmColor.textTertiary
    private static let typeName = Color(hex: 0x9EE6C4)
    private static let plain = HelmColor.textPrimary

    private static let keywords: Set<String> = [
        "func", "let", "var", "if", "else", "for", "while", "return", "import", "struct", "class", "enum",
        "case", "switch", "default", "break", "continue", "in", "guard", "try", "catch", "throw", "throws",
        "async", "await", "static", "private", "public", "self", "Self", "nil", "true", "false", "init",
        "def", "lambda", "from", "as", "with", "pass", "yield", "None", "True", "False", "and", "or", "not",
        "is", "elif", "except", "finally", "raise", "global", "const", "function", "new", "this", "typeof",
        "export", "extends", "interface", "type", "null", "undefined", "fn", "mut", "impl", "pub", "use",
        "match", "loop", "where", "package", "go", "defer", "chan", "select", "do", "then", "fi", "done",
        "echo", "local", "protocol", "extension", "some", "any", "override", "final", "void",
        "int", "float", "double", "bool", "string", "char", "long", "unsigned", "sizeof", "goto",
    ]
    private static let hashComment: Set<String> = [
        "python", "py", "sh", "bash", "zsh", "shell", "console", "yaml", "yml", "toml", "ruby", "rb", "r",
        "makefile", "make", "dockerfile", "perl", "conf", "ini", "nix", "elixir", "powershell", "ps1",
    ]

    static func highlight(_ code: String, language: String) -> AttributedString {
        guard code.count <= 20_000 else {
            var a = AttributedString(code)
            a.foregroundColor = plain
            return a
        }
        let lang = language.lowercased()
        let hash = hashComment.contains(lang)
        let slash = !hash || lang == "powershell"
        let chars = Array(code)
        var out = AttributedString()
        var i = 0
        var plainRun = ""

        func emit(_ s: String, _ c: Color) {
            if !plainRun.isEmpty {
                var p = AttributedString(plainRun)
                p.foregroundColor = plain
                out.append(p)
                plainRun = ""
            }
            var a = AttributedString(s)
            a.foregroundColor = c
            out.append(a)
        }

        func takeLine() -> String {
            var s = ""
            while i < chars.count, chars[i] != "\n" { s.append(chars[i]); i += 1 }
            return s
        }

        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            if (hash && c == "#") || (slash && c == "/" && next == "/") || (lang == "sql" && c == "-" && next == "-") {
                emit(takeLine(), comment)
            } else if slash && c == "/" && next == "*" {
                var s = ""
                while i < chars.count {
                    s.append(chars[i])
                    if chars[i] == "/" && s.count > 2 && s.dropLast().last == "*" { i += 1; break }
                    i += 1
                }
                emit(s, comment)
            } else if c == "\"" || c == "'" || c == "`" {
                var s = String(c)
                i += 1
                while i < chars.count {
                    let d = chars[i]
                    s.append(d)
                    i += 1
                    if d == "\\", i < chars.count { s.append(chars[i]); i += 1; continue }
                    if d == c || (d == "\n" && c != "`") { break }
                }
                emit(s, string)
            } else if c.isNumber {
                var s = ""
                while i < chars.count, chars[i].isNumber || chars[i] == "." || chars[i] == "_" || chars[i].isHexDigit || chars[i] == "x" {
                    s.append(chars[i]); i += 1
                }
                emit(s, number)
            } else if c.isLetter || c == "_" {
                var s = ""
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" {
                    s.append(chars[i]); i += 1
                }
                if keywords.contains(s) {
                    emit(s, keyword)
                } else if let f = s.first, f.isUppercase, s.count > 1 {
                    emit(s, typeName)
                } else {
                    plainRun += s
                }
            } else {
                plainRun.append(c)
                i += 1
            }
        }
        if !plainRun.isEmpty {
            var p = AttributedString(plainRun)
            p.foregroundColor = plain
            out.append(p)
        }
        return out
    }
}
