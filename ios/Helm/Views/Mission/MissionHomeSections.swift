import SwiftUI

/// The ways into the rest of Mission, each with the number that says how it is going.
struct MissionBrowseSection: View {
    let summary: MissionSummary?
    let graph: MissionGraph?
    let papers: Int?
    let dossiers: Int?

    var body: some View {
        Section {
            link("R&D", rnd, "flask", "mission-browse-projects", .projects)
            link("Opportunities", summary.map { career($0.opps) }, "sparkles", "mission-browse-opportunities", .oppsBoard)
            link("Jobs", summary.map { jobs($0.jobs) }, "briefcase", "mission-browse-jobs", .jobsBoard)
            link("Graph", graphDetail, "point.3.connected.trianglepath.dotted", "mission-browse-graph", .graph(nil))
            link("Papers & dossiers", research, "doc.text.magnifyingglass", "mission-browse-research", .research)
        } header: {
            HelmSectionHeader(title: "Browse")
        }
        .helmRow()
    }

    private func link(_ title: String, _ subtitle: String?, _ icon: String, _ id: String,
                      _ route: MissionRoute) -> some View {
        NavigationLink(value: route) {
            HelmNavRow(title: title, subtitle: subtitle, systemImage: icon, chevron: false)
        }
        .accessibilityIdentifier(id)
    }

    private func count(_ s: TrackStatus) -> Int {
        (summary?.tracks ?? []).reduce(0) { $0 + ($1.status[s.rawValue] ?? 0) }
    }

    private var rnd: String? {
        guard let summary else { return nil }
        let total = summary.tracks.reduce(0) { $0 + $1.total }
        var parts = [MissionStyle.plural(total, "track")]
        let drifting = count(.drifting), waiting = count(.waiting)
        if drifting > 0 { parts.append("\(drifting) drifting") }
        if waiting > 0 { parts.append("\(waiting) waiting on you") }
        return parts.joined(separator: ", ")
    }

    private func sent(_ t: CareerTally) -> String {
        t.goal > 0 ? "\(t.campaignSubmitted) of \(t.goal) sent" : "\(t.campaignSubmitted) sent"
    }

    private func career(_ t: CareerTally) -> String {
        t.waiting > 0 ? "\(sent(t)), \(MissionStyle.needYou(t.waiting))" : sent(t)
    }

    private func jobs(_ t: CareerTally) -> String {
        t.ladderOverdue > 0 ? "\(sent(t)), \(MissionStyle.plural(t.ladderOverdue, "ladder step")) overdue" : career(t)
    }

    private var graphDetail: String? {
        guard let graph else { return nil }
        let review = graph.suggested.count
        let links = MissionStyle.plural(graph.edges.count, "link")
        return review > 0 ? "\(links), \(review) to review" : links
    }

    private var research: String? {
        guard let papers, let dossiers else { return nil }
        return "\(MissionStyle.plural(papers, "paper")), \(MissionStyle.plural(dossiers, "dossier"))"
    }
}

/// Tracks that are drifting or waiting on the user.
struct MissionOffTrackSection: View {
    let tracks: [MissionTrack]

    private var limit: Int { 4 }

    var body: some View {
        let rows = tracks.filter(\.status.needsLook).sorted(by: MissionTrack.byStatus)
        if !rows.isEmpty {
            Section {
                ForEach(rows.prefix(limit)) { TrackRow(track: $0).helmRow() }
                if rows.count > limit {
                    NavigationLink(value: MissionRoute.projects) {
                        Text("See all \(rows.count)")
                            .font(HelmFont.subhead)
                            .foregroundStyle(HelmColor.textSecondary)
                            .frame(minHeight: 44)
                    }
                    .helmRow()
                }
            } header: {
                HelmSectionHeader(title: "Off track", trailing: "\(rows.count)")
            }
        }
    }
}
