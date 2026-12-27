import SwiftUI

/// One priority band of the Needs-you queue. Medium and low bands show the
/// first few rows until expanded.
struct AttentionSection: View {
    let priority: MissionPriority
    let items: [AttentionItem]
    let isFirst: Bool
    @Binding var expanded: Bool

    private var collapsedCount: Int { 5 }
    private var folds: Bool { items.count > collapsedCount + 1 }
    private var shown: [AttentionItem] {
        expanded || !folds ? items : Array(items.prefix(collapsedCount))
    }

    var body: some View {
        Section {
            ForEach(shown) { item in
                AttentionRow(item: item).helmRow()
            }
            if folds {
                MissionMoreRow(count: items.count, expanded: $expanded)
                    .accessibilityIdentifier("attention-more-\(priority.rawValue)")
                    .helmRow()
            }
        } header: {
            HStack(spacing: HelmSpace.sm) {
                Circle().fill(MissionStyle.priorityTint(priority))
                    .frame(width: HelmSpace.sm, height: HelmSpace.sm)
                    .accessibilityHidden(true)
                HelmSectionHeader(title: isFirst ? "Needs you \u{00B7} \(priority.title)" : priority.title,
                                  trailing: "\(items.count)")
            }
        }
    }
}

/// A Needs-you row: swipe for Done / Snooze, long-press for the same, tap to act on it.
struct AttentionRow: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    let item: AttentionItem

    var body: some View {
        Button(action: open) { AttentionRowLabel(item: item) }
            .buttonStyle(.pressable)
            .accessibilityIdentifier("attention-\(item.id)")
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button { done() } label: { Label("Done", systemImage: "checkmark") }
                    .tint(HelmColor.raised)
                Button { snooze(1) } label: { Label("1 day", systemImage: "moon.zzz") }
                    .tint(HelmColor.raised)
            }
            .swipeActions(edge: .leading) {
                Button { snooze(7) } label: { Label("1 week", systemImage: "calendar") }
                    .tint(HelmColor.raised)
            }
            .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Button { open() } label: { Label("Show details", systemImage: "info.circle") }
        Button { done() } label: { Label("Done", systemImage: "checkmark.circle") }
        Menu {
            Button("1 day") { snooze(1) }
            Button("3 days") { snooze(3) }
            Button("1 week") { snooze(7) }
            Button("1 month") { snooze(30) }
        } label: {
            Label("Snooze", systemImage: "moon.zzz")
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

    private func open() {
        Haptics.tap()
        nav.detail = item
    }
}

struct AttentionRowLabel: View {
    let item: AttentionItem
    /// Held rows explain why they are held; the rest say what to do next.
    var line: String? = nil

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

/// Bottom toast after Done / Snooze with an Undo button. Fades on its own.
struct UndoToast: View {
    let label: String
    let title: String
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
            Button("Undo") {
                Haptics.tap()
                undo()
            }
            .buttonStyle(HelmSecondaryButtonStyle())
            .accessibilityIdentifier("mission-undo")
        }
        .padding(.leading, HelmSpace.lg)
        .padding(.trailing, HelmSpace.sm)
        .padding(.vertical, HelmSpace.sm)
        .helmCard(fill: HelmColor.raised)
    }
}
