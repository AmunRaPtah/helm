import SwiftUI

// The Today page: the sections of the Mission home, top to bottom.

/// The headline, how much work is in focus and how fresh the page is.
struct MissionTodayHeader: View {
    @Environment(AppStore.self) private var store
    let mission: MissionStore
    let plan: MissionPlan

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                if !headline.isEmpty {
                    Text(headline)
                        .font(HelmFont.title)
                        .foregroundStyle(HelmColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("mission-headline")
                }
                if let load {
                    Text(load)
                        .font(HelmFont.subhead)
                        .monospacedDigit()
                        .foregroundStyle(HelmColor.textSecondary)
                }
                if clear {
                    Label {
                        Text("New to-dos and decisions show up here.").foregroundStyle(HelmColor.textSecondary)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(HelmColor.success)
                    }
                    .labelStyle(TightLabelStyle())
                    .font(HelmFont.subhead)
                }
                freshness
                if let e = mission.planError {
                    HelmErrorCard(message: e, retry: { await mission.refreshHome(store.api) })
                }
                ForEach(buildErrors, id: \.self) { e in
                    Label {
                        Text(e).foregroundStyle(HelmColor.textSecondary).lineLimit(3)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(HelmColor.warning)
                    }
                    .labelStyle(TightLabelStyle())
                    .font(HelmFont.caption)
                }
            }
            .missionPlainRow()
        }
        .listSectionSpacing(HelmSpace.sm)
    }

    /// Nothing to do and nothing to decide.
    private var clear: Bool { plan.focus.isEmpty && plan.decisions.isEmpty }

    /// The box writes it. An older box sends none, so the empty page still says so.
    private var headline: String {
        plan.headline.isEmpty && clear ? "Nothing needs you today" : plan.headline
    }

    /// "About 2 h 20 min in focus", and how many rows nobody has put a time on.
    private var load: String? {
        guard !plan.focus.isEmpty else { return nil }
        let unknown = plan.loadUnknown
        if plan.loadMinutes > 0 {
            let known = "About \(MissionStyle.span(plan.loadMinutes)) in focus"
            return unknown > 0 ? "\(known), \(unknown) with no estimate" : known
        }
        return unknown > 0 ? "\(MissionStyle.plural(unknown, "to-do")) in focus, no estimate yet" : nil
    }

    private var buildErrors: [String] {
        plan.errors.keys.sorted().map { "\($0): \(plan.errors[$0] ?? "")" }
    }

    private var busy: Bool { mission.rebuilding || plan.building }

    private var freshness: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            HStack(spacing: HelmSpace.sm) {
                if busy { ProgressView().controlSize(.small).tint(HelmColor.lime) }
                Text(freshText(ctx.date))
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.muted)
                Spacer()
                if plan.isStale(now: ctx.date) && !busy {
                    HelmTag(text: "Stale", tint: HelmColor.warning)
                }
            }
        }
    }

    private func freshText(_ now: Date) -> String {
        if busy { return "Rebuilding on the box\u{2026}" }
        guard let d = plan.generatedDate else { return "No build yet" }
        let secs = max(0, Int(now.timeIntervalSince(d)))
        if secs < 60 { return "Updated just now" }
        return "Updated \(Fmt.duration(secs)) ago"
    }
}

/// What to do today: at most six rows, each with the button that hands it on.
struct MissionFocusSection: View {
    let items: [AttentionItem]

    var body: some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { FocusRow(item: $0).helmRow() }
            } header: {
                HelmSectionHeader(title: "Focus", trailing: "\(items.count)")
            }
        }
    }
}

/// Chats that took a to-do, a decision or a track, working ones first.
struct MissionAgentsSection: View {
    let agents: [MissionPlan.Agent]
    @State private var expanded = false

    private var limit: Int { 4 }
    private var folds: Bool { agents.count > limit + 1 }

