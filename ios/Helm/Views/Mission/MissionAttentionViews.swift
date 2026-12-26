import SwiftUI

/// One priority band of the Needs-you queue. Medium and low bands show the
/// first few rows until expanded.
struct AttentionSection: View {
    let priority: MissionPriority
    let items: [AttentionItem]
    let isFirst: Bool
    @Binding var expanded: Bool

    private var collapsedCount: Int { 5 }

    private var shown: [AttentionItem] {
        expanded || items.count <= collapsedCount + 1 ? items : Array(items.prefix(collapsedCount))
    }

    var body: some View {
        Section {
            ForEach(shown) { item in
                AttentionRow(item: item).helmRow()
            }
            if items.count > collapsedCount + 1 {
                Button {
                    Haptics.tap()
                    withHelmAnimation(HelmMotion.smooth) { expanded.toggle() }
                } label: {
                    HStack {
                        Text(expanded ? "Show fewer" : "Show all \(items.count)")
                            .font(HelmFont.subhead)
                            .foregroundStyle(HelmColor.textSecondary)
                        Spacer(minLength: HelmSpace.sm)
                        DisclosureChevron(isExpanded: expanded).foregroundStyle(HelmColor.muted)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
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
        Button(action: activate) { AttentionRowLabel(item: item, opens: opens) }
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
        if opens {
            Button { activate() } label: { Label(openTitle, systemImage: "arrow.up.forward.square") }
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
        Button { MissionNav.copy(item.title) } label: { Label("Copy title", systemImage: "doc.on.doc") }
    }

    /// Some rows only carry a title; `activate()` has nowhere to take them.
    private var opens: Bool {
        item.kind == "box" || item.kind == "task" || !(item.ref ?? "").isEmpty
    }

    private var openTitle: String {
        if item.kind == "box" { return "Open Box" }
        if item.kind == "task" && item.ref != "tasks" { return "Show details" }
        return "Open"
    }

    private func done() {
        let api = store.api
        Task { await MissionStore.shared.dismiss(item, api: api) }
    }

    private func snooze(_ days: Int) {
        let api = store.api
        Task { await MissionStore.shared.snooze(item, days: days, api: api) }
    }

    /// Box alerts jump to the Box tab, summary rows drill into the matching list,
    /// tasks show their body, single opportunities open their detail.
    private func activate() {
        guard opens else { return }
        Haptics.tap()
        if item.kind == "box" {
            HelmRouter.shared.show(tab: HelmTab.box)
        } else if let src = item.sourceRef {
            nav.push(.opportunities(OppFilter(stage: .needs, source: src)))
        } else if item.ref == "missed" {
            nav.push(.opportunities(OppFilter(stage: .missed, source: nil)))
        } else if item.ref == "tasks" {
            nav.push(.tasks)
        } else if item.kind == "task" {
            nav.taskBody = item
        } else if let ref = item.ref, !ref.isEmpty {
            nav.push(.opp(item.kind + "|" + ref))
        }
    }
}

private struct AttentionRowLabel: View {
    let item: AttentionItem
    let opens: Bool

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            HelmIconTile(systemImage: item.icon)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(item.title)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                subtitle
            }
            Spacer(minLength: 0)
            if opens {
                Image(systemName: "chevron.right")
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(HelmColor.muted)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private var subtitle: some View {
        HStack(spacing: HelmSpace.sm) {
            if let due = item.due {
                Text(MissionStyle.sentence(MissionDate.label(due)))
                    .foregroundStyle(MissionStyle.dueTint(MissionDate.daysFromToday(due)))
            }
            if let st = item.stage, !st.isEmpty {
                Text(MissionStyle.sentence(st))
            }
            Text(item.org.isEmpty ? kindLabel : item.org)
        }
        .font(HelmFont.caption)
        .monospacedDigit()
        .foregroundStyle(HelmColor.muted)
        .lineLimit(1)
    }

    private var kindLabel: String {
        item.kind == "box" ? "Box" : MissionStyle.sourceTitle(item.kind)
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

/// A task's full text (tasks carry their instructions in `body`).
struct MissionTaskSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let detail: String
    let due: String?
    let priority: MissionPriority

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HelmSpace.lg) {
                    Text(title)
                        .font(HelmFont.headline)
                        .foregroundStyle(HelmColor.textPrimary)
                    HStack(spacing: HelmSpace.sm) {
                        HelmTag(text: priority.title, tint: MissionStyle.priorityTint(priority))
                        if let due {
                            HelmTag(text: "Due \(MissionDate.label(due))",
                                    tint: MissionStyle.dueTint(MissionDate.daysFromToday(due)))
                        }
                    }
                    Text(formatted)
                        .font(HelmFont.body)
                        .foregroundStyle(HelmColor.prose)
                        .textSelection(.enabled)
                        .tint(HelmColor.lime)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(HelmSpace.lg)
            }
            .helmScreen()
            .navigationTitle("Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { MissionNav.copy(detail) } label: { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel("Copy details")
                        .disabled(detail.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Bodies separate steps with " | "; give each its own paragraph and make links tappable.
    private var formatted: AttributedString {
        let text = detail.isEmpty ? "No details." : detail.replacingOccurrences(of: " | ", with: "\n\n")
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return AttributedString(text)
        }
        let ns = text as NSString
        var out = AttributedString()
        var cursor = text.startIndex
        for m in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let url = m.url, let r = Range(m.range, in: text), r.lowerBound >= cursor else { continue }
            out += AttributedString(String(text[cursor..<r.lowerBound]))
            var link = AttributedString(String(text[r]))
            link.link = url
            out += link
            cursor = r.upperBound
        }
        out += AttributedString(String(text[cursor...]))
        return out
    }
}
