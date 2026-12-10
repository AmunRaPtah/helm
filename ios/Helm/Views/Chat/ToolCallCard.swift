import SwiftUI

struct ToolCallCard: View {
    let call: ToolCallItem
    let isLive: Bool
    @State private var expanded = false

    private var isRunning: Bool { !call.isError && call.output == nil && isLive }

    private var statusTint: Color {
        if call.isError { return HelmColor.red }
        if isRunning { return HelmColor.lime }
        return HelmColor.textTertiary.opacity(0.6)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HelmRadius.control, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                Haptics.tap()
                withHelmAnimation { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    statusIcon
                        .frame(width: 16)
                    Text(call.name)
                        .font(HelmFont.mono(.footnote, weight: .semibold))
                        .foregroundStyle(call.isError ? HelmColor.red : HelmColor.textPrimary)
                    Text(ToolSummary.oneLine(call))
                        .font(HelmFont.mono(.footnote))
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(HelmColor.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.leading, 14)
                .padding(.trailing, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Rectangle().fill(HelmColor.hairline).frame(height: 1)
                ToolCallDetail(call: call, isLive: isLive)
                    .padding(.leading, 14)
                    .padding(.trailing, 12)
                    .padding(.vertical, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(shape.fill(call.isError ? HelmColor.red.opacity(0.07) : HelmColor.surface))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(statusTint)
                .frame(width: 2.5)
                .shadow(color: isRunning ? HelmColor.lime.opacity(0.6) : .clear, radius: 4)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(call.isError ? HelmColor.red.opacity(0.35) : HelmColor.hairline, lineWidth: 1))
        .helmAnimation(HelmMotion.spring, value: isRunning)
        .helmAnimation(HelmMotion.spring, value: call.isError)
    }

    @ViewBuilder
    private var statusIcon: some View {
        if call.isError {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(HelmColor.red).font(.footnote)
        } else if isRunning {
            ProgressView().controlSize(.mini).tint(HelmColor.lime)
        } else {
            Image(systemName: ToolSummary.symbol(call.name)).foregroundStyle(HelmColor.textSecondary).font(.footnote)
        }
    }
}

/// Input and output of one tool call, with copy buttons and, when a history
/// load trimmed a big payload, a button to fetch it in full.
struct ToolCallDetail: View {
    let call: ToolCallItem
    let isLive: Bool
    @Environment(ChatModel.self) private var chat: ChatModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !call.input.isEmpty {
                PayloadSection(title: "Input", text: call.input, isError: false,
                               fullLength: call.inputFullLength, seq: call.callSeq, chat: chat)
            }
            if let out = call.output {
                PayloadSection(title: call.isError ? "Error" : "Output", text: out.isEmpty ? "(no output)" : out,
                               isError: call.isError, fullLength: call.outputFullLength, seq: call.resultSeq, chat: chat)
            } else if isLive && !call.isError {
                Label("Waiting for output\u{2026}", systemImage: "hourglass")
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(HelmColor.textTertiary)
            }
        }
    }
}

private struct PayloadSection: View {
    let title: String
    let text: String
    let isError: Bool
    let fullLength: Int?
    let seq: Int?
    let chat: ChatModel?

