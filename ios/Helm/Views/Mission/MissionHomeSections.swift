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
                cells
                    .padding(.vertical, HelmSpace.lg)
                    .padding(.horizontal, HelmSpace.sm)
                    .helmCard()
            }
            .buttonStyle(.pressable)
            .accessibilityHint("Opens the Box tab")
            .accessibilityIdentifier("mission-health")
            .missionPlainRow()
        } header: {
            HelmSectionHeader(title: "Box health")
        }
    }

    private var cells: some View {
        HStack(spacing: 0) {
            disk
            divider
            memory
            divider
            load
            divider
            failed
            Image(systemName: "chevron.right")
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(HelmColor.muted)
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Neutral while fine: these figures are up to 15 minutes old, so not "live" lime.
    private func healthTint(_ pct: Double?, warn: Double, crit: Double) -> Color {
        guard let pct else { return HelmColor.muted }
        if pct >= crit { return HelmColor.danger }
        return pct >= warn ? HelmColor.warning : HelmColor.textPrimary
    }

    private var divider: some View {
        Rectangle().fill(HelmColor.line).frame(width: 1)
    }

    private var disk: some View {
        let pct = health.diskUsedPct
        return HealthCell(label: "Disk", value: pct.map { "\(Int($0))%" } ?? "\u{2013}",
                          caption: health.diskFreeGB.map { "\(Int($0)) GB free" } ?? "",
                          tint: healthTint(pct, warn: 80, crit: 90))
    }

    private var memory: some View {
        let pct = health.memUsedPct
        return HealthCell(label: "Memory", value: pct.map { "\(Int($0))%" } ?? "\u{2013}",
                          caption: health.memAvailGB.map { String(format: "%.1f GB free", $0) } ?? "",
                          tint: healthTint(pct, warn: 80, crit: 92))
    }

    private var load: some View {
        HealthCell(label: "Load", value: health.load.map { String(format: "%.1f", $0) } ?? "\u{2013}",
                   caption: health.cores.map { "\($0) cores" } ?? "",
                   tint: healthTint(health.loadPct, warn: 100, crit: 200))
    }

    private var failed: some View {
        let n = health.failed.count
        return HealthCell(label: "Failed", value: n == 0 ? "OK" : "\(n)",
                          caption: n == 0 ? "services" : "service\(n == 1 ? "" : "s")",
                          tint: n == 0 ? HelmColor.success : HelmColor.danger)
    }
}

private struct HealthCell: View {
    let label: String
    let value: String
    let caption: String
    let tint: Color

    var body: some View {
        VStack(spacing: HelmSpace.xxs) {
            Text(value)
                .font(HelmFont.headline)
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(HelmFont.caption)
                .monospacedDigit()
                .foregroundStyle(HelmColor.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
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
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            HStack(spacing: HelmSpace.md) {
                VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                    Text(funnel.title)
                        .font(HelmFont.headline)
                        .foregroundStyle(HelmColor.textPrimary)
                    if let caption {
                        Text(caption)
                            .font(HelmFont.caption)
                            .monospacedDigit()
                            .foregroundStyle(HelmColor.muted)
                    }
                }
                Spacer(minLength: 0)
                if let progress { HelmRing(value: progress, size: 36, tint: HelmColor.success) }
            }
            Grid(alignment: .leading, horizontalSpacing: HelmSpace.md, verticalSpacing: HelmSpace.sm) {
                ForEach(funnel.steps) { step in
                    FunnelStepRow(step: step, maxCount: maxCount, isOutcome: step.id == funnel.outcome?.id)
                }
            }
        }
        .padding(.vertical, HelmSpace.sm)
    }

    /// Outcome count over the goal; only the campaign has a goal today.
    private var progress: Double? {
        guard let goal, goal > 0, let o = funnel.outcome else { return nil }
        return Double(o.count) / Double(goal)
    }

    private var caption: String? {
        guard let o = funnel.outcome else { return nil }
        guard let goal, let progress else { return "\(o.count) \(o.label.lowercased())" }
        return "\(o.count) of \(goal) \(o.label.lowercased()) \u{00B7} \(Int(progress * 100))%"
    }
}

/// Log-scaled bar so 15,000 found and 7 submitted are both visible.
private struct FunnelStepRow: View {
    let step: MissionFunnel.Step
    let maxCount: Int
    let isOutcome: Bool

    private var fraction: Double {
        guard maxCount > 0, step.count > 0 else { return 0 }
        return log10(Double(step.count) + 1) / log10(Double(maxCount) + 1)
    }

    var body: some View {
        GridRow {
            Text(step.label)
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.textSecondary)
                .lineLimit(1)
            HelmBar(value: fraction, tint: isOutcome ? HelmColor.success : HelmColor.muted)
                .frame(minWidth: 60)
            Text(step.count.formatted())
                .font(HelmFont.caption)
                .monospacedDigit()
                .foregroundStyle(isOutcome ? HelmColor.success : HelmColor.textSecondary)
                .lineLimit(1)
                .gridColumnAlignment(.trailing)
        }
    }
}

// MARK: - Browse

struct MissionBrowseSection: View {
    let counts: MissionCounts

    var body: some View {
        Section {
            NavigationLink(value: MissionRoute.projects) {
                HelmNavRow(title: "Projects", subtitle: projectsDetail, systemImage: "hammer", chevron: false)
            }
            .accessibilityIdentifier("mission-browse-projects")
            NavigationLink(value: MissionRoute.opportunities(OppFilter(stage: .all, source: nil))) {
                HelmNavRow(title: "Opportunities", subtitle: oppsDetail, systemImage: "scope", chevron: false)
            }
            .accessibilityIdentifier("mission-browse-opportunities")
            NavigationLink(value: MissionRoute.research) {
                HelmNavRow(title: "Research", subtitle: researchDetail, systemImage: "doc.text.magnifyingglass", chevron: false)
            }
            .accessibilityIdentifier("mission-browse-research")
        } header: {
            HelmSectionHeader(title: "Browse")
        }
        .helmRow()
    }

    private var projectsDetail: String? {
        var parts: [String] = []
        if let n = counts.projects { parts.append("\(n) projects") }
        if let n = counts.activeWeek { parts.append("\(n) active this week") }
        if let n = counts.live { parts.append("\(n) live") }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    private var oppsDetail: String? {
        var parts: [String] = []
        if let n = counts.oppsOpen { parts.append("\(n) open") }
        if let n = counts.submitted { parts.append("\(n) submitted") }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    private var researchDetail: String {
        counts.papers.map { "\($0) papers \u{00B7} dossiers" } ?? "Papers and dossiers"
    }
}
