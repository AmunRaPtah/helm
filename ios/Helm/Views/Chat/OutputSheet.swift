import SwiftUI

/// Which step's output is open.
struct OutputTarget: Identifiable, Equatable {
    let id: String
}

/// Command and output of one step, in a sheet that rests at half or nearly
/// full height. Reads the step live, so a running one fills in when it ends.
struct OutputSheet: View {
    let model: ChatModel
    let stepId: String

    private enum Tab: String, CaseIterable { case output = "Output", input = "Input" }
    @State private var tab = Tab.output
    /// Why the full output could not be fetched.
    @State private var loadError: String?

    var body: some View {
        VStack(spacing: 0) {
            if let item = model.transcript.items.first(where: { $0.id == stepId }), case .tool(let call) = item.kind {
                let running = call.output == nil && !call.isError && model.isRunning
                    && !model.transcript.turnEnded(after: stepId)
                let input = StepText.details(call)
                OutputHeader(call: call, running: running)
                if input != nil {
                    Picker("Show", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: tab) { _, _ in Haptics.selection() }
                    .padding(.horizontal, HelmSpace.lg)
                    .padding(.bottom, HelmSpace.md)
                }
                Rectangle().fill(HelmColor.line).frame(height: 1)
                if let loadError {
                    Text("Couldn't load the full output. \(loadError)")
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, HelmSpace.lg)
                        .padding(.vertical, HelmSpace.sm)
                }
                if tab == .input, let input {
                    ConsoleText(text: input, isError: false)
                } else {
                    outputBody(call, running: running)
                }
                OutputFooter(call: call, startedAt: item.ts, running: running,
                             trimmed: call.outputFullLength,
                             isLoading: call.resultSeq.map(model.expanding.contains) ?? false) { loadAll(call) }
                    .task(id: call.resultSeq) { loadAll(call) }
            } else {
                Text("This step is no longer loaded.")
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(HelmColor.well)
        // Without this the sheet's identifier replaces those of its children.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("output-sheet")
    }

    @ViewBuilder
    private func outputBody(_ call: ToolCallItem, running: Bool) -> some View {
        if let output = call.output, !output.isEmpty {
            ConsoleText(text: output, isError: call.isError)
        } else {
            VStack(spacing: HelmSpace.md) {
                if running {
                    ProgressView().tint(HelmColor.lime)
                    Text("Still running. The output arrives when it finishes.")
                } else {
                    Text(call.output == nil ? "Stopped before it returned any output." : "No output.")
                }
            }
            .font(HelmFont.body)
            .foregroundStyle(HelmColor.muted)
            .multilineTextAlignment(.center)
            .padding(HelmSpace.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// History loads trim big payloads; opening the sheet asks for the rest.
    private func loadAll(_ call: ToolCallItem) {
        let seqs = [call.outputFullLength != nil ? call.resultSeq : nil,
                    call.inputFullLength != nil ? call.callSeq : nil].compactMap { $0 }
        guard !seqs.isEmpty else { return }
        loadError = nil
        for seq in seqs {
            Task { if let failure = await model.fetchFull(seq: seq) { loadError = failure } }
        }
    }
}

// MARK: - Header and footer

private struct OutputHeader: View {
    let call: ToolCallItem
    let running: Bool

    var body: some View {
        let command = StepText.command(call)
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            Text(StepText.title(call, running: running))
                .font(HelmFont.headline)
                .foregroundStyle(HelmColor.textPrimary)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            if !command.isEmpty {
                ScrollView {
                    Text(String(command.prefix(20_000)))
                        .font(HelmFont.mono(.caption))
                        .foregroundStyle(HelmColor.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 88)
                .fixedSize(horizontal: false, vertical: true)
                .scrollBounceBehavior(.basedOnSize)
            }
            HStack(spacing: HelmSpace.sm) {
                if !command.isEmpty { CopyButton(title: "Copy command") { command } }
                if let output = call.output, !output.isEmpty {
                    CopyButton(title: "Copy output") { ANSIText.plain(output) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HelmSpace.lg)
        .padding(.top, HelmSpace.xl)
        .padding(.bottom, HelmSpace.md)
    }
}

private struct CopyButton: View {
    let title: String
    var text: () -> String

    @State private var copied = false
    @State private var reset: Task<Void, Never>?

    var body: some View {
        Button {
            UIPasteboard.general.string = text()
            Haptics.success()
            withHelmAnimation(HelmMotion.snappy) { copied = true }
            reset?.cancel()
            reset = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                withHelmAnimation(HelmMotion.snappy) { copied = false }
            }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(HelmFont.caption.weight(.medium))
                .foregroundStyle(copied ? HelmColor.success : HelmColor.textPrimary)
                .contentTransition(.opacity)
                .lineLimit(1)
                .padding(.horizontal, HelmSpace.md)
                .frame(minHeight: 44)
                .background(Capsule().fill(HelmColor.raised))
                .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
    }
}

private struct OutputFooter: View {
    let call: ToolCallItem
    let startedAt: Double?
    let running: Bool
    /// Full size when only part of the output is here.
    let trimmed: Int?
    let isLoading: Bool
    var onLoadAll: () -> Void

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(summary).font(HelmFont.mono(.caption)).foregroundStyle(HelmColor.textSecondary)
            }
            .padding(.horizontal, HelmSpace.md)
            .padding(.vertical, 6)
            .background(Capsule().fill(HelmColor.raised))
            .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("output-result")
            Spacer(minLength: 0)
            if isLoading {
                ProgressView().controlSize(.small).tint(HelmColor.muted)
                Text("Loading all").font(HelmFont.caption).foregroundStyle(HelmColor.muted)
            } else if trimmed != nil {
                Button(action: onLoadAll) {
                    Text("Load all").font(HelmFont.caption.weight(.medium)).foregroundStyle(HelmColor.textPrimary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityHint("Only the start and end are shown")
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, HelmSpace.lg)
        .padding(.vertical, HelmSpace.xs)
        .overlay(alignment: .top) { Rectangle().fill(HelmColor.line).frame(height: 1) }
    }

    private var tint: Color {
        if running { return HelmColor.lime }
        if call.isError || (StepResult.exitCode(call) ?? 0) != 0 { return HelmColor.danger }
        return call.output == nil ? HelmColor.muted : HelmColor.success
    }

    private var summary: String {
        if running { return "Running" }
        var parts: [String] = []
        if let code = StepResult.exitCode(call) { parts.append("exit \(code)") }
        else if call.isError { parts.append("Failed") }
        else { parts.append(call.output == nil ? "Stopped" : "Done") }
        if let startedAt, let end = call.resultTs, end - startedAt >= 0.1 {
            let s = end - startedAt
            parts.append(s < 60 ? String(format: "%.1fs", s) : StepText.clock(s))
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}

enum StepResult {
    /// The exit code when it is known, never guessed: agents report failures as
    /// "Exit code N", the runner's own shell ends its output with "[exit N]".
    static func exitCode(_ call: ToolCallItem) -> Int? {
        guard let output = call.output, ToolKind.of(call.name) == .terminal else { return nil }
        let head = output.prefix(40).lowercased()
        if head.hasPrefix("exit code ") { return leadingInt(head.dropFirst(10)) }
        if let r = output.suffix(24).range(of: "[exit ") { return leadingInt(output[r.upperBound...]) }
        // Codex results are flagged from the real exit code, so no flag means
        // zero. Claude's Bash leaves some non-zero exits (grep, diff) unflagged.
        return call.name == "command_execution" && !call.isError ? 0 : nil
    }

    private static func leadingInt<S: StringProtocol>(_ s: S) -> Int? {
        Int(String(s.prefix { $0.isNumber || $0 == "-" }))
    }
}

// MARK: - Console

/// Monospaced lines with numbers, scrolling both ways. Only the lines on
/// screen exist as views, so thousands of them stay smooth.
private struct ConsoleText: View {
    let text: String
    let isError: Bool

    @State private var parsed: ANSIText?

    var body: some View {
        GeometryReader { outer in
            if let parsed {
                let cell = Self.cellWidth
                let gutter = cell * CGFloat(max(2, String(parsed.lines.count).count))
                let content = gutter + HelmSpace.md + cell * CGFloat(parsed.columns + 1) + HelmSpace.lg * 2
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(parsed.lines) { line in
                            ConsoleLine(line: line, gutter: gutter, isError: isError)
                        }
                    }
                    .padding(.horizontal, HelmSpace.lg)
                    .padding(.vertical, HelmSpace.md)
                    .frame(width: max(outer.size.width, content), alignment: .leading)
                    .frame(minHeight: outer.size.height, alignment: .top)
                }
                .defaultScrollAnchor(.topLeading)
                .accessibilityIdentifier("output-text")
            } else {
                ProgressView().tint(HelmColor.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: text) {
            let raw = text
            let result = await Task.detached(priority: .userInitiated) { ANSIText.parse(raw) }.value
            guard !Task.isCancelled else { return }
            parsed = result
        }
    }

    /// Width of one character of the console font at the current text size.
    private static var cellWidth: CGFloat {
        let size = UIFont.preferredFont(forTextStyle: .caption1).pointSize
        let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        return ("0" as NSString).size(withAttributes: [.font: font]).width
    }
}

private struct ConsoleLine: View {
    let line: ANSIText.Line
    let gutter: CGFloat
    let isError: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HelmSpace.md) {
            Text(String(line.id))
                .foregroundStyle(HelmColor.muted)
                .frame(width: gutter, alignment: .trailing)
                .accessibilityHidden(true)
            Text(line.text)
                .foregroundStyle(isError ? HelmColor.danger : HelmColor.prose)
                .textSelection(.enabled)
        }
        .font(HelmFont.mono(.caption))
        .lineLimit(1)
        .fixedSize()
    }
}
