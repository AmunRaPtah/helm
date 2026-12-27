import SwiftUI

/// Opportunities: how the application campaign is going and what it needs.
struct MissionOppsBoardView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared

    var body: some View {
        List {
            MissionLoadState(mission: mission)
            if let b = mission.data?.oppsBoard { content(b) }
        }
        .helmScreen()
        .navigationTitle("Opportunities")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    @ViewBuilder private func content(_ b: OppsBoard) -> some View {
        Section {
            VStack(alignment: .leading, spacing: HelmSpace.lg) {
                GoalHeader(sent: b.tally.campaignSubmitted, goal: b.tally.goal, noun: "applications")
                WeekChart(title: "Sent per week", weeks: b.weeks, noun: "sent")
                HStack(alignment: .top, spacing: HelmSpace.md) {
                    MissionStat(value: "\(b.tally.due30)", label: "Due in 30 days")
                    MissionStat(value: "\(b.tally.progress)", label: "In progress")
                    MissionStat(value: "\(b.tally.won)", label: "Won")
                    MissionStat(value: "\(b.lost)", label: "Not selected")
                }
            }
            .missionCard()
            .missionPlainRow()
        }
        CareerStageSection(area: .opportunity, opps: mission.data?.opps ?? [])
        if !b.groups.isEmpty {
            Section {
                ForEach(b.groups) { g in
                    NavigationLink(value: MissionRoute.opportunities(OppFilter(stage: .all, group: g.name))) {
                        HelmNavRow(title: g.name, subtitle: detail(g), systemImage: icon(g.name), chevron: false) {
                            CountText(g.open)
                        }
                    }
                    .accessibilityIdentifier("opp-group-\(g.name)")
                    .helmRow()
                }
            } header: {
                HelmSectionHeader(title: "By kind", trailing: "\(b.open) open")
            }
        }
    }

    private func detail(_ g: OppsBoard.Group) -> String {
        var parts = ["\(g.submitted) sent"]
        if g.waiting > 0 { parts.append(MissionStyle.needYou(g.waiting)) }
        if g.won > 0 { parts.append("\(g.won) won") }
        return parts.joined(separator: ", ")
    }

    private func icon(_ name: String) -> String {
        switch name {
        case "Study": return "graduationcap"
        case "Fellowships": return "person.crop.rectangle.stack"
        case "Grants & prizes": return "rosette"
        case "Accelerators": return "arrow.up.forward.circle"
        case "Events": return "calendar"
        default: return "sparkles"
        }
    }
}

private struct CountText: View {
    let count: Int
    init(_ count: Int) { self.count = count }

    var body: some View {
        Text("\(count)")
            .font(HelmFont.subhead)
            .monospacedDigit()
            .foregroundStyle(HelmColor.textSecondary)
    }
}

/// Applications by stage, each opening its filtered list, then the next few
/// with a deadline.
private struct CareerStageSection: View {
    let area: OppArea
    let opps: [MissionOpp]

    var body: some View {
        let mine = opps.filter { $0.area == area }
        Section {
            ForEach([OppStage.needs, .overdue, .todo, .drafted, .submitted]) { s in
                let n = mine.filter { $0.matches(s) }.count
                if n > 0 {
                    NavigationLink(value: MissionRoute.opportunities(OppFilter(area: area, stage: s))) {
                        HelmNavRow(title: s.title, systemImage: icon(s), chevron: false) { CountText(n) }
                    }
                    .accessibilityIdentifier("career-stage-\(s.rawValue)")
                    .helmRow()
                }
            }
        } header: {
            HelmSectionHeader(title: "Applications")
        }
        let next = mine.filter { $0.isOpen && (0...30).contains($0.daysLeft ?? -1) }
            .sorted { ($0.daysLeft ?? 0) < ($1.daysLeft ?? 0) }
            .prefix(5)
        if !next.isEmpty {
            Section {
                ForEach(next) { OppRow(opp: $0).helmRow() }
            } header: {
                HelmSectionHeader(title: "Next deadlines")
            }
        }
    }

    private func icon(_ s: OppStage) -> String {
        switch s {
        case .needs: return "hand.raised"
        case .overdue: return "exclamationmark.circle"
        case .drafted: return "doc.text"
        case .submitted: return "paperplane"
        default: return "circle"
        }
    }
}

