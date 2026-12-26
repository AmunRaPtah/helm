import SwiftUI

/// Every project on the box, grouped by theme, most recently touched first.
struct MissionProjectsView: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var mission = MissionStore.shared
    @State private var query = ""
    @State private var liveOnly = false

    var body: some View {
        List {
            MissionLoadState(mission: mission)
            if mission.data != nil && groups.isEmpty {
                MissionEmptyRow(title: "No projects", message: emptyMessage, systemImage: "hammer")
            }
            ForEach(groups, id: \.theme) { g in
                Section {
                    ForEach(g.projects) { p in
                        ProjectRow(project: p).helmRow()
                    }
                } header: {
                    HelmSectionHeader(title: g.theme, trailing: "\(g.projects.count)")
                }
            }
        }
        .helmScreen()
        .navigationTitle("Projects")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Name, theme or description")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Haptics.selection(); liveOnly.toggle() } label: {
                    Image(systemName: liveOnly ? "dot.radiowaves.left.and.right" : "line.3.horizontal.decrease.circle")
                }
                .tint(liveOnly ? HelmColor.lime : HelmColor.textSecondary)
                .accessibilityIdentifier("projects-live-only")
                .accessibilityLabel(liveOnly ? "Show all projects" : "Show live projects only")
            }
        }
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    private var emptyMessage: String {
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { return "Nothing matches \u{201C}\(q)\u{201D}." }
        return liveOnly ? "Nothing live right now." : "The latest build found no projects."
    }

    private func matches(_ p: MissionProject, _ q: String) -> Bool {
        if liveOnly && p.live.isEmpty { return false }
        if q.isEmpty { return true }
        let hay = "\(p.name) \(p.desc) \(p.theme)".lowercased()
        return hay.contains(q)
    }

    private struct ThemeGroup {
        let theme: String
        let projects: [MissionProject]
    }

    private var groups: [ThemeGroup] {
        guard let d = mission.data else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = d.projects.filter { matches($0, q) }
        let byTheme = Dictionary(grouping: list, by: \.theme)
        let order = d.themeOrder + byTheme.keys.filter { !d.themeOrder.contains($0) }.sorted()
        return order.compactMap { (t: String) -> ThemeGroup? in
            guard let ps = byTheme[t], !ps.isEmpty else { return nil }
            return ThemeGroup(theme: t, projects: ps.sorted { ($0.last ?? 0) > ($1.last ?? 0) })
        }
    }
}

private struct ProjectRow: View {
    @Environment(MissionNav.self) private var nav
    let project: MissionProject

    var body: some View {
        NavigationLink(value: MissionRoute.project(project.path)) {
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                HStack(spacing: HelmSpace.sm) {
                    Text(project.name)
                        .font(HelmFont.body)
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(1)
                    LiveBadges(live: project.live, compact: true)
                    Spacer(minLength: 0)
                }
                if !project.desc.isEmpty {
                    Text(project.desc)
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(2)
                }
                ProjectActivity(project: project)
            }
            .padding(.vertical, HelmSpace.xs)
        }
        .swipeActions(edge: .leading) {
            Button { nav.startChat(in: project.path) } label: { Label("New chat", systemImage: "plus.bubble") }
                .tint(HelmColor.raised)
        }
        .swipeActions(edge: .trailing) {
            Button { nav.openFolder(project.path) } label: { Label("Folder", systemImage: "folder") }
                .tint(HelmColor.raised)
        }
        .contextMenu { MissionFolderActions(nav: nav, path: project.path) }
    }
}

/// "2h ago · 12 commits in 30d" with a small activity meter.
private struct ProjectActivity: View {
    let project: MissionProject

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            Text(MissionStyle.ago(project.last))
            if project.git {
                ActivityMeter(commits30: project.commits30)
                Text("\(project.commits30) commit\(project.commits30 == 1 ? "" : "s") in 30d")
            }
        }
        .font(HelmFont.caption)
        .monospacedDigit()
        .foregroundStyle(HelmColor.muted)
        .lineLimit(1)
    }
}

/// Five pips filled on a rough log scale of commits in the last 30 days.
private struct ActivityMeter: View {
    let commits30: Int

