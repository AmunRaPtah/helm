import SwiftUI

/// Grants, jobs, campaign and checklist items, filtered by stage and source,
/// soonest deadline first.
struct MissionOppsView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared
    @State private var stage: OppStage
    @State private var source: String?
    @State private var query = ""

    init(initial: OppFilter) {
        _stage = State(initialValue: initial.stage)
        _source = State(initialValue: initial.source)
    }

    var body: some View {
        List {
            if let e = mission.error, mission.data == nil {
                MissionErrorBanner(message: e).listRowBackground(Color.clear)
            }
            if mission.data == nil && mission.error == nil {
                MissionLoadingRows()
            }
            Section {
                ForEach(visible) { o in
                    OppRow(opp: o).helmRow()
                }
            } header: {
                HelmSectionHeader(title: headerTitle, trailing: "\(visible.count)")
            }
        }
        .helmScreen()
        .navigationTitle(source.map(MissionStyle.sourceTitle) ?? "Opportunities")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Title, organisation, note")
        .safeAreaInset(edge: .top, spacing: 0) {
            StageChips(stage: $stage, counts: stageCounts)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { sourceMenu }
        }
        .overlay {
            if mission.data != nil && visible.isEmpty {
                HelmEmptyState(title: "Nothing here", message: "No \(stage.title.lowercased()) items match.",
                               showMark: false, systemImage: "scope")
            }
        }
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    private var sourceMenu: some View {
        Menu {
            Picker("Source", selection: $source) {
                Text("All sources").tag(String?.none)
                ForEach(MissionStyle.sources, id: \.self) { s in
                    Text(MissionStyle.sourceTitle(s)).tag(String?.some(s))
                }
            }
        } label: {
            Image(systemName: source == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .tint(source == nil ? HelmColor.textSecondary : HelmColor.lime)
        .accessibilityLabel("Filter by source")
    }

    private var headerTitle: String {
        guard let source else { return stage.title }
        return "\(MissionStyle.sourceTitle(source)) \u{00B7} \(stage.title)"
    }

    /// Opps from the chosen source (before the stage filter), for chip counts.
    private var sourced: [MissionOpp] {
        let all = mission.data?.opps ?? []
        guard let source else { return all }
        return all.filter { $0.src == source }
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
        let hay = "\(o.title) \(o.org) \(o.kind) \(o.note)".lowercased()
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

/// Horizontal stage filter with counts, in the BoxView chip style.
private struct StageChips: View {
    @Binding var stage: OppStage
    let counts: [OppStage: Int]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(OppStage.allCases) { s in
                    chip(s)
                }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.vertical, HelmSpace.sm)
        }
        .background(HelmColor.obsidian.opacity(0.92))
    }

    private func chip(_ s: OppStage) -> some View {
        let on = stage == s
        return Button {
            stage = s
            Haptics.tap()
        } label: {
            Text("\(s.title) \(counts[s] ?? 0)")
                .font(HelmFont.mono(.caption2, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(on ? HelmColor.onLime : HelmColor.textSecondary)
                .background(Capsule().fill(on ? HelmColor.lime : HelmColor.raisedHigh))
        }
        .buttonStyle(HelmPressStyle())
    }
}

private struct OppRow: View {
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
                    .tint(HelmColor.limeDeep)
            }
        }
        .swipeActions(edge: .trailing) {
            if let f = opp.folderPath {
                Button { nav.openFolder(f) } label: { Label("Folder", systemImage: "folder") }
                    .tint(HelmColor.raisedHigh)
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
            Button { UIPasteboard.general.string = url.absoluteString } label: { Label("Copy link", systemImage: "link") }
        }
        if let f = opp.folderPath {
            MissionFolderActions(nav: nav, path: f)
        }
    }
}

private struct OppRowLabel: View {
    let opp: MissionOpp

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(opp.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(HelmColor.textPrimary)
                .lineLimit(2)
            HStack(spacing: 6) {
                if let d = opp.deadline {
                    Text(MissionDate.label(d))
                        .foregroundStyle(MissionStyle.dueTint(opp.daysLeft))
                } else if !opp.deadlineNote.isEmpty {
                    Text(opp.deadlineNote).lineLimit(1)
                }
                Text(opp.org.isEmpty ? opp.kind : opp.org).lineLimit(1)
            }
            .font(HelmFont.mono(.caption2))
            .foregroundStyle(HelmColor.textTertiary)
            OppTags(opp: opp)
        }
        .padding(.vertical, 2)
    }
}

