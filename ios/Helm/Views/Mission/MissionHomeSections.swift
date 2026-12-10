import SwiftUI

// MARK: - Health strip

/// Disk, memory, load and failed services in one row; taps through to the Box tab.
struct MissionHealthSection: View {
    let health: MissionHealth

    var body: some View {
        Section {
            Button {
                Haptics.tap()
                HelmRouter.shared.show(tab: HelmTab.box)
            } label: {
                HStack(spacing: 0) {
                    disk
                    divider
                    memory
                    divider
                    load
                    divider
                    failed
                }
                .padding(.vertical, HelmSpace.md)
                .helmCard()
            }
            .buttonStyle(HelmPressStyle())
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        } header: {
            HelmSectionHeader(title: "Box health", trailing: "open Box \u{203A}")
        }
    }

    private var divider: some View {
        Rectangle().fill(HelmColor.hairline).frame(width: 1, height: 34)
    }

    private var disk: some View {
        let pct = health.diskUsedPct
        return HealthCell(label: "Disk", value: pct.map { "\(Int($0))%" } ?? "\u{2013}",
                          caption: health.diskFreeGB.map { "\(Int($0)) GB free" } ?? "",
                          tint: pct.map { levelTint($0, warn: 80, crit: 90) } ?? HelmColor.textTertiary)
    }

    private var memory: some View {
        let pct = health.memUsedPct
        return HealthCell(label: "Memory", value: pct.map { "\(Int($0))%" } ?? "\u{2013}",
                          caption: health.memAvailGB.map { String(format: "%.1f GB free", $0) } ?? "",
                          tint: pct.map { levelTint($0, warn: 80, crit: 92) } ?? HelmColor.textTertiary)
    }

    private var load: some View {
        HealthCell(label: "Load", value: health.load.map { String(format: "%.1f", $0) } ?? "\u{2013}",
                   caption: health.cores.map { "\($0) cores" } ?? "",
                   tint: health.loadPct.map { levelTint($0, warn: 100, crit: 200) } ?? HelmColor.textTertiary)
    }

    private var failed: some View {
        let n = health.failed.count
        return HealthCell(label: "Failed", value: n == 0 ? "OK" : "\(n)",
                          caption: n == 0 ? "services" : "service\(n == 1 ? "" : "s")",
                          tint: n == 0 ? HelmColor.lime : HelmColor.red)
    }
}

private struct HealthCell: View {
    let label: String
    let value: String
    let caption: String
    let tint: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(.caption2, weight: .semibold))
                .foregroundStyle(HelmColor.textPrimary)
            Text(caption)
                .font(HelmFont.mono(.caption2))
                .foregroundStyle(HelmColor.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Funnels

struct MissionFunnelSection: View {
    let funnels: [MissionFunnel]
    let goals: [String: Int]

    var body: some View {
        if !funnels.isEmpty {
            Section {
                ForEach(funnels) { f in
                    NavigationLink(value: MissionRoute.opportunities(OppFilter(stage: .all, source: f.name))) {
                        FunnelCard(funnel: f, goal: goals[f.name])
                    }
                    .helmRow()
                }
            } header: {
                HelmSectionHeader(title: "Funnels")
            }
        }
    }
}

private struct FunnelCard: View {
    let funnel: MissionFunnel
    let goal: Int?

    private var maxCount: Int { funnel.steps.map(\.count).max() ?? 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HStack {
                Text(funnel.title).font(HelmFont.rowTitle).foregroundStyle(HelmColor.textPrimary)
                Spacer()
                if let o = funnel.outcome {
                    Text("\(o.count) \(o.label.lowercased())")
                        .font(HelmFont.mono(.caption, weight: .semibold))
                        .foregroundStyle(HelmColor.lime)
                }
            }
            ForEach(funnel.steps) { step in
                FunnelBar(step: step, maxCount: maxCount, isOutcome: step.id == funnel.outcome?.id)
            }
            if let goal, goal > 0, let o = funnel.outcome {
                GoalBar(done: o.count, goal: goal)
            }
        }
        .padding(.vertical, HelmSpace.xs)
    }
}

/// Log-scaled bar so 15,000 found and 7 submitted are both visible.
private struct FunnelBar: View {
    let step: MissionFunnel.Step
    let maxCount: Int
    let isOutcome: Bool

    private var fraction: CGFloat {
        guard maxCount > 0, step.count > 0 else { return 0 }
        return CGFloat(log10(Double(step.count) + 1) / log10(Double(maxCount) + 1))
    }

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            Text(step.label)
                .font(.caption)
                .foregroundStyle(HelmColor.textSecondary)
                .lineLimit(1)
                .frame(width: 130, alignment: .leading)
            GeometryReader { geo in
                Capsule()
                    .fill(isOutcome ? HelmColor.lime : HelmColor.textTertiary.opacity(0.55))
                    .frame(width: max(3, geo.size.width * fraction), height: 6)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 12)
            Text(step.count.formatted())
                .font(HelmFont.mono(.caption2, weight: .medium))
                .foregroundStyle(isOutcome ? HelmColor.lime : HelmColor.textSecondary)
                .frame(minWidth: 40, alignment: .trailing)
        }
    }
}

/// Progress toward a goal (campaign: 500 submitted).
private struct GoalBar: View {
    let done: Int
    let goal: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: Double(min(done, goal)), total: Double(goal))
                .tint(HelmColor.lime)
            Text("\(done) of \(goal) goal \u{00B7} \(Int(Double(done) / Double(goal) * 100))%")
                .font(HelmFont.mono(.caption2))
                .foregroundStyle(HelmColor.textTertiary)
        }
        .padding(.top, 2)
    }
}

// MARK: - Browse

struct MissionBrowseSection: View {
    let counts: MissionCounts

    var body: some View {
        Section {
            NavigationLink(value: MissionRoute.projects) {
                BrowseRow(title: "Projects", icon: "hammer", detail: projectsDetail)
            }
            NavigationLink(value: MissionRoute.opportunities(OppFilter(stage: .all, source: nil))) {
                BrowseRow(title: "Opportunities", icon: "scope", detail: oppsDetail)
            }
            NavigationLink(value: MissionRoute.research) {
                BrowseRow(title: "Research", icon: "doc.text.magnifyingglass", detail: researchDetail)
            }
        } header: {
            HelmSectionHeader(title: "Browse")
        }
        .helmRow()
    }

    private var projectsDetail: String {
        var parts: [String] = []
        if let n = counts.projects { parts.append("\(n) projects") }
        if let n = counts.activeWeek { parts.append("\(n) active this week") }
        if let n = counts.live { parts.append("\(n) live") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var oppsDetail: String {
        var parts: [String] = []
        if let n = counts.oppsOpen { parts.append("\(n) open") }
        if let n = counts.submitted { parts.append("\(n) submitted") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var researchDetail: String {
        counts.papers.map { "\($0) papers \u{00B7} dossiers" } ?? "papers and dossiers"
    }
}

private struct BrowseRow: View {
    let title: String
    let icon: String
    let detail: String

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            MissionIconBadge(systemImage: icon, tint: HelmColor.lime)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(HelmFont.body).foregroundStyle(HelmColor.textPrimary)
                if !detail.isEmpty {
                    Text(detail)
                        .font(HelmFont.mono(.caption2))
                        .foregroundStyle(HelmColor.textTertiary)
                        .lineLimit(1)
                }
            }
        }
    }
}
