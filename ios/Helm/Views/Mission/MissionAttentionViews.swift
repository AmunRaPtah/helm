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
                    expanded.toggle()
                } label: {
                    Text(expanded ? "Show fewer" : "Show all \(items.count)")
                        .font(HelmFont.mono(.caption, weight: .semibold))
                        .foregroundStyle(HelmColor.lime)
                }
                .helmRow()
            }
        } header: {
            HStack(spacing: 6) {
                Circle().fill(MissionStyle.priorityTint(priority)).frame(width: 6, height: 6)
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
        Button(action: activate) { AttentionRowLabel(item: item) }
            .buttonStyle(HelmPressStyle())
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button { done() } label: { Label("Done", systemImage: "checkmark") }
                    .tint(HelmColor.limeDeep)
                Button { snooze(1) } label: { Label("1 day", systemImage: "moon.zzz") }
                    .tint(HelmColor.amber)
            }
            .swipeActions(edge: .leading) {
                Button { snooze(7) } label: { Label("1 week", systemImage: "calendar") }
                    .tint(HelmColor.raisedHigh)
            }
            .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Button { activate() } label: { Label(openTitle, systemImage: "arrow.up.forward.square") }
        Button { done() } label: { Label("Done", systemImage: "checkmark.circle") }
        Menu {
            Button("1 day") { snooze(1) }
            Button("3 days") { snooze(3) }
            Button("1 week") { snooze(7) }
            Button("1 month") { snooze(30) }
        } label: {
            Label("Snooze", systemImage: "moon.zzz")
        }
        Button { UIPasteboard.general.string = item.title } label: { Label("Copy title", systemImage: "doc.on.doc") }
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

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            MissionIconBadge(systemImage: item.icon, tint: MissionStyle.priorityTint(item.priority))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                subtitle
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(HelmColor.textTertiary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private var subtitle: some View {
        HStack(spacing: 6) {
            if let due = item.due {
                Text(MissionDate.label(due))
                    .foregroundStyle(MissionStyle.dueTint(MissionDate.daysFromToday(due)))
            }
            if let st = item.stage, !st.isEmpty {
                Text(st)
            }
            Text(item.org.isEmpty ? kindLabel : item.org)
                .lineLimit(1)
        }
        .font(HelmFont.mono(.caption2))
        .foregroundStyle(HelmColor.textTertiary)
    }

    private var kindLabel: String {
        item.kind == "box" ? "box" : MissionStyle.sourceTitle(item.kind).lowercased()
    }
}

/// "N hidden · Restore all" under the queue.
struct HiddenFooter: View {
    let count: Int
    let restore: () -> Void

    var body: some View {
        Section {
            HStack {
                Text("\(count) hidden (done or snoozed)")
                    .font(HelmFont.mono(.caption))
                    .foregroundStyle(HelmColor.textTertiary)
                Spacer()
                Button("Restore all") {
                    Haptics.tap()
                    restore()
                }
                .font(HelmFont.mono(.caption, weight: .semibold))
                .foregroundStyle(HelmColor.lime)
                .buttonStyle(.borderless)
            }
            .listRowBackground(Color.clear)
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
            Image(systemName: "checkmark.circle.fill").foregroundStyle(HelmColor.lime)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(HelmColor.textPrimary)
                Text(title)
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(HelmColor.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Undo") {
                Haptics.tap()
                undo()
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(HelmColor.lime)
        }
        .padding(HelmSpace.md)
        .helmCard(radius: HelmRadius.control, fill: HelmColor.raisedHigh)
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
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
                    HStack(spacing: 6) {
                        StatusChip(text: priority.title.lowercased(), tint: MissionStyle.priorityTint(priority))
                        if let due {
                            StatusChip(text: "due \(MissionDate.label(due))",
                                       tint: MissionStyle.dueTint(MissionDate.daysFromToday(due)))
                        }
                    }
                    Text(formatted)
                        .font(.callout)
                        .foregroundStyle(HelmColor.textPrimary)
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
                    Button { UIPasteboard.general.string = detail } label: { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel("Copy")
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
