import SwiftUI

/// A to-do in a list: tap for the details, swipe or long-press to act on it.
struct AttentionRow: View {
    @Environment(MissionNav.self) private var nav
    let item: AttentionItem

    var body: some View {
        Button {
            Haptics.tap()
            nav.detail = item
        } label: {
            AttentionRowLabel(item: item, marksWho: true)
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("attention-\(item.id)")
        .attentionActions(item)
    }
}

/// A to-do in today's focus: what it is, who it is for, and the button that hands it to an agent.
struct FocusRow: View {
    @Environment(MissionNav.self) private var nav
    let item: AttentionItem

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.xs) {
            Button {
                Haptics.tap()
                nav.detail = item
            } label: {
                AttentionRowLabel(item: item)
            }
            .buttonStyle(.pressable)
            .accessibilityIdentifier("attention-\(item.id)")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: HelmSpace.sm) {
                    state
                    Spacer(minLength: HelmSpace.sm)
                    HandOffButton(item: item)
                }
                VStack(alignment: .leading, spacing: HelmSpace.sm) {
                    state
                    HandOffButton(item: item)
                }
            }
        }
        .padding(.vertical, HelmSpace.xs)
        .attentionActions(item)
    }

    @ViewBuilder private var state: some View {
        if let chat = item.chat { AgentState(chat: chat) } else { WhoTag(item: item) }
    }
}

/// Who a to-do is for: an agent, or only the user, with what is in the way.
struct WhoTag: View {
    let item: AttentionItem

    var body: some View {
        switch item.who {
        case "agent":
            HelmTag(text: "Agent can take this", systemImage: "bolt")
        case "you":
            HelmTag(text: item.blocker.isEmpty ? "Only you" : "Only you: \(item.blocker)",
                    systemImage: "person", tint: HelmColor.warning)
        default:
            EmptyView()
        }
    }
}

/// What the agent a row was handed to is doing.
struct AgentState: View {
    let chat: MissionChat

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            if chat.isWorking {
                PulseDot(color: HelmColor.lime, size: 6)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .imageScale(.small)
                    .foregroundStyle(HelmColor.success)
                    .accessibilityHidden(true)
            }
            Text(chat.isWorking ? "Agent working" : "Agent finished")
                .lineLimit(1)
        }
        .font(HelmFont.caption.weight(.medium))
        .foregroundStyle(chat.isWorking ? HelmColor.textPrimary : HelmColor.textSecondary)
        .accessibilityElement(children: .combine)
    }
}

/// "Hand to agent", or "Open chat" once the row has one.
struct HandOffButton: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    let item: AttentionItem

    var body: some View {
        let busy = MissionStore.shared.sending.contains(item.id)
        Button {
            nav.handOff(item, store: store)
        } label: {
            Label(item.chat == nil ? "Hand to agent" : "Open chat",
                  systemImage: item.chat == nil ? "arrow.up.forward" : "bubble.left")
                .labelStyle(TightLabelStyle())
                .lineLimit(1)
                .opacity(busy ? 0 : 1)
                .overlay { if busy { ProgressView().controlSize(.small) } }
        }
        .buttonStyle(HelmSecondaryButtonStyle(tint: item.chat == nil && item.who == "agent"
                                              ? HelmColor.lime : HelmColor.textPrimary))
        .disabled(busy)
        .accessibilityIdentifier(item.chat == nil ? "hand-\(item.id)" : "open-chat-\(item.id)")
    }
}

extension View {
    /// The swipes and the long-press menu every to-do row shares.
    func attentionActions(_ item: AttentionItem) -> some View {
        modifier(AttentionActions(item: item))
    }
}

