import SwiftUI

/// One chat: avatar, title over what was said last (or the live step), and on
/// the right when and where. At accessibility text sizes the right column moves below.
struct SessionRow: View {
    let session: Session
    var zoom: Namespace.ID?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var exited: Bool { session.state == .exited }

    var body: some View {
        HStack(alignment: .top, spacing: HelmSpace.md) {
            HarnessBadge(harness: session.harness, size: 40)
                .helmZoomSource(session.id, in: zoom)
                .saturation(exited ? 0.35 : 1)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: HelmSpace.xs) {
                    title
                    secondLine
                    HStack(spacing: HelmSpace.sm) { time; project }
                }
            } else {
                VStack(alignment: .leading, spacing: HelmSpace.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
                        title
                        Spacer(minLength: 0)
                        time
                    }
                    HStack(spacing: HelmSpace.sm) {
                        secondLine
                        Spacer(minLength: 0)
                        project
                    }
                }
            }
        }
        .padding(.vertical, HelmSpace.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(stateText)
    }

    private var stateText: String {
        switch session.state {
        case .running: return "Running"
        case .starting: return "Starting"
        case .exited: return "Ended"
        case .idle, .unknown: return ""
        }
    }

    private var title: some View {
        // Crossfades when the auto-title replaces the first-line placeholder.
        Text(session.displayTitle)
            .font(HelmFont.headline)
            .foregroundStyle(exited ? HelmColor.textSecondary : HelmColor.textPrimary)
            .lineLimit(1)
            .id(session.displayTitle)
            .transition(.opacity)
            .helmAnimation(HelmMotion.page, value: session.displayTitle)
    }

    private var secondLine: some View {
        HStack(spacing: HelmSpace.sm) {
            if session.state.isLive {
                PulseDot(color: session.state.tint, size: 8)
                    .padding(.leading, HelmSpace.xxs)
            }
            Text(line)
                .font(HelmFont.subhead)
                .foregroundStyle(session.state.isLive ? HelmColor.textSecondary : HelmColor.muted)
                .lineLimit(1)
                .contentTransition(.opacity)
                .helmAnimation(HelmMotion.micro, value: line)
        }
    }

    private var line: String {
        if session.state == .starting { return "Starting\u{2026}" }
        if session.state == .running, let step = session.step {
            return StepText.title(ToolCallItem(name: step.name, input: step.input, output: nil, isError: false), running: true)
        }
        if let preview = session.preview { return preview }
        if session.state == .running { return "Working\u{2026}" }
        let name = HarnessStyle.of(session.harness).shortName
        guard let profile = session.profile, !profile.isEmpty else { return name }
        return "\(name) (\(profile))"
    }

    private var time: some View {
        TimelineView(.everyMinute) { ctx in
            Text(HelmDates.relative(session.updatedDate, now: max(ctx.date, Date())))
                .font(HelmFont.caption)
                .monospacedDigit()
                .foregroundStyle(HelmColor.muted)
                .accessibilityLabel(HelmDates.full(session.updatedDate))
        }
        .fixedSize()
    }

    @ViewBuilder private var project: some View {
        if session.isPC || !session.cwd.isEmpty {
            HStack(spacing: HelmSpace.xs) {
                if session.isPC {
                    Image(systemName: "desktopcomputer").accessibilityLabel("On the PC")
                }
                if !session.cwd.isEmpty {
                    Text(ToolSummary.clip(session.cwdBasename, 16))
                        .lineLimit(1)
                        .accessibilityLabel("Project \(session.cwdBasename)")
                }
            }
            .font(HelmFont.caption)
            .foregroundStyle(HelmColor.textSecondary)
            .padding(.horizontal, HelmSpace.sm)
            .padding(.vertical, HelmSpace.xxs)
            .background(HelmColor.fill, in: RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous))
            .fixedSize()
        }
    }
}

struct StateDot: View {
    let state: SessionState

    var body: some View {
        PulseDot(color: state.tint, size: 6, isActive: state.isLive)
            .accessibilityLabel(state.rawValue)
    }
}

/// Chat categories: the Mission themes helmd assigns (PROTOCOL.md "Chat list
/// and history loading"). Unknown ones get a stable colour from their name.
enum ChatCategory {
    static let known = [
        "AI agents & infrastructure", "Apps & media", "Finance & trading", "General",
        "Opportunities & career", "Research & science", "Ventures & products", "Writing & knowledge",
    ]

