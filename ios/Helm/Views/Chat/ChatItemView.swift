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
            Haptics.tap()
        } label: { Label("Copy", systemImage: "doc.on.doc") }
    }
}

struct UserBubble: View {
    let text: String
    let attachments: [String]
    let accent: Color
    var dimmed = false

    var body: some View {
        HStack {
            Spacer(minLength: 48)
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
        }
    }
}

struct PendingBubble: View {
    let message: PendingMessage
    let accent: Color
    /// The runner is being restarted to take this message; it is still sending, not failed.
    var reconnecting = false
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
                        .foregroundStyle(HelmColor.lime)
                    Button("Discard", role: .destructive, action: onDiscard)
                        .foregroundStyle(HelmColor.textSecondary)
                }
                .font(.system(.caption, weight: .medium))
                .buttonStyle(.borderless)
            } else if message.queueId != nil {
                HStack(spacing: HelmSpace.md) {
                    HStack(spacing: 5) {
                        PulseDot(color: HelmColor.warning, size: 5, isActive: true)
                        Text("QUEUED").font(.system(.caption2, design: .monospaced, weight: .semibold)).tracking(0.6)
                    }
                    .foregroundStyle(HelmColor.warning)
                    Button("Cancel", role: .destructive, action: onCancel)
                        .foregroundStyle(HelmColor.textSecondary)
                }
                .font(.system(.caption, weight: .medium))
                .buttonStyle(.borderless)
            } else {
                Text(reconnecting ? "Sending\u{2026} waiting for the runner" : "Sending\u{2026}")
                    .font(HelmFont.mono(.caption2))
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
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Haptics.tap()
                withHelmAnimation { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                        .imageScale(.small)
                    Text("THINKING")
                        .font(.system(.caption2, design: .monospaced, weight: .semibold))
                        .tracking(0.8)
                    Image(systemName: "chevron.right")
                        .font(.system(.caption2, weight: .bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer()
                }
                .foregroundStyle(HelmColor.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)

            Group {
                if expanded {
                    Text(text)
                        .font(.footnote)
                        .italic()
                        .foregroundStyle(HelmColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                } else if let first = text.split(separator: "\n").first {
                    Text(first)
                        .font(.footnote)
                        .foregroundStyle(HelmColor.muted)
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                Rectangle().fill(HelmColor.line).frame(width: 1.5)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(expanded ? "Collapse" : "Expand")
    }
}

struct SystemLineView: View {
    let item: SystemItem

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(item.text)
                .multilineTextAlignment(.center)
        }
        .font(HelmFont.mono(.caption2, weight: item.style == .error ? .medium : .regular))
        .foregroundStyle(item.style == .error ? HelmColor.danger : HelmColor.muted)
        .padding(.horizontal, item.style == .error ? 10 : 0)
        .padding(.vertical, item.style == .error ? 6 : 0)
        .background {
            if item.style == .error {
                RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).fill(HelmColor.danger.opacity(0.10))
                RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).strokeBorder(HelmColor.danger.opacity(0.3), lineWidth: 0.75)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var symbol: String {
        switch item.style {
        case .info: return "info.circle"
        case .status: return "circle.dashed"
        case .usage: return "gauge.with.dots.needle.33percent"
        case .error: return "exclamationmark.triangle.fill"
        }
    }
}