private struct OppTags: View {
    let opp: MissionOpp

    var body: some View {
        HStack(spacing: 4) {
            MonoTag(text: MissionStyle.sourceTitle(opp.src).lowercased())
            if !opp.stage.isEmpty { MonoTag(text: opp.stage, tint: stageTint) }
            if !opp.fit.isEmpty { MonoTag(text: opp.fit.lowercased(), tint: HelmColor.textSecondary) }
            ForEach(opp.flags.prefix(2), id: \.self) { f in
                MonoTag(text: f, tint: HelmColor.lime)
            }
            if opp.folder != nil {
                Image(systemName: "folder").font(.system(size: 9)).foregroundStyle(HelmColor.textTertiary)
            }
        }
    }

    private var stageTint: Color {
        switch opp.stage {
        case "overdue": return HelmColor.red
        case "needs": return HelmColor.amber
        case "submitted": return HelmColor.lime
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
            VStack(alignment: .leading, spacing: HelmSpace.xl) {
                if let o = opp {
                    OppHeaderCard(opp: o)
                    OppButtons(opp: o)
                    if !o.subs.isEmpty { OppSubsCard(subs: o.subs) }
                } else if mission.loadingFull || mission.data == nil {
                    SkeletonBlock(height: 160, radius: HelmRadius.card)
                } else {
                    HelmEmptyState(title: "Not found", message: "This item is no longer in the latest build.",
                                   showMark: false, systemImage: "scope")
                }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.bottom, HelmSpace.xxl)
        }
        .helmScreen()
        .navigationTitle(opp.map { MissionStyle.sourceTitle($0.src) } ?? "Opportunity")
        .navigationBarTitleDisplayMode(.inline)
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
                Text(opp.org).font(.subheadline).foregroundStyle(HelmColor.textSecondary)
            }
            OppTags(opp: opp)
            OppFacts(opp: opp)
            if !opp.note.isEmpty {
                Text(opp.note)
                    .font(.callout)
                    .foregroundStyle(HelmColor.textPrimary)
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
        VStack(alignment: .leading, spacing: 6) {
            if let d = opp.deadline {
                fact("Deadline", "\(d) (\(MissionDate.label(d)))", tint: MissionStyle.dueTint(opp.daysLeft))
            }
            if !opp.deadlineNote.isEmpty { fact("Note", opp.deadlineNote) }
            if !opp.amount.isEmpty { fact("Amount", opp.amount) }
            if !opp.kind.isEmpty { fact("Kind", opp.kind) }
            if let s = opp.score, s > 0 { fact("Score", String(format: "%.0f", s)) }
            if !opp.when.isEmpty { fact("When", opp.when) }
            if let f = opp.folder { fact("Folder", f) }
        }
    }

    private func fact(_ label: String, _ value: String, tint: Color = HelmColor.textPrimary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
            Text(label)
                .font(HelmFont.mono(.caption2))
                .foregroundStyle(HelmColor.textTertiary)
                .frame(width: 70, alignment: .leading)
            Text(value)
                .font(.footnote)
                .foregroundStyle(tint)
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
                .buttonStyle(HelmSecondaryButtonStyle(tint: HelmColor.lime))
            }
        }
    }
}

private struct OppSubsCard: View {
    let subs: [OppSub]

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "Checklist", trailing: "\(subs.filter(\.done).count)/\(subs.count)")
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                ForEach(Array(subs.enumerated()), id: \.offset) { _, s in
                    HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
                        Image(systemName: s.done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(s.done ? HelmColor.lime : HelmColor.textTertiary)
                        Text(s.text)
                            .font(.footnote)
                            .foregroundStyle(s.done ? HelmColor.textTertiary : HelmColor.textPrimary)
                            .strikethrough(s.done)
                    }
                }
            }
            .padding(HelmSpace.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .helmCard()
        }
    }
}
