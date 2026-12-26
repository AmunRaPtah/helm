import SwiftUI

struct ChatItemView: View {
    let item: ChatItem
    let accent: Color
    let isLive: Bool

    var body: some View {
        switch item.kind {
        case .user(let text, let attachments):
            UserBubble(text: text, attachments: attachments, accent: accent)
                .contextMenu { copyButton }
        case .assistant(let text, _):
            MarkdownView(text: text)
                .equatable()
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .contextMenu { copyButton }
        case .thinking(let text):
            ThinkingBlock(text: text)
                .contextMenu { copyButton }
        case .tool(let call):
            ToolCallCard(call: call, isLive: isLive)
                .contextMenu { copyButton }
        case .system(let s):
            SystemLineView(item: s)
                .contextMenu { copyButton }
        }
    }

    private var copyButton: some View {
        Button {
            UIPasteboard.general.string = item.copyText
            HelmToast.success("Copied")
        } label: { Label("Copy", systemImage: "doc.on.doc") }
    }
}

struct UserBubble: View {
    let text: String
    let attachments: [String]
    let accent: Color
    var dimmed = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !attachments.isEmpty {
                ForEach(attachments, id: \.self) { a in
                    Label((a as NSString).lastPathComponent, systemImage: "paperclip")
                        .font(HelmFont.mono(.caption2, weight: .medium))
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(HelmColor.surface))
                        .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
                }
            }
            if !text.isEmpty {
                Text(InlineText.attributed(text))
                    .foregroundStyle(HelmColor.textPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background {
                        UnevenRoundedRectangle(topLeadingRadius: HelmRadius.card, bottomLeadingRadius: HelmRadius.card,
                                               bottomTrailingRadius: HelmRadius.tail, topTrailingRadius: HelmRadius.card, style: .continuous)
                            .fill(HelmColor.raised)
                    }
                    .overlay {
                        UnevenRoundedRectangle(topLeadingRadius: HelmRadius.card, bottomLeadingRadius: HelmRadius.card,
                                               bottomTrailingRadius: HelmRadius.tail, topTrailingRadius: HelmRadius.card, style: .continuous)
                            .stroke(HelmColor.line, lineWidth: 1)
                    }
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .opacity(dimmed ? 0.6 : 1)
        // At most 80% of the column, so it reads as "from me".
        .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in
            max(0, width - 2 * HelmSpace.lg) * 0.8
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct PendingBubble: View {
    let message: PendingMessage
    let accent: Color
    /// The runner is being restarted to take this message; it is still sending, not failed.
    var reconnecting = false
    /// The chat ended: a waiting message goes out only after Resume.
    var exited = false
    var onRetry: () -> Void
    var onDiscard: () -> Void
    var onCancel: () -> Void = {}

    var body: some View {
        VStack(alignment: .trailing, spacing: HelmSpace.xs) {
            UserBubble(text: message.text, attachments: message.attachments, accent: accent, dimmed: true)
            if message.failed {
                HStack(spacing: HelmSpace.md) {
                    Label("Not sent", systemImage: "exclamationmark.circle.fill").foregroundStyle(HelmColor.danger)
                    Button("Retry") { Haptics.tap(); onRetry() }
                        .foregroundStyle(HelmColor.textPrimary)
                        .frame(minWidth: 44, minHeight: 44)
                    Button("Discard", role: .destructive, action: onDiscard)
                        .foregroundStyle(HelmColor.textSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .font(.system(.caption, weight: .medium))
                .buttonStyle(.borderless)
            } else if message.held {
                HStack(spacing: HelmSpace.md) {
                    Label(exited ? "Sends after Resume" : "Pending", systemImage: "clock")
                        .foregroundStyle(HelmColor.textSecondary)
                        .accessibilityLabel(exited ? "Pending, sends after you resume the chat" : "Pending, sends when you are back online")
                    Button("Cancel", role: .destructive, action: onDiscard)
                        .foregroundStyle(HelmColor.textSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .font(.system(.caption, weight: .medium))
                .buttonStyle(.borderless)
            } else if message.queueId != nil {
                HStack(spacing: HelmSpace.md) {
                    Label("Queued", systemImage: "clock")
                        .foregroundStyle(HelmColor.textSecondary)
                    Button("Cancel", role: .destructive, action: onCancel)
                        .foregroundStyle(HelmColor.textSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .font(.system(.caption, weight: .medium))
                .buttonStyle(.borderless)
            } else {
                Text(reconnecting ? "Sending\u{2026} waiting for the runner" : "Sending\u{2026}")
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct ThinkingBlock: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                Haptics.tap()
                expanded.toggle()
            } label: {
                HStack(spacing: HelmSpace.sm) {
                    Image(systemName: "brain").imageScale(.small)
                    Text(expanded ? "Thinking" : preview).lineLimit(1)
                    DisclosureChevron(isExpanded: expanded)
                    Spacer(minLength: 0)
                }
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
                .frame(minHeight: 28)
                .contentShape(Rectangle().inset(by: -HelmSpace.sm))
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(expanded ? "Thinking" : "Thinking: \(preview)")
            .accessibilityHint(expanded ? "Collapse" : "Expand")

            Collapse(isExpanded: expanded) {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(HelmColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, HelmSpace.xs)
            }
        }
    }

    private var preview: String {
        text.split(separator: "\n").first.map(String.init) ?? "Thinking"
    }
}

/// Points down when closed, up when open.
struct DisclosureChevron: View {
    let isExpanded: Bool

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(.caption2, weight: .semibold))
            .rotationEffect(.degrees(isExpanded ? 180 : 0))
            .helmAnimation(HelmMotion.smooth, value: isExpanded)
            .accessibilityHidden(true)
    }
}

/// Errors in the timeline. They never fold away.
struct SystemLineView: View {
    let item: SystemItem

    var body: some View {
        Label(item.text, systemImage: "exclamationmark.circle")
            .font(.footnote)
            .foregroundStyle(HelmColor.danger)
            .padding(.horizontal, HelmSpace.md)
            .padding(.vertical, HelmSpace.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .helmCard(radius: HelmRadius.chip, stroke: HelmColor.danger.opacity(0.3))
    }
}

/// Consecutive runner events as one quiet line: "Runner + session started".
struct SystemGroupView: View {
    let items: [ChatItem]
    @State private var expanded = false

    var body: some View {
        let texts = items.map(\.copyText)
        let summary = SystemSummary.line(texts)
        VStack(spacing: 0) {
            if texts.count == 1, summary.caseInsensitiveCompare(texts[0]) == .orderedSame {
                Text(summary)
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
                    .multilineTextAlignment(.center)
            } else {
                Button {
                    Haptics.tap()
                    expanded.toggle()
                } label: {
                    HStack(spacing: HelmSpace.xs) {
                        Text(summary).lineLimit(1)
                        DisclosureChevron(isExpanded: expanded)
                    }
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle().inset(by: -HelmSpace.sm))
                }
                .buttonStyle(.pressable)
                .accessibilityHint(expanded ? "Collapse" : "Shows each event")
                .accessibilityIdentifier("system-events")
                Collapse(isExpanded: expanded) {
                    VStack(spacing: HelmSpace.xs) {
                        ForEach(items) { item in
                            HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
                                if let ts = item.ts {
                                    Text(HelmDates.short(Date(timeIntervalSince1970: ts))).monospacedDigit()
                                }
                                Text(item.copyText).multilineTextAlignment(.leading)
                            }
                        }
                    }
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.top, HelmSpace.xs)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .contextMenu {
            Button {
                UIPasteboard.general.string = texts.joined(separator: "\n")
                HelmToast.success("Copied")
            } label: { Label("Copy", systemImage: "doc.on.doc") }
        }
    }
}

enum SystemSummary {
    /// ["runner started", "session started (model=opus)"] -> "Runner + session started".
    static func line(_ texts: [String]) -> String {
        var starts: [String] = []
        var others: [String] = []
        for t in texts {
            let bare = t.replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
            if bare.hasSuffix(" started"), bare.split(separator: " ").count == 2 {
                let subject = String(bare.dropLast(" started".count)).lowercased()
                if !starts.contains(subject) { starts.append(subject) }
            } else if !others.contains(bare) {
                others.append(bare.isEmpty ? t : bare)
            }
        }
        var parts: [String] = []
        if !starts.isEmpty { parts.append(starts.joined(separator: " + ") + " started") }
        parts.append(contentsOf: others)
        let shown = parts.prefix(2).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " \u{00B7} ")
        return parts.count > 2 ? "\(shown) \u{00B7} \(parts.count - 2) more" : shown
    }
}
