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
        .navigationTitle("Papers & dossiers")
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
                    Text(MissionStyle.plural(paper.files, "file"))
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
                       subtitle: "\(MissionStyle.plural(dossier.files, "file")) \u{00B7} \(MissionStyle.ago(dossier.last))",
                       systemImage: "folder", chevron: false)
        }
        .contextMenu { MissionFolderActions(nav: nav, path: dossier.path) }
    }
}