    private var level: Int {
        switch commits30 {
        case 0: return 0
        case 1...2: return 1
        case 3...9: return 2
        case 10...29: return 3
        case 30...79: return 4
        default: return 5
        }
    }

    var body: some View {
        HStack(spacing: HelmSpace.xxs) {
            ForEach(0..<5, id: \.self) { i in
                Capsule()
                    .fill(i < level ? HelmColor.textSecondary : HelmColor.fill)
                    .frame(width: HelmSpace.xs, height: HelmSpace.sm)
            }
        }
        .accessibilityHidden(true)
    }
}

/// service / tmux / container markers for a project's live processes.
struct LiveBadges: View {
    let live: [String]
    var compact = false

    var body: some View {
        if compact {
            HStack(spacing: HelmSpace.xs) {
                ForEach(kinds, id: \.self) { k in
                    Image(systemName: Self.icon(k))
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.lime)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(live.isEmpty ? "" : "Live: \(kinds.joined(separator: ", "))")
            .accessibilityHidden(live.isEmpty)
        } else {
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                ForEach(live, id: \.self) { l in
                    HelmTag(text: l, systemImage: Self.icon(Self.kind(l)), tint: HelmColor.lime)
                }
            }
        }
    }

    private var kinds: [String] {
        var seen: [String] = []
        for l in live { let k = Self.kind(l); if !seen.contains(k) { seen.append(k) } }
        return seen
    }

    static func kind(_ entry: String) -> String {
        String(entry.split(separator: " ", maxSplits: 1).first ?? "")
    }

    static func icon(_ kind: String) -> String {
        switch kind {
        case "service": return "gearshape.2"
        case "tmux": return "rectangle.split.3x1"
        case "container": return "shippingbox"
        default: return "dot.radiowaves.left.and.right"
        }
    }
}

/// One project: what it is, what's running, and the two ways into it.
struct MissionProjectDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var mission = MissionStore.shared
    let path: String

    private var project: MissionProject? { mission.data?.projects.first { $0.path == path } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HelmSpace.section) {
                if let p = project {
                    if let e = mission.fullError {
                        HelmErrorCard(message: e, retry: { await mission.loadFull(store.api) })
                    }
                    ProjectHeaderCard(project: p).fadeSlideIn()
                    actions
                    if !p.live.isEmpty {
                        VStack(alignment: .leading, spacing: HelmSpace.sm) {
                            HelmSectionHeader(title: "Live", trailing: "\(p.live.count)")
                            LiveBadges(live: p.live)
                        }
                    }
                } else {
                    // The folder is known from the path, so the actions work regardless.
                    MissionDetailFallback(mission: mission, systemImage: "hammer")
                    actions
                }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.bottom, HelmSpace.xxl)
        }
        .helmScreen()
        .navigationTitle(project?.name ?? (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    private var actions: some View {
        VStack(spacing: HelmSpace.sm) {
            Button { nav.startChat(in: path) } label: {
                Label("New chat here", systemImage: "plus.bubble")
            }
            .buttonStyle(HelmPrimaryButtonStyle())
            Button { nav.openFolder(path) } label: {
                Label("Open folder", systemImage: "folder").frame(maxWidth: .infinity)
            }
            .buttonStyle(HelmSecondaryButtonStyle())
        }
    }
}

private struct ProjectHeaderCard: View {
    let project: MissionProject

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            HStack(spacing: HelmSpace.sm) {
                HelmTag(text: project.theme)
                if !project.live.isEmpty { HelmTag(text: "Live", tint: HelmColor.lime) }
            }
            if !project.desc.isEmpty {
                Text(project.desc)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.prose)
            }
            Text(project.path)
                .font(HelmFont.mono())
                .foregroundStyle(HelmColor.muted)
                .textSelection(.enabled)
            HStack(spacing: HelmSpace.lg) {
                stat("Last touched", MissionStyle.ago(project.last))
                if project.git {
                    stat("Commits", "\(project.commits)")
                    stat("Last 30d", "\(project.commits30)")
                }
            }
        }
        .padding(HelmSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .helmCard()
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.xxs) {
            Text(value)
                .font(HelmFont.subhead)
                .monospacedDigit()
                .foregroundStyle(HelmColor.textPrimary)
            Text(label)
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
        }
        .accessibilityElement(children: .combine)
    }
}