    var body: some View {
        if !agents.isEmpty {
            Section {
                ForEach(expanded || !folds ? agents : Array(agents.prefix(limit))) { AgentRow(agent: $0).helmRow() }
                if folds { MissionMoreRow(count: agents.count, expanded: $expanded).helmRow() }
            } header: {
                HelmSectionHeader(title: "Agents at work", trailing: working > 0 ? "\(working) working" : nil)
            }
        }
    }

    private var working: Int { agents.filter(\.chat.isWorking).count }
}

private struct AgentRow: View {
    @Environment(MissionNav.self) private var nav
    let agent: MissionPlan.Agent

    var body: some View {
        Button {
            nav.openChat(agent.chat.id)
        } label: {
            HStack(spacing: HelmSpace.md) {
                mark
                VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                    Text(agent.title.isEmpty ? "Chat" : agent.title)
                        .font(HelmFont.body)
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(2)
                    Text(state)
                        .font(HelmFont.caption)
                        .foregroundStyle(agent.chat.isWorking ? HelmColor.textSecondary : HelmColor.muted)
                        .lineLimit(1)
                    if !agent.answer.isEmpty {
                        Text("You said: \(agent.answer)")
                            .font(HelmFont.caption)
                            .foregroundStyle(HelmColor.textSecondary)
                            .lineLimit(2)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: HelmSpace.sm)
                Image(systemName: "chevron.right")
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(HelmColor.muted)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the chat")
        .accessibilityIdentifier("agent-\(agent.item)")
        .contextMenu {
            Button { nav.openChat(agent.chat.id) } label: { Label("Open chat", systemImage: "bubble.left") }
            if let t = agent.trackId {
                Button { nav.push(.project(t)) } label: { Label("Open track", systemImage: "flask") }
            }
            Button { MissionNav.copy(agent.title) } label: { Label("Copy title", systemImage: "doc.on.doc") }
        }
    }

    /// Lime only while the agent is working.
    private var mark: some View {
        ZStack {
            RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).fill(HelmColor.fill)
            if agent.chat.isWorking {
                PulseDot(color: HelmColor.lime, size: 8)
            } else {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HelmColor.success)
            }
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }

    private var state: String {
        if agent.chat.isWorking {
            guard let s = agent.started, s > 0 else { return "Agent working" }
            return "Agent working, started \(MissionStyle.ago(s))"
        }
        guard let u = agent.chat.updated, u > 0 else { return "Agent finished" }
        return "Agent finished \(MissionStyle.ago(u))"
    }
}

/// The rest of the week, as compact rows.
struct MissionWeekSection: View {
    let items: [AttentionItem]
    @State private var expanded = false

    private var limit: Int { 5 }
    private var folds: Bool { items.count > limit + 1 }

    var body: some View {
        if !items.isEmpty {
            Section {
                ForEach(expanded || !folds ? items : Array(items.prefix(limit))) { AttentionRow(item: $0).helmRow() }
                if folds {
                    MissionMoreRow(count: items.count, expanded: $expanded)
                        .accessibilityIdentifier("mission-week-more")
                        .helmRow()
                }
            } header: {
                HelmSectionHeader(title: "This week", trailing: "\(items.count)")
            }
        }
    }
}

/// What is past this week, and what was kept off the list.
struct MissionLaterSection: View {
    let later: Int
    let held: Int

    var body: some View {
        Section {
            if later > 0 {
                NavigationLink(value: MissionRoute.later) {
                    HelmNavRow(title: "Later", subtitle: "Past this week, or with no date",
                               systemImage: "calendar", chevron: false) { MissionCount(later) }
                }
                .accessibilityIdentifier("mission-later")
            }
            NavigationLink(value: MissionRoute.held) {
                HelmNavRow(title: "Held back",
                           subtitle: held == 0 ? "Every to-do has been checked" : "Not on your list, and why",
                           systemImage: "tray", chevron: false) { MissionCount(held) }
            }
            .accessibilityIdentifier("mission-held")
        }
        .helmRow()
    }
}

/// A count at the end of a row that opens a list.
struct MissionCount: View {
    let n: Int
    init(_ n: Int) { self.n = n }