    static func symbol(_ c: String) -> String {
        let n = c.lowercased()
        if n.contains("research") || n.contains("science") { return "flask" }
        if n.contains("agent") || n.contains("infra") { return "cpu" }
        if n.contains("app") || n.contains("media") { return "app.badge" }
        if n.contains("finance") || n.contains("trading") { return "chart.line.uptrend.xyaxis" }
        if n.contains("opportunit") || n.contains("career") { return "briefcase" }
        if n.contains("venture") || n.contains("product") { return "shippingbox" }
        if n.contains("writing") || n.contains("knowledge") { return "book" }
        return "bubble.left"
    }

    static func color(_ c: String) -> Color {
        let n = c.lowercased()
        if n.contains("research") || n.contains("science") { return HelmColor.Category.teal }
        if n.contains("agent") || n.contains("infra") { return HelmColor.Category.sky }
        if n.contains("app") || n.contains("media") { return HelmColor.Category.violet }
        if n.contains("finance") || n.contains("trading") { return HelmColor.Category.green }
        if n.contains("opportunit") || n.contains("career") { return HelmColor.warning }
        if n.contains("venture") || n.contains("product") { return HelmColor.Category.orange }
        if n.contains("writing") || n.contains("knowledge") { return HelmColor.Category.blue }
        if n == "general" { return HelmColor.textSecondary }
        let palette: [Color] = [HelmColor.Category.teal, HelmColor.Category.violet, HelmColor.Category.orange, HelmColor.Category.blue]
        let h = c.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[h % palette.count]
    }

    /// "Research & science" -> "Research" for tight spaces.
    static func short(_ c: String) -> String {
        let first = c.components(separatedBy: " & ").first ?? c
        return first.count > 14 ? String(first.prefix(13)) + "\u{2026}" : first
    }
}

struct CategoryChip: View {
    let category: String
    var compact = false

    var body: some View {
        let tint = ChatCategory.color(category)
        HStack(spacing: 3) {
            Image(systemName: ChatCategory.symbol(category))
                .font(.system(.caption2, weight: .bold))
            Text(compact ? ChatCategory.short(category) : category)
                .font(.system(.caption2, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(tint.opacity(0.12)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
        .fixedSize()
        .accessibilityLabel("Category \(category)")
    }
}

/// Absolute times for the chat list and chat info ("14:32", "9 Dec, 14:32",
/// "Tue 9 Dec 2026, 14:41").
enum HelmDates {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale.current
        f.dateFormat = format
        return f
    }

    private static let time = formatter("HH:mm")
    private static let dayTime = formatter("d MMM, HH:mm")
    private static let yearDayTime = formatter("d MMM yyyy, HH:mm")
    private static let fullFormat = formatter("EEE d MMM yyyy, HH:mm")

    static func short(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return time.string(from: date) }
        if cal.isDate(date, equalTo: now, toGranularity: .year) { return dayTime.string(from: date) }
        return yearDayTime.string(from: date)
    }

    private static let weekday = formatter("EEEE")
    private static let dayMonth = formatter("EEE d MMM")
    private static let dayMonthYear = formatter("d MMM yyyy")

    /// "Today 19:06", "Yesterday 08:12", "Tuesday 14:41", "Tue 9 Dec 14:41".
    static func divider(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
        let day: String
        switch days {
        case 0: day = "Today"
        case 1: day = "Yesterday"
        case 2...6: day = weekday.string(from: date)
        default: day = (cal.isDate(date, equalTo: now, toGranularity: .year) ? dayMonth : dayMonthYear).string(from: date)
        }
        return "\(day) \(time.string(from: date))"
    }

    private static let shortWeekday = formatter("EEE")
    private static let shortDay = formatter("d MMM")

    /// "now", "5m", "2h", "Yesterday", "Tue", "9 Dec", "9 Dec 2025".
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return "\(Int(seconds / 3600))h"
        case 1: return "Yesterday"
        case 2...6: return shortWeekday.string(from: date)
        default: return (cal.isDate(date, equalTo: now, toGranularity: .year) ? shortDay : dayMonthYear).string(from: date)
        }
    }

    static func full(_ date: Date) -> String { fullFormat.string(from: date) }
}