    /// Rendering a giant Text stalls the main thread; copy still gets everything.
    private static let displayLimit = 60_000

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(isError ? HelmColor.red : HelmColor.textTertiary)
                Spacer()
                Button {
                    UIPasteboard.general.string = text
                    Haptics.tap()
                } label: { Image(systemName: "doc.on.doc").font(.caption) }
                .buttonStyle(.borderless)
                .foregroundStyle(HelmColor.textSecondary)
                .accessibilityLabel("Copy \(title.lowercased())")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text.count > Self.displayLimit ? String(text.prefix(Self.displayLimit)) + "\n\u{2026}" : text)
                    .font(HelmFont.mono(.caption))
                    .foregroundStyle(isError ? HelmColor.red : HelmColor.textPrimary.opacity(0.9))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(10)
            }
            .frame(maxHeight: 320)
            .background(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).fill(HelmColor.obsidian))
            .overlay(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).strokeBorder(HelmColor.hairline, lineWidth: 1))
            if let fullLength, let seq, let chat {
                showAll(fullLength, seq: seq, chat: chat)
            }
        }
    }

    private func showAll(_ n: Int, seq: Int, chat: ChatModel) -> some View {
        Button {
            Haptics.tap()
            Task { await chat.loadFull(seq: seq) }
        } label: {
            HStack(spacing: 6) {
                if chat.expanding.contains(seq) {
                    ProgressView().controlSize(.mini).tint(HelmColor.lime)
                } else {
                    Image(systemName: "arrow.down.left.and.arrow.up.right")
                }
                Text("Show all (\(n.formatted()) chars)")
            }
            .font(HelmFont.mono(.caption2, weight: .semibold))
            .foregroundStyle(HelmColor.lime)
        }
        .buttonStyle(.borderless)
        .disabled(chat.expanding.contains(seq))
    }
}

enum ToolSummary {
    private static let preferredKeys = ["command", "cmd", "file_path", "path", "pattern", "query", "url", "description", "prompt"]

    static func oneLine(_ call: ToolCallItem) -> String {
        let input = call.input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = input.data(using: .utf8), let json = JSONValue.parse(data), case .object(let o) = json {
            for k in preferredKeys {
                if let v = o[k]?.string, !v.isEmpty { return firstLine(v) }
            }
            if let first = o.sorted(by: { $0.key < $1.key }).first(where: { $0.value.string?.isEmpty == false }) {
                return firstLine(first.value.string ?? "")
            }
        }
        if !input.isEmpty { return firstLine(input) }
        return firstLine(call.output ?? "")
    }

    /// A few words for a chip: a file name, the start of a command, a pattern.
    static func chipLabel(_ call: ToolCallItem) -> String {
        let o = inputObject(call)
        if let p = o?["file_path"]?.string ?? o?["path"]?.string ?? o?["notebook_path"]?.string, !p.isEmpty {
            return (p as NSString).lastPathComponent
        }
        if let c = o?["command"]?.string ?? o?["cmd"]?.string, !c.isEmpty { return clip(firstLine(c), 28) }
        if let q = o?["pattern"]?.string ?? o?["query"]?.string, !q.isEmpty { return "\u{201C}" + clip(q, 22) + "\u{201D}" }
        if let u = o?["url"]?.string, let host = URL(string: u)?.host { return host }
        if let d = o?["description"]?.string, !d.isEmpty { return clip(d, 28) }
        if let skill = o?["skill"]?.string, !skill.isEmpty { return skill }
        let line = oneLine(call)
        return line.isEmpty ? call.name : clip(line, 28)
    }

    static func inputObject(_ call: ToolCallItem) -> [String: JSONValue]? {
        let input = call.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.hasPrefix("{"), let data = input.data(using: .utf8),
              case .object(let o)? = JSONValue.parse(data) else { return nil }
        return o
    }

    static func clip(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n - 1)) + "\u{2026}" : s
    }

    static func firstLine(_ s: String) -> String {
        let line = s.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? s
        return line.trimmingCharacters(in: .whitespaces)
    }

    static func symbol(_ name: String) -> String {
        let n = name.lowercased()
        if n.contains("bash") || n.contains("shell") || n.contains("exec") || n.contains("command") { return "terminal" }
        if n.contains("edit") || n.contains("write") || n.contains("patch") { return "pencil" }
        if n.contains("read") || n.contains("view") { return "doc.text" }
        if n.contains("grep") || n.contains("glob") || n.contains("search") || n.contains("find") { return "magnifyingglass" }
        if n.contains("web") || n.contains("fetch") || n.contains("http") { return "globe" }
        if n.contains("task") || n.contains("agent") { return "person.2" }
        if n.contains("todo") || n.contains("work_state") { return "checklist" }
        if n.contains("skill") { return "sparkles" }
        if n.hasPrefix("mcp") { return "puzzlepiece.extension" }
        return "wrench.and.screwdriver"
    }
}