    var body: some View {
        if n > 0 {
            Text("\(n)")
                .font(HelmFont.subhead)
                .monospacedDigit()
                .foregroundStyle(HelmColor.textSecondary)
        }
    }
}

/// Every to-do past this week: dated ones first, then the ones with no date.
struct MissionLaterView: View {
    @Environment(AppStore.self) private var store
    @State private var mission = MissionStore.shared

    var body: some View {
        List {
            if let p = mission.plan {
                if let e = mission.planError {
                    HelmErrorCard(message: e, retry: { await mission.refreshHome(store.api) }).missionPlainRow()
                }
                if p.later.isEmpty {
                    MissionEmptyRow(title: "Nothing for later", message: "Everything open is due this week.",
                                    systemImage: "calendar")
                }
                rows("Coming up", p.later.filter { $0.due != nil })
                rows("No date", p.later.filter { $0.due == nil })
            } else if let e = mission.planError {
                HelmLoadFailed(message: e, retry: { await mission.refreshHome(store.api) }).missionPlainRow()
            } else {
                MissionLoadingRows()
            }
        }
        .helmScreen()
        .navigationTitle("Later")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.refreshHome(store.api) }
        .task { if mission.plan == nil { await mission.refreshHome(store.api) } }
        .helmAnimation(HelmMotion.smooth, value: mission.plan?.later.map(\.id) ?? [])
    }

    @ViewBuilder private func rows(_ title: String, _ items: [AttentionItem]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { AttentionRow(item: $0).helmRow() }
            } header: {
                HelmSectionHeader(title: title, trailing: "\(items.count)")
            }
        }
    }
}

// MARK: - Ahead and behind

/// The next three weeks, one row per day that has something on it.
struct MissionAgendaSection: View {
    @Environment(MissionNav.self) private var nav
    let plan: MissionPlan
    @State private var expanded = false

    private var limit: Int { 4 }
    private var folds: Bool { plan.days.count > limit + 1 }

    var body: some View {
        if !plan.days.isEmpty {
            Section {
                ForEach(expanded || !folds ? plan.days : Array(plan.days.prefix(limit))) { day in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(MissionDate.dayTitle(day.date, left: day.left))
                            .font(HelmFont.subhead)
                            .monospacedDigit()
                            .foregroundStyle(day.left <= 1 ? MissionStyle.dueTint(day.left) : HelmColor.textSecondary)
                            .padding(.top, HelmSpace.sm)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(Array(day.items.enumerated()), id: \.offset) { _, item in
                            Button { open(item) } label: { label(item) }
                                .buttonStyle(.pressable)
                        }
                    }
                    .helmRow()
                }
                if folds {
                    MissionMoreRow(count: plan.days.count, expanded: $expanded)
                        .accessibilityIdentifier("mission-agenda-more")
                        .helmRow()
                }
            } header: {
                HelmSectionHeader(title: "Agenda", trailing: "Next 3 weeks")
            }
        }
    }

    private func label(_ item: MissionPlan.DayItem) -> some View {
        HStack(spacing: HelmSpace.sm) {
            Image(systemName: item.isMilestone ? "flag" : AttentionItem.icon(for: item.kind))
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(item.title)
                .font(HelmFont.body)
                .foregroundStyle(HelmColor.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.isMilestone ? "Opens the track" : "Shows the details")
    }

    /// A milestone opens its track; anything else opens the row it stands for.
    private func open(_ item: MissionPlan.DayItem) {
        Haptics.tap()
        if item.isMilestone {
            nav.push(.project(item.id))
        } else if let row = plan.row(item.id) {
            nav.detail = row
        } else if let t = item.track {
            nav.push(.project(t))
        }
    }
}

/// What happened in the last two days, by track or by kind of application.
struct MissionMovedSection: View {
    let groups: [MissionPlan.MoveGroup]
    @State private var expanded = false

    private var limit: Int { 3 }
    private var folds: Bool { groups.count > limit + 1 }

