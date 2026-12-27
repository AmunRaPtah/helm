import SwiftUI

/// Every application in one area, filtered by stage and group, soonest
/// deadline first.
struct MissionOppsView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared
    @State private var stage: OppStage
    @State private var group: String?
    @State private var query = ""

    private let area: OppArea

    init(initial: OppFilter) {
        area = initial.area
        _stage = State(initialValue: initial.stage)
        _group = State(initialValue: initial.group)
    }

    var body: some View {
        List {
            MissionLoadState(mission: mission)
            if mission.data != nil {
                results(visible)
            }
        }
        .helmScreen()
        .navigationTitle(group ?? areaTitle)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Title, organisation, note")
        .safeAreaInset(edge: .top, spacing: 0) {
            StageChips(stage: $stage, counts: stageCounts)
        }
        .toolbar {
            if groups.count > 1 {
                ToolbarItem(placement: .topBarTrailing) { groupMenu }
            }
        }
        .onChange(of: group) { Haptics.selection() }
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    @ViewBuilder private func results(_ rows: [MissionOpp]) -> some View {
        if rows.isEmpty {
            MissionEmptyRow(title: "Nothing here", message: emptyMessage, systemImage: "scope")
        } else {
            Section {
                ForEach(rows) { o in
                    OppRow(opp: o).helmRow()
                }
            } header: {
                HelmSectionHeader(title: headerTitle, trailing: "\(rows.count)")
            }
        }
    }

    private var emptyMessage: String {
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { return "Nothing matches \u{201C}\(q)\u{201D}." }
        return "No items under \u{201C}\(stage.title)\u{201D} right now."
    }

    private var areaTitle: String { area == .job ? "Job applications" : "Opportunities" }

    private var groupMenu: some View {
        Menu {
            Picker("Kind", selection: $group) {
                Text("All kinds").tag(String?.none)
                ForEach(groups, id: \.self) { Text($0).tag(String?.some($0)) }
            }
        } label: {
            Image(systemName: group == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .tint(group == nil ? HelmColor.textSecondary : HelmColor.lime)
        .accessibilityLabel("Filter by kind")
        .accessibilityIdentifier("opp-group-menu")
    }

    private var headerTitle: String {
        group.map { "\($0): \(stage.title)" } ?? stage.title
    }

    private var inArea: [MissionOpp] { (mission.data?.opps ?? []).filter { $0.area == area } }

    private var groups: [String] { Set(inArea.map(\.group)).subtracting([""]).sorted() }

    /// Applications of the chosen kind (before the stage filter), for chip counts.
    private var sourced: [MissionOpp] {
        guard let group else { return inArea }
        return inArea.filter { $0.group == group }
    }

    private var stageCounts: [OppStage: Int] {
        let list = sourced
        var out: [OppStage: Int] = [:]
        for s in OppStage.allCases { out[s] = list.filter { $0.matches(s) }.count }
        return out
    }

    private var visible: [MissionOpp] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = sourced.filter { $0.matches(stage) && Self.matches($0, q) }
        return list.sorted(by: Self.byDeadline)
    }

    private static func matches(_ o: MissionOpp, _ q: String) -> Bool {
        if q.isEmpty { return true }
        let hay = "\(o.title) \(o.org) \(o.kind) \(o.note) \(o.step)".lowercased()
        return hay.contains(q)
    }

    /// Deadline ascending, undated last; then higher score first.
    private static func byDeadline(_ a: MissionOpp, _ b: MissionOpp) -> Bool {
        switch (a.deadline, b.deadline) {
        case let (x?, y?) where x != y: return x < y
        case (.some, .none): return true
        case (.none, .some): return false
        default: return (a.score ?? 0) > (b.score ?? 0)
        }
    }
}

/// Horizontal stage filter with counts.
private struct StageChips: View {
    @Binding var stage: OppStage
    let counts: [OppStage: Int]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: HelmSpace.sm) {
                ForEach(OppStage.allCases) { s in
                    HelmFilterChip(title: s.title, count: counts[s] ?? 0, isOn: stage == s) { stage = s }
                        .accessibilityIdentifier("opp-stage-\(s.rawValue)")
                }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.vertical, HelmSpace.xs)
        }
        .background(HelmColor.bg)
    }
}

