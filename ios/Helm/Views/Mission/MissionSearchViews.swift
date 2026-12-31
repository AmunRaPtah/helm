import SwiftUI

/// Search results on the Mission home, grouped by what they are. Choosing one
/// goes to where that thing lives.
struct MissionSearchRows: View {
    @Environment(MissionNav.self) private var nav
    let hits: [MissionHit]?
    let error: String?

    private struct HitGroup: Identifiable {
        let type: String
        var hits: [MissionHit]
        var id: String { type }
    }

    private var mission: MissionStore { .shared }

    var body: some View {
        if let error {
            HelmErrorCard(message: error).missionPlainRow()
        } else if let hits {
            if hits.isEmpty {
                MissionEmptyRow(title: "No matches", message: "Nothing in Mission has all of those words.",
                                systemImage: "magnifyingglass")
            }
            ForEach(groups(hits)) { g in
                Section {
                    ForEach(g.hits) { h in
                        Button { open(h) } label: {
                            HelmNavRow(title: h.title.isEmpty ? "Untitled" : h.title, subtitle: subtitle(h),
                                       systemImage: h.icon)
                        }
                        .buttonStyle(.pressable)
                        .accessibilityIdentifier("hit-\(h.type)-\(h.id)")
                        .helmRow()
                    }
                } header: {
                    HelmSectionHeader(title: MissionHit.groupTitle(g.type), trailing: "\(g.hits.count)")
                }
            }
        } else {
            MissionLoadingRows()
        }
    }

    /// Known kinds in a fixed order, each keeping the box's ranking; anything newer goes last.
    private func groups(_ hits: [MissionHit]) -> [HitGroup] {
        var out = MissionHit.order.map { HitGroup(type: $0, hits: []) } + [HitGroup(type: "other", hits: [])]
        for h in hits {
            let i = MissionHit.order.firstIndex(of: h.type) ?? out.count - 1
            out[i].hits.append(h)
        }
        return out.filter { !$0.hits.isEmpty }
    }

    private func subtitle(_ h: MissionHit) -> String? {
        var parts: [String] = []
        if let d = h.due { parts.append(MissionStyle.sentence(MissionDate.label(d))) }
        if !h.sub.isEmpty { parts.append(MissionStyle.sentence(h.sub)) }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    private func open(_ h: MissionHit) {
        Haptics.tap()
        switch h.type {
        case "todo", "decision":
            if let id = h.itemId,
               let row = mission.plan?.row(id) ?? mission.summary?.attention.first(where: { $0.id == id }) {
                nav.detail = row
            } else {
                HelmToast.info("That is no longer on your list.")
            }
        case "held":
            if let row = mission.data?.held.first(where: { $0.id == h.itemId }) {
                nav.detail = row
            } else {
                nav.push(.held)
            }
        case "track":
            nav.push(h.itemId.map { MissionRoute.project($0) } ?? MissionRoute.projects)
        case "opp":
            let same = (mission.data?.opps ?? []).filter { $0.oppId == h.itemId }
            if let o = same.first(where: { $0.title == h.title }) ?? same.first {
                nav.push(.opp(o.id))
            } else {
                nav.push(h.area == "job" ? .jobsBoard : .oppsBoard)
            }
        case "paper", "dossier":
            nav.push(h.path.map { MissionRoute.folder($0) } ?? MissionRoute.research)
        case "note":
            nav.push(h.itemId.map { MissionRoute.note(NoteTarget(id: $0)) } ?? MissionRoute.notebook)
        case "source":
            nav.push(h.itemId.map { MissionRoute.source($0, nil) } ?? MissionRoute.notebook)
        default:
            if let p = h.path { nav.push(.folder(p)) }
        }
    }
}