    var body: some View {
        if !groups.isEmpty {
            Section {
                ForEach(expanded || !folds ? groups : Array(groups.prefix(limit))) { g in
                    Group {
                        if let to = route(g) {
                            NavigationLink(value: to) { MoveGroupLabel(group: g) }
                        } else {
                            MoveGroupLabel(group: g)
                        }
                    }
                    .helmRow()
                }
                if folds {
                    MissionMoreRow(count: groups.count, expanded: $expanded)
                        .accessibilityIdentifier("mission-moved-more")
                        .helmRow()
                }
            } header: {
                HelmSectionHeader(title: "What moved", trailing: "Last 2 days")
            }
        }
    }

    private func route(_ g: MissionPlan.MoveGroup) -> MissionRoute? {
        if let t = g.track { return .project(t) }
        switch g.name {
        case "Applications": return .oppsBoard
        case "Jobs": return .jobsBoard
        default: return nil
        }
    }
}

private struct MoveGroupLabel: View {
    let group: MissionPlan.MoveGroup

    private var limit: Int { 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.xs) {
            HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
                Text(group.name)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: HelmSpace.sm)
                if let at = group.moves.first?.at, at > 0 {
                    Text(MissionStyle.ago(at))
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.muted)
                        .lineLimit(1)
                }
            }
            ForEach(Array(group.moves.prefix(limit).enumerated()), id: \.offset) { _, m in
                HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
                    Image(systemName: Self.icon(m.kind))
                        .frame(width: 16)
                        .foregroundStyle(HelmColor.muted)
                        .accessibilityHidden(true)
                    Text(m.kind == "submitted" ? "Sent: \(m.text)" : m.text)
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(2)
                }
                .font(HelmFont.caption)
            }
            if group.moves.count > limit {
                Text("and \(group.moves.count - limit) more")
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.muted)
            }
        }
        .padding(.vertical, HelmSpace.xs)
        .accessibilityElement(children: .combine)
    }

    private static func icon(_ kind: String) -> String {
        switch kind {
        case "commit": return "arrow.triangle.branch"
        case "submitted": return "paperplane"
        case "done", "task": return "checkmark.circle"
        case "doing": return "circle.lefthalf.filled"
        default: return "circle"
        }
    }
}

/// Applications sent against the goal, this week against last, and how long the rest takes at this rate.
struct MissionPaceSection: View {
    let opps: MissionPlan.Pace?
    let jobs: MissionPlan.Pace?

    var body: some View {
        if opps != nil || jobs != nil {
            Section {
                if let p = opps {
                    NavigationLink(value: MissionRoute.oppsBoard) { PaceLabel(title: "Opportunities", pace: p) }
                        .accessibilityIdentifier("mission-pace-opportunities")
                }
                if let p = jobs {
                    NavigationLink(value: MissionRoute.jobsBoard) { PaceLabel(title: "Jobs", pace: p) }
                        .accessibilityIdentifier("mission-pace-jobs")
                }
            } header: {
                HelmSectionHeader(title: "Pace")
            }
            .helmRow()
        }
    }
}

private struct PaceLabel: View {
    let title: String
    let pace: MissionPlan.Pace

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
                Text(title)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                Spacer(minLength: HelmSpace.sm)
                Text(pace.goal > 0 ? "\(pace.submitted) of \(pace.goal) sent" : "\(pace.submitted) sent")
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textSecondary)
            }
            .lineLimit(1)
            if pace.goal > 0 {
                HelmBar(value: Double(pace.submitted) / Double(pace.goal), tint: HelmColor.success)
            }
            Text(detail)
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
                .lineLimit(2)
        }
        .monospacedDigit()
        .padding(.vertical, HelmSpace.xs)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts = ["\(pace.thisWeek) this week", "\(pace.lastWeek) last week"]
        if let w = pace.weeksLeft {
            parts.append(w == 1 ? "about 1 week left" : "about \(w) weeks left")
        }
        return parts.joined(separator: ", ")
    }
}