struct OppRow: View {
    @Environment(MissionNav.self) private var nav
    @Environment(\.openURL) private var openURL
    let opp: MissionOpp

    var body: some View {
        NavigationLink(value: MissionRoute.opp(opp.id)) {
            OppRowLabel(opp: opp)
        }
        .swipeActions(edge: .leading) {
            if let url = opp.link {
                Button { openURL(url) } label: { Label("Open", systemImage: "safari") }
                    .tint(HelmColor.raised)
            }
        }
        .swipeActions(edge: .trailing) {
            if let f = opp.folderPath {
                Button { nav.openFolder(f) } label: { Label("Folder", systemImage: "folder") }
                    .tint(HelmColor.raised)
            }
        }
        .contextMenu { OppActions(opp: opp) }
    }
}

/// Open link / Open folder / Copy link, for menus and the detail screen.
private struct OppActions: View {
    @Environment(MissionNav.self) private var nav
    @Environment(\.openURL) private var openURL
    let opp: MissionOpp

    var body: some View {
        if let url = opp.link {
            Button { openURL(url) } label: { Label("Open link", systemImage: "safari") }
            Button { MissionNav.copy(url.absoluteString) } label: { Label("Copy link", systemImage: "link") }
        }
        if let f = opp.folderPath {
            MissionFolderActions(nav: nav, path: f)
        }
    }
}

private struct OppRowLabel: View {
    let opp: MissionOpp

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                Text(opp.title)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(2)
                meta
                if !opp.step.isEmpty {
                    Text(opp.step)
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(2)
                }
                OppTags(opp: opp)
            }
            Spacer(minLength: 0)
            if let p = opp.checklistProgress {
                HelmRing(value: p, size: 24, tint: HelmColor.success)
            }
        }
        .padding(.vertical, HelmSpace.xs)
    }

    private var meta: some View {
        HStack(spacing: HelmSpace.sm) {
            if let d = opp.deadline {
                Text(MissionStyle.sentence(MissionDate.label(d)))
                    .foregroundStyle(MissionStyle.dueTint(opp.daysLeft))
            } else if !opp.deadlineNote.isEmpty {
                Text(opp.deadlineNote)
            }
            Text(opp.org.isEmpty ? opp.kind : opp.org)
        }
        .font(HelmFont.caption)
        .monospacedDigit()
        .foregroundStyle(HelmColor.muted)
        .lineLimit(1)
    }
}

private extension MissionOpp {
    /// Ticked share of the checklist, nil without one.
    var checklistProgress: Double? {
        subs.isEmpty ? nil : Double(subs.filter(\.done).count) / Double(subs.count)
    }
}

private struct OppTags: View {
    let opp: MissionOpp

    var body: some View {
        HStack(spacing: HelmSpace.xs) {
            HelmTag(text: opp.group.isEmpty ? MissionStyle.sourceTitle(opp.src) : opp.group)
            if !opp.stage.isEmpty { HelmTag(text: stageTitle, tint: stageTint) }
            if let (title, tint) = outcome { HelmTag(text: title, tint: tint) }
            if !opp.fit.isEmpty { HelmTag(text: MissionStyle.sentence(opp.fit)) }
            ForEach(opp.flags.prefix(2), id: \.self) { f in
                HelmTag(text: f)
            }
            if opp.folder != nil {
                Image(systemName: "folder")
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
                    .accessibilityLabel("Has a folder")
            }
        }
    }

    private var stageTitle: String {
        OppStage(rawValue: opp.stage)?.title ?? MissionStyle.sentence(opp.stage)
    }

    private var outcome: (String, Color)? {
        switch opp.outcome {
        case "progress": return ("In progress", HelmColor.textPrimary)
        case "won": return ("Won", HelmColor.success)
        case "lost": return ("Not selected", HelmColor.muted)
        default: return nil
        }
    }

    private var stageTint: Color {
        switch opp.stage {
        case "overdue": return HelmColor.danger
        case "needs": return HelmColor.warning
        case "submitted": return HelmColor.success
        default: return HelmColor.textSecondary
        }
    }
}

// MARK: - Detail

