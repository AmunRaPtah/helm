import SwiftUI

/// The four ways into Mission, each with the number that says how it is going.
struct MissionTilesSection: View {
    @Environment(MissionNav.self) private var nav
    @Environment(\.dynamicTypeSize) private var typeSize
    let summary: MissionSummary
    let graph: MissionGraph?

    var body: some View {
        Section {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(spacing: HelmSpace.md) { rnd; opps; jobs; map }
                } else {
                    Grid(horizontalSpacing: HelmSpace.md, verticalSpacing: HelmSpace.md) {
                        GridRow { rnd; opps }
                        GridRow { jobs; map }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .missionPlainRow()
        }
    }

    private func count(_ s: TrackStatus) -> Int {
        summary.tracks.reduce(0) { $0 + ($1.status[s.rawValue] ?? 0) }
    }

    private var rnd: some View {
        let drifting = count(.drifting), waiting = count(.waiting)
        var parts: [String] = []
        if drifting > 0 { parts.append("\(drifting) drifting") }
        if waiting > 0 { parts.append("\(waiting) waiting on you") }
        let total = summary.tracks.reduce(0) { $0 + $1.total }
        return tile("R&D", value: "\(total)", unit: total == 1 ? "track" : "tracks",
                    detail: parts.isEmpty ? "On track" : parts.joined(separator: ", "),
                    icon: "flask", id: "mission-browse-projects", route: .projects)
    }

    private var opps: some View {
        tile("Opportunities", value: "\(summary.opps.campaignSubmitted)", unit: goal(summary.opps),
             detail: MissionStyle.needYou(summary.opps.waiting), icon: "sparkles",
             id: "mission-browse-opportunities", route: .oppsBoard, progress: share(summary.opps))
    }

    private var jobs: some View {
        let late = summary.jobs.ladderOverdue
        return tile("Jobs", value: "\(summary.jobs.campaignSubmitted)", unit: goal(summary.jobs),
                    detail: late > 0 ? "\(MissionStyle.plural(late, "ladder step")) overdue"
                                     : MissionStyle.needYou(summary.jobs.waiting),
                    icon: "briefcase", id: "mission-browse-jobs", route: .jobsBoard, progress: share(summary.jobs))
    }

    private var map: some View {
        let review = graph?.suggested.count ?? 0
        return tile("Graph", value: graph.map { "\($0.edges.count)" } ?? "\u{2013}", unit: "links",
                    detail: review > 0 ? "\(review) to review" : "See how it connects",
                    icon: "point.3.connected.trianglepath.dotted", id: "mission-browse-graph", route: .graph(nil))
    }

    private func goal(_ t: CareerTally) -> String { t.goal > 0 ? "of \(t.goal) sent" : "sent" }
    private func share(_ t: CareerTally) -> Double? {
        t.goal > 0 ? Double(t.campaignSubmitted) / Double(t.goal) : nil
    }

    private func tile(_ title: String, value: String, unit: String, detail: String, icon: String,
                      id: String, route: MissionRoute, progress: Double? = nil) -> some View {
        Button {
            Haptics.tap()
            nav.push(route)
        } label: {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                Label(title, systemImage: icon)
                    .labelStyle(TightLabelStyle())
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textSecondary)
                HStack(alignment: .firstTextBaseline, spacing: HelmSpace.xs) {
                    Text(value)
                        .font(.system(.title, weight: .semibold))
                        .foregroundStyle(HelmColor.textPrimary)
                    Text(unit)
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.muted)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Text(detail)
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if let progress { HelmBar(value: progress, tint: HelmColor.success) }
            }
            .padding(HelmSpace.md)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .helmCard()
        }
        .buttonStyle(.pressable)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(id)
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

/// Papers, dossiers and the to-dos that did not make the list.
struct MissionMoreSection: View {
    let held: Int
    let papers: Int?
    let dossiers: Int?

    var body: some View {
        Section {
            NavigationLink(value: MissionRoute.research) {
                HelmNavRow(title: "Papers & dossiers", subtitle: researchDetail,
                           systemImage: "doc.text.magnifyingglass", chevron: false)
            }
            .accessibilityIdentifier("mission-browse-research")
            NavigationLink(value: MissionRoute.held) {
                HelmNavRow(title: "Held back", subtitle: heldDetail, systemImage: "tray", chevron: false)
            }
            .accessibilityIdentifier("mission-held")
        } header: {
            HelmSectionHeader(title: "More")
        }
        .helmRow()
    }

    private var researchDetail: String? {
        guard let papers, let dossiers else { return nil }
        return "\(MissionStyle.plural(papers, "paper")), \(MissionStyle.plural(dossiers, "dossier"))"
    }

    private var heldDetail: String {
        held == 0 ? "Every to-do has been checked" : "\(MissionStyle.plural(held, "to-do")) not on your list, and why"
    }
}
