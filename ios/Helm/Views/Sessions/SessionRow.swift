import SwiftUI

struct SessionRow: View {
    let session: Session

    var body: some View {
        let exited = session.state == .exited
        HStack(alignment: .top, spacing: 12) {
            HarnessBadge(harness: session.harness, size: 40)
                .saturation(exited ? 0.35 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if session.state.isLive {
                        PulseDot(color: session.state.tint, size: 8, isActive: true)
                            .padding(2)
                            .background(Circle().fill(HelmColor.obsidian))
                            .offset(x: 3, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 5) {
                titleLine(exited: exited)
                metaLine(exited: exited)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func titleLine(exited: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // Crossfades when the auto-title replaces the first-line placeholder.
            Text(session.displayTitle)
                .font(HelmFont.rowTitle)
                .tracking(-0.2)
                .foregroundStyle(exited ? HelmColor.textSecondary : HelmColor.textPrimary)
                .lineLimit(1)
                .id(session.displayTitle)
                .transition(.blurReplace)
            Spacer(minLength: 6)
            Text(HelmDates.short(session.updatedDate))
                .font(HelmFont.mono(.caption2))
                .foregroundStyle(HelmColor.textTertiary)
                .monospacedDigit()
        }
        .helmAnimation(.easeInOut(duration: 0.35), value: session.displayTitle)
    }

    private func metaLine(exited: Bool) -> some View {
        let style = HarnessStyle.of(session.harness)
        return HStack(spacing: 6) {
            CategoryChip(category: session.categoryName, compact: true)
            if !session.cwd.isEmpty {
                Text(session.cwdBasename)
                    .font(HelmFont.mono(.caption2, weight: .medium))
                    .foregroundStyle(HelmColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(-1)
            }
            Text("\u{00B7}").foregroundStyle(HelmColor.textTertiary)
            Text(session.profile.flatMap { $0.isEmpty ? nil : "\(style.shortName) (\($0))" } ?? style.shortName)
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(style.color.opacity(exited ? 0.6 : 1))
                .lineLimit(1)
            if session.isPC {
                MonoTag(text: "PC", systemImage: "desktopcomputer", tint: HelmColor.lime)
            }
            Spacer(minLength: 4)
            if session.state != .idle {
                StatePill(state: session.state, compact: !session.state.isLive && session.state != .exited)
            }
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
        if n.contains("research") || n.contains("science") { return Color(hex: 0x6FD3C1) }
        if n.contains("agent") || n.contains("infra") { return HelmColor.lime }
        if n.contains("app") || n.contains("media") { return Color(hex: 0xB79CFF) }
        if n.contains("finance") || n.contains("trading") { return Color(hex: 0x7FD98A) }
        if n.contains("opportunit") || n.contains("career") { return HelmColor.amber }
        if n.contains("venture") || n.contains("product") { return Color(hex: 0xFF9F6E) }
        if n.contains("writing") || n.contains("knowledge") { return Color(hex: 0x8CB8FF) }
        if n == "general" { return HelmColor.textSecondary }
        let palette: [Color] = [Color(hex: 0x6FD3C1), Color(hex: 0xB79CFF), Color(hex: 0xFF9F6E), Color(hex: 0x8CB8FF)]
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
                .font(.system(size: 8.5, weight: .bold))
            Text(compact ? ChatCategory.short(category) : category)
                .font(.system(size: 10.5, weight: .semibold))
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

    static func full(_ date: Date) -> String { fullFormat.string(from: date) }
}
