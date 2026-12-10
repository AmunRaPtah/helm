import SwiftUI

/// Papers by pipeline stage and application dossiers by category.
struct MissionResearchView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared
    @State private var tab = 0

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $tab) {
                    Text("Papers").tag(0)
                    Text("Dossiers").tag(1)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            if let e = mission.error, mission.data == nil {
                MissionErrorBanner(message: e).listRowBackground(Color.clear)
            }
            if mission.data == nil && mission.error == nil {
                MissionLoadingRows()
            }
            if tab == 0 {
                PaperSections(papers: mission.data?.papers ?? [], stages: mission.data?.stages ?? [])
            } else {
                DossierSections(dossiers: mission.data?.dossiers ?? [])
            }
        }
        .helmScreen()
        .navigationTitle("Research")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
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
            VStack(alignment: .leading, spacing: 4) {
                Text(paper.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if !paper.project.isEmpty { Text(paper.project).lineLimit(1) }
                    Text("\(paper.files) files")
                    Text(MissionStyle.ago(paper.last))
                    if paper.inferred { MonoTag(text: "stage inferred", tint: HelmColor.textTertiary) }
                }
                .font(HelmFont.mono(.caption2))
                .foregroundStyle(HelmColor.textTertiary)
            }
            .padding(.vertical, 2)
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
                HelmSectionHeader(title: cat.replacingOccurrences(of: "-", with: " "), trailing: "\(rows.count)")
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
            HStack(spacing: HelmSpace.md) {
                MissionIconBadge(systemImage: "folder")
                VStack(alignment: .leading, spacing: 2) {
                    Text(dossier.name)
                        .font(HelmFont.mono(.subheadline, weight: .medium))
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(1)
                    Text("\(dossier.files) files \u{00B7} \(MissionStyle.ago(dossier.last))")
                        .font(HelmFont.mono(.caption2))
                        .foregroundStyle(HelmColor.textTertiary)
                }
            }
        }
        .contextMenu { MissionFolderActions(nav: nav, path: dossier.path) }
    }
}

// MARK: - Tasks

/// Every to-do from the task list (the Needs-you queue folds the low ones into one row).
struct MissionTasksView: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var mission = MissionStore.shared

    var body: some View {
        List {
            if mission.data == nil && mission.error == nil {
                MissionLoadingRows()
            }
            ForEach(MissionPriority.allCases) { p in
                let rows = (mission.data?.tasks ?? []).filter { $0.priority == p }
                if !rows.isEmpty {
                    Section {
                        ForEach(rows) { t in TaskRow(task: t).helmRow() }
                    } header: {
                        HelmSectionHeader(title: p.title, trailing: "\(rows.count)")
                    }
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

private struct TaskRow: View {
    @Environment(MissionNav.self) private var nav
    let task: MissionTask

    var body: some View {
        Button {
            Haptics.tap()
            nav.taskBody = task.asAttention
        } label: {
            HStack(spacing: HelmSpace.md) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(HelmColor.textPrimary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                    if let due = task.due {
                        Text("due \(MissionDate.label(due))")
                            .font(HelmFont.mono(.caption2))
                            .foregroundStyle(MissionStyle.dueTint(MissionDate.daysFromToday(due)))
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(HelmPressStyle())
    }
}