/// Jobs: applications, the career ladder, upskilling and freelance work.
struct MissionJobsView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared

    var body: some View {
        List {
            MissionLoadState(mission: mission)
            if let b = mission.data?.jobsBoard { content(b) }
        }
        .helmScreen()
        .navigationTitle("Jobs")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    @ViewBuilder private func content(_ b: JobsBoard) -> some View {
        Section {
            VStack(alignment: .leading, spacing: HelmSpace.lg) {
                GoalHeader(sent: b.tally.campaignSubmitted, goal: b.tally.goal, noun: "applications")
                WeekChart(title: "Sent per week", weeks: b.weeks, noun: "sent")
                HStack(alignment: .top, spacing: HelmSpace.md) {
                    MissionStat(value: "\(b.matches)", label: "Matches found")
                    MissionStat(value: "\(b.tally.progress)", label: "In progress")
                    MissionStat(value: "\(b.tally.won)", label: "Offers")
                }
                if b.sources.count > 1 {
                    Text("Sent through " + b.sources.map { "\($0.name) (\($0.count))" }.joined(separator: ", "))
                        .font(HelmFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(HelmColor.muted)
                }
            }
            .missionCard()
            .missionPlainRow()
        }
        CareerStageSection(area: .job, opps: mission.data?.opps ?? [])
        if b.ladderTotal > 0 { ladder(b) }
        if !b.courses.isEmpty { FoldingSection(title: "Upskilling", rows: b.courses) { CourseRow(course: $0) } }
        if !b.platforms.isEmpty { FoldingSection(title: "Freelance", rows: b.platforms) { PlatformRow(platform: $0) } }
        if !b.metrics.isEmpty { FoldingSection(title: "Targets", rows: b.metrics) { MetricRow(metric: $0) } }
    }

    private func ladder(_ b: JobsBoard) -> some View {
        Section {
            NavigationLink(value: MissionRoute.ladder) {
                HStack(spacing: HelmSpace.md) {
                    HelmRing(value: Double(b.ladderDone) / Double(b.ladderTotal), tint: HelmColor.success)
                    VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                        Text("\(b.ladderDone) of \(b.ladderTotal) steps done")
                            .font(HelmFont.body)
                            .foregroundStyle(HelmColor.textPrimary)
                        if b.ladderOverdue > 0 {
                            Label("\(b.ladderOverdue) overdue", systemImage: "exclamationmark.circle")
                                .labelStyle(TightLabelStyle())
                                .font(HelmFont.caption)
                                .foregroundStyle(HelmColor.danger)
                        }
                    }
                    .monospacedDigit()
                }
                .padding(.vertical, HelmSpace.xs)
            }
            .accessibilityIdentifier("jobs-ladder")
            .helmRow()
            ForEach(nextSteps(b)) { StepRow(step: $0).helmRow() }
        } header: {
            HelmSectionHeader(title: "Career ladder")
        }
    }

    /// The three open steps due soonest, late ones included.
    private func nextSteps(_ b: JobsBoard) -> [JobsBoard.Step] {
        Array(b.steps.filter { !$0.done && $0.due != nil }.sorted { ($0.due ?? "") < ($1.due ?? "") }.prefix(3))
    }
}

/// A section showing its first three rows until opened up.
private struct FoldingSection<Item: Identifiable, Row: View>: View {
    let title: String
    let rows: [Item]
    @ViewBuilder let row: (Item) -> Row
    @State private var expanded = false

    var body: some View {
        Section {
            ForEach(expanded ? rows : Array(rows.prefix(3))) { row($0).helmRow() }
            if rows.count > 3 { MissionMoreRow(count: rows.count, expanded: $expanded).helmRow() }
        } header: {
            HelmSectionHeader(title: title, trailing: "\(rows.count)")
        }
    }
}

/// Title, a quiet facts line and an optional note; tap to read the note in full.
private struct CareerRow: View {
    let title: String
    let facts: [String]
    var note = ""
    @State private var open = false

