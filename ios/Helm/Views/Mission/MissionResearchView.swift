import SwiftUI

/// Papers by pipeline stage and application dossiers by category.
struct MissionResearchView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared
    @State private var tab = 0

    var body: some View {
        List {
            Section {
                HelmSegmented(options: [.init(value: 0, label: "Papers"), .init(value: 1, label: "Dossiers")],
                              selection: $tab)
                    .missionPlainRow()
            }
            MissionLoadState(mission: mission)
            if let d = mission.data {
                if tab == 0 { papers(d) } else { dossiers(d) }
            }
        }
        .helmScreen()
        .navigationTitle("Research")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    @ViewBuilder private func papers(_ d: MissionData) -> some View {
        if d.papers.isEmpty {
            MissionEmptyRow(title: "No papers", message: "Manuscripts found on the box show up here.",
                            systemImage: "doc.text")
        } else {
            PaperSections(papers: d.papers, stages: d.stages)
        }
    }

    @ViewBuilder private func dossiers(_ d: MissionData) -> some View {
        if d.dossiers.isEmpty {
            MissionEmptyRow(title: "No dossiers", message: "Application folders found on the box show up here.",
                            systemImage: "folder")
        } else {
            DossierSections(dossiers: d.dossiers)
        }
    }
}

private struct PaperSections: View {
    let papers: [MissionPaper]
    let stages: [String]

    var body: some View {
        ForEach(order, id: \.self) { stage in
            let rows = papers.filter { $0.stage == stage }.sorted { ($0.last ?? 0) > ($1.last ?? 0) }
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { p in PaperRow(paper: p).helmRow() }
                } header: {
                    HelmSectionHeader(title: stage, trailing: "\(rows.count)")
                }
            }
        }
    }

    /// The server's stage order, then any stage it didn't list.
    private var order: [String] {
        var o = stages
        for p in papers where !o.contains(p.stage) { o.append(p.stage) }
        return o
    }
}

private struct PaperRow: View {
    @Environment(MissionNav.self) private var nav
    let paper: MissionPaper

    var body: some View {
        NavigationLink(value: MissionRoute.folder(paper.path)) {
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                Text(paper.title)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(2)
                HStack(spacing: HelmSpace.sm) {
                    if !paper.project.isEmpty { Text(paper.project) }
                    Text("\(paper.files) files")
                    Text(MissionStyle.ago(paper.last))
                }
                .font(HelmFont.caption)
                .monospacedDigit()
                .foregroundStyle(HelmColor.muted)
                .lineLimit(1)
                if paper.inferred { HelmTag(text: "Stage inferred") }
            }
            .padding(.vertical, HelmSpace.xs)
        }
        .contextMenu { MissionFolderActions(nav: nav, path: paper.path) }
    }
}

private struct DossierSections: View {
    let dossiers: [MissionDossier]

    var body: some View {
        ForEach(categories, id: \.self) { cat in
            let rows = dossiers.filter { $0.cat == cat }.sorted { ($0.last ?? 0) > ($1.last ?? 0) }
            Section {
                ForEach(rows) { d in DossierRow(dossier: d).helmRow() }
            } header: {
                HelmSectionHeader(title: MissionStyle.sentence(cat), trailing: "\(rows.count)")
            }
        }
    }

    private var categories: [String] {
        Array(Set(dossiers.map(\.cat))).sorted()
    }
}

private struct DossierRow: View {
    @Environment(MissionNav.self) private var nav
    let dossier: MissionDossier

    var body: some View {
        NavigationLink(value: MissionRoute.folder(dossier.path)) {
            HelmNavRow(title: dossier.name,
                       subtitle: "\(dossier.files) files \u{00B7} \(MissionStyle.ago(dossier.last))",
                       systemImage: "folder", chevron: false)
        }
        .contextMenu { MissionFolderActions(nav: nav, path: dossier.path) }
    }
}

// MARK: - Tasks

/// Every to-do from the task list (the Needs-you queue folds the low ones into one row).
/// Tasks carry no status, only a due date and a priority, so those make the groups.
struct MissionTasksView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared

    var body: some View {
        List {
            MissionLoadState(mission: mission)
            if let tasks = mission.data?.tasks {
                if tasks.isEmpty {
                    MissionEmptyRow(title: "No tasks", message: "To-dos from the box show up here.",
                                    systemImage: "checklist")
                } else {
                    ForEach(MissionTaskGroup.build(tasks)) { g in TaskGroupSection(group: g) }
                }
            }
        }
        .helmScreen()
        .navigationTitle("Tasks")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }
}

/// Dated tasks by how soon they are due, then undated ones by priority.
private struct MissionTaskGroup: Identifiable {
    let title: String
    let tasks: [MissionTask]
    var id: String { title }

    static func build(_ tasks: [MissionTask]) -> [MissionTaskGroup] {
        var overdue: [MissionTask] = [], soon: [MissionTask] = [], later: [MissionTask] = []
        var undated: [MissionTask] = []
        for t in tasks {
            guard let days = t.daysLeft else { undated.append(t); continue }
            if days < 0 { overdue.append(t) } else if days <= 7 { soon.append(t) } else { later.append(t) }
        }
        var groups = [
            MissionTaskGroup(title: "Overdue", tasks: byDate(overdue)),
            MissionTaskGroup(title: "Due within a week", tasks: byDate(soon)),
            MissionTaskGroup(title: "Due later", tasks: byDate(later)),
        ]
        for p in MissionPriority.allCases {
            groups.append(MissionTaskGroup(title: "No date \u{00B7} \(p.rawValue) priority",
                                           tasks: undated.filter { $0.priority == p }))
        }
        return groups.filter { !$0.tasks.isEmpty }
    }

    private static func byDate(_ tasks: [MissionTask]) -> [MissionTask] {
        tasks.sorted { ($0.daysLeft ?? 0) < ($1.daysLeft ?? 0) }
    }
}

private extension MissionTask {
    var daysLeft: Int? { due.flatMap(MissionDate.daysFromToday) }
}

private struct TaskGroupSection: View {
    let group: MissionTaskGroup

    var body: some View {
        Section {
            ForEach(group.tasks) { t in TaskRow(task: t).helmRow() }
        } header: {
            HelmSectionHeader(title: group.title, trailing: "\(group.tasks.count)")
        }
    }
}

private struct TaskRow: View {
    @Environment(MissionNav.self) private var nav
    let task: MissionTask

    var body: some View {
        Button {
            Haptics.tap()
            nav.taskBody = task.asAttention
        } label: {
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(task.title)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                if let due = task.due { dueLine(due) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("task-\(task.id)")
    }

    /// Dated groups mix priorities, so the row says which one it is.
    private func dueLine(_ due: String) -> some View {
        HStack(spacing: HelmSpace.sm) {
            Text("Due \(MissionDate.label(due))")
                .foregroundStyle(MissionStyle.dueTint(MissionDate.daysFromToday(due)))
            Text("\(MissionStyle.sentence(task.priority.rawValue)) priority")
                .foregroundStyle(HelmColor.muted)
        }
        .font(HelmFont.caption)
        .monospacedDigit()
        .lineLimit(1)
    }
}