struct MissionOppDetailView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared
    let oppId: String

    private var opp: MissionOpp? { mission.data?.opps.first { $0.id == oppId } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HelmSpace.section) {
                if let o = opp {
                    if let e = mission.fullError {
                        HelmErrorCard(message: e, retry: { await mission.loadFull(store.api) })
                    }
                    OppHeaderCard(opp: o).fadeSlideIn()
                    OppButtons(opp: o)
                    if !o.subs.isEmpty { OppSubsCard(subs: o.subs) }
                } else {
                    MissionDetailFallback(mission: mission, systemImage: "scope")
                }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.bottom, HelmSpace.xxl)
        }
        .helmScreen()
        .navigationTitle(opp.map { MissionStyle.sourceTitle($0.src) } ?? "Opportunity")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }
}

private struct OppHeaderCard: View {
    let opp: MissionOpp

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            Text(opp.title)
                .font(HelmFont.headline)
                .foregroundStyle(HelmColor.textPrimary)
                .textSelection(.enabled)
            if !opp.org.isEmpty {
                Text(opp.org).font(HelmFont.subhead).foregroundStyle(HelmColor.textSecondary)
            }
            OppTags(opp: opp)
            OppFacts(opp: opp)
            if !opp.note.isEmpty {
                Text(opp.note)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.prose)
                    .textSelection(.enabled)
            }
        }
        .padding(HelmSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .helmCard()
    }
}

private struct OppFacts: View {
    let opp: MissionOpp

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: HelmSpace.md, verticalSpacing: HelmSpace.sm) {
            if let d = opp.deadline {
                fact("Deadline", "\(d) (\(MissionDate.label(d)))", tint: MissionStyle.dueTint(opp.daysLeft))
            }
            if !opp.deadlineNote.isEmpty { fact("Note", opp.deadlineNote) }
            if !opp.step.isEmpty { fact("Next", opp.step) }
            if !opp.amount.isEmpty { fact("Amount", opp.amount) }
            if !opp.kind.isEmpty { fact("Kind", opp.kind) }
            if let s = opp.score, s > 0 { fact("Score", String(format: "%.0f", s)) }
            if !opp.when.isEmpty { fact("When", opp.when) }
            if let f = opp.folder { fact("Folder", f, font: HelmFont.mono(.footnote)) }
        }
    }

    private func fact(_ label: String, _ value: String, tint: Color = HelmColor.textPrimary,
                      font: Font = HelmFont.subhead) -> some View {
        GridRow {
            Text(label)
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
            Text(value)
                .font(font)
                .monospacedDigit()
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct OppButtons: View {
    @Environment(MissionNav.self) private var nav
    @Environment(\.openURL) private var openURL
    let opp: MissionOpp

    var body: some View {
        VStack(spacing: HelmSpace.sm) {
            if let url = opp.link {
                Button { openURL(url) } label: { Label("Open link", systemImage: "safari") }
                    .buttonStyle(HelmPrimaryButtonStyle())
            }
            if let f = opp.folderPath {
                HStack(spacing: HelmSpace.sm) {
                    Button { nav.openFolder(f) } label: {
                        Label("Open folder", systemImage: "folder").frame(maxWidth: .infinity)
                    }
                    Button { nav.startChat(in: f) } label: {
                        Label("New chat", systemImage: "plus.bubble").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(HelmSecondaryButtonStyle())
            }
        }
    }
}

private struct OppSubsCard: View {
    let subs: [OppSub]

    private var doneCount: Int { subs.filter(\.done).count }

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            HStack(spacing: HelmSpace.md) {
                HelmRing(value: Double(doneCount) / Double(max(1, subs.count)), tint: HelmColor.success)
                VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                    Text("Checklist")
                        .font(HelmFont.headline)
                        .foregroundStyle(HelmColor.textPrimary)
                    Text("\(doneCount) of \(subs.count) done")
                        .font(HelmFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(HelmColor.muted)
                }
            }
            ForEach(Array(subs.enumerated()), id: \.offset) { _, s in row(s) }
        }
        .padding(HelmSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .helmCard()
    }

    private func row(_ s: OppSub) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
            Image(systemName: s.done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(s.done ? HelmColor.success : HelmColor.muted)
                .accessibilityLabel(s.done ? "Done" : "Not done")
            Text(s.text)
                .foregroundStyle(s.done ? HelmColor.muted : HelmColor.textPrimary)
                .strikethrough(s.done)
        }
        .font(HelmFont.subhead)
        .accessibilityElement(children: .combine)
    }
}