    var body: some View {
        Button {
            withHelmAnimation(HelmMotion.smooth) { open.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(title)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(open ? nil : 2)
                if !facts.isEmpty {
                    Text(facts.joined(separator: ", "))
                        .font(HelmFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(open ? nil : 2)
                }
                if !note.isEmpty {
                    Text(note)
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.muted)
                        .lineLimit(open ? nil : 2)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

private struct CourseRow: View {
    let course: JobsBoard.Course

    var body: some View {
        CareerRow(title: course.title, facts: facts)
    }

    private var facts: [String] {
        var out = [MissionStyle.sentence(course.state)]
        if let d = course.due { out.append("due \(MissionDate.label(d))") }
        if !course.hours.isEmpty { out.append("\(course.hours) h") }
        out.append(course.cost)
        return out.filter { !$0.isEmpty }
    }
}

private struct PlatformRow: View {
    let platform: JobsBoard.Platform

    var body: some View {
        CareerRow(title: platform.name, facts: facts, note: platform.note)
    }

    private var facts: [String] {
        var out: [String] = []
        if platform.submitted > 0 { out.append("\(platform.submitted) sent") }
        if platform.waiting > 0 { out.append(MissionStyle.needYou(platform.waiting)) }
        if !platform.pay.isEmpty { out.append(platform.pay) }
        return out
    }
}

private struct MetricRow: View {
    let metric: JobsBoard.Metric

    var body: some View {
        CareerRow(title: metric.name, facts: metric.target.isEmpty ? [] : ["Target: \(metric.target)"],
                  note: metric.baseline.isEmpty ? "" : "Started at: \(metric.baseline)")
    }
}

/// One rung of the ladder. The proof is what shows it is done.
private struct StepRow: View {
    let step: JobsBoard.Step

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HelmSpace.md) {
            Image(systemName: icon)
                .foregroundStyle(step.done ? HelmColor.success : step.overdue ? HelmColor.danger : HelmColor.muted)
                .accessibilityLabel(step.done ? "Done" : step.overdue ? "Overdue" : "To do")
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(step.text)
                    .font(HelmFont.subhead)
                    .foregroundStyle(step.done ? HelmColor.muted : HelmColor.textPrimary)
                if !step.done, let d = step.due {
                    Text("Due \(MissionDate.label(d))")
                        .font(HelmFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(MissionStyle.dueTint(MissionDate.daysFromToday(d)))
                }
                if !step.proof.isEmpty {
                    Text("Proof: \(step.proof)").font(HelmFont.caption).foregroundStyle(HelmColor.muted)
                }
                if step.decision, !step.done { HelmTag(text: "Your decision", systemImage: "hand.raised") }
            }
        }
        .padding(.vertical, HelmSpace.xs)
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        step.done ? "checkmark.circle.fill" : step.overdue ? "exclamationmark.circle" : "circle"
    }
}

/// The whole career ladder, phase by phase.
struct MissionLadderView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared
    @State private var showDone = false

    var body: some View {
        List {
            MissionLoadState(mission: mission)
            if let b = mission.data?.jobsBoard {
                if b.steps.isEmpty {
                    MissionEmptyRow(title: "No ladder yet", message: "Its steps come from the career tracker on the box.",
                                    systemImage: "stairs")
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: HelmSpace.md) {
                            HStack(alignment: .top, spacing: HelmSpace.md) {
                                MissionStat(value: "\(b.ladderDone)/\(b.ladderTotal)", label: "Done")
                                MissionStat(value: "\(b.ladderOverdue)", label: "Overdue",
                                            tint: b.ladderOverdue > 0 ? HelmColor.danger : HelmColor.textPrimary)
                            }
                            HelmBar(value: Double(b.ladderDone) / Double(max(1, b.ladderTotal)), tint: HelmColor.success, height: 6)
                            ForEach(b.status, id: \.self) { s in
                                Text(s).font(HelmFont.subhead).foregroundStyle(HelmColor.textSecondary)
                            }
                            Toggle("Show finished steps", isOn: $showDone)
                                .font(HelmFont.subhead)
                                .tint(HelmColor.success)
                        }
                        .missionCard()
                        .missionPlainRow()
                    }
                    ForEach(b.phases, id: \.self) { phase(b, $0) }
                }
            }
        }
        .helmScreen()
        .navigationTitle("Career ladder")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    @ViewBuilder private func phase(_ b: JobsBoard, _ name: String) -> some View {
        let all = b.steps.filter { $0.phase == name }
        let rows = showDone ? all : all.filter { !$0.done }
        if !rows.isEmpty {
            Section {
                ForEach(rows) { StepRow(step: $0).helmRow() }
            } header: {
                HelmSectionHeader(title: name, trailing: "\(all.filter(\.done).count)/\(all.count)")
            }
        }
    }
}