private struct AttentionActions: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @Environment(\.openURL) private var openURL
    let item: AttentionItem

    private var handTitle: String { item.chat == nil ? "Hand to agent" : "Open chat" }
    private var handIcon: String { item.chat == nil ? "arrow.up.forward" : "bubble.left" }

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button { done() } label: { Label("Done", systemImage: "checkmark") }
                    .tint(HelmColor.raised)
                Button { snooze(1) } label: { Label("1 day", systemImage: "moon.zzz") }
                    .tint(HelmColor.raised)
            }
            .swipeActions(edge: .leading) {
                Button { nav.handOff(item, store: store) } label: { Label(handTitle, systemImage: handIcon) }
                    .tint(HelmColor.raised)
                Button { snooze(7) } label: { Label("1 week", systemImage: "calendar") }
                    .tint(HelmColor.raised)
            }
            .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Button { nav.handOff(item, store: store) } label: { Label(handTitle, systemImage: handIcon) }
        Button {
            Haptics.tap()
            nav.detail = item
        } label: {
            Label("Show details", systemImage: "info.circle")
        }
        Button { done() } label: { Label("Done", systemImage: "checkmark.circle") }
        Menu {
            Button("1 day") { snooze(1) }
            Button("3 days") { snooze(3) }
            Button("1 week") { snooze(7) }
            Button("1 month") { snooze(30) }
        } label: {
            Label("Snooze", systemImage: "moon.zzz")
        }
        if let url = item.link {
            Button { openURL(url) } label: { Label("Open link", systemImage: "safari") }
        }
        Button { MissionNav.copy(item.title) } label: { Label("Copy title", systemImage: "doc.on.doc") }
    }

    private func done() {
        let api = store.api
        Task { await MissionStore.shared.dismiss(item, api: api) }
    }

    private func snooze(_ days: Int) {
        let api = store.api
        Task { await MissionStore.shared.snooze(item, days: days, api: api) }
    }
}

struct AttentionRowLabel: View {
    let item: AttentionItem
    /// Held rows explain why they are held; the rest say what to do next.
    var line: String? = nil
    /// Compact rows say who it is for with a mark beside the date.
    var marksWho = false

    private var second: String { line ?? (item.action.isEmpty ? item.why : item.action) }

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            HelmIconTile(systemImage: item.icon)
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                Text(item.title)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(2)
                if !second.isEmpty {
                    Text(second)
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(2)
                }
                facts
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.vertical, HelmSpace.xs)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private var facts: some View {
        HStack(spacing: HelmSpace.sm) {
            if marksWho { who }
            if let due = item.due {
                Text(MissionStyle.sentence(MissionDate.label(due)))
                    .foregroundStyle(MissionStyle.dueTint(MissionDate.daysFromToday(due)))
            }
            if let m = item.effort, m > 0 { Text(Fmt.duration(m * 60)) }
            Text(item.org.isEmpty ? MissionStyle.sourceTitle(item.kind) : item.org)
        }
        .font(HelmFont.caption)
        .monospacedDigit()
        .foregroundStyle(HelmColor.muted)
        .lineLimit(1)
    }
}

extension AttentionRowLabel {
    @ViewBuilder fileprivate var who: some View {
        if let chat = item.chat {
            if chat.isWorking {
                PulseDot(color: HelmColor.lime, size: 6).accessibilityLabel("Agent working")
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(HelmColor.success)
                    .accessibilityLabel("Agent finished")
            }
        } else if item.who == "agent" {
            Image(systemName: "bolt").accessibilityLabel("Agent can take this")
        } else if item.who == "you" {
            Image(systemName: "person")
                .foregroundStyle(HelmColor.warning)
                .accessibilityLabel(item.blocker.isEmpty ? "Only you" : "Only you: \(item.blocker)")
        }
    }
}

/// "N hidden" and "Restore all" under the queue.
struct HiddenFooter: View {
    let count: Int
    let restore: () -> Void

    var body: some View {
        Section {
            HStack(spacing: HelmSpace.md) {
                Text("\(count) done or snoozed")
                    .font(HelmFont.subhead)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.muted)
                Spacer(minLength: 0)
                Button("Restore all") {
                    Haptics.tap()
                    restore()
                }
                .buttonStyle(HelmSecondaryButtonStyle())
                .accessibilityIdentifier("mission-restore-all")
            }
            .missionPlainRow()
        }
    }
}

/// Bottom toast after Done / Snooze with an Undo button, or after an answer with
/// its chat. Fades on its own.
struct UndoToast: View {
    let label: String
    let title: String
    var button = "Undo"
    var identifier = "mission-undo"
    let undo: () -> Void

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(HelmColor.success)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(label)
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textPrimary)
                Text(title)
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Button(button) {
                Haptics.tap()
                undo()
            }
            .buttonStyle(HelmSecondaryButtonStyle())
            .accessibilityIdentifier(identifier)
        }
        .padding(.leading, HelmSpace.lg)
        .padding(.trailing, HelmSpace.sm)
        .padding(.vertical, HelmSpace.sm)
        .helmCard(fill: HelmColor.raised)
    }
}
