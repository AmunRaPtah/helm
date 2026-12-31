import SwiftUI

/// A to-do in full: why it is here, what to do next and where that came from.
struct AttentionSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    let item: AttentionItem

    private var mission: MissionStore { .shared }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HelmSpace.section) {
                    header
                    if item.verdict != nil, !item.reason.isEmpty { block("Why it's held", item.reason) }
                    if !item.action.isEmpty { block("Next step", item.action) }
                    if !item.why.isEmpty { block("Why it matters", item.why) }
                    if !item.requirements.isEmpty { block("What it needs", item.requirements) }
                    if !item.openTo.isEmpty { block("Open to", item.openTo.joined(separator: ", ")) }
                    if let b = item.body {
                        VStack(alignment: .leading, spacing: HelmSpace.xs) {
                            HelmSectionHeader(title: "Details")
                            Text(Self.linked(b))
                                .font(HelmFont.body)
                                .foregroundStyle(HelmColor.prose)
                                .tint(HelmColor.lime)
                                .textSelection(.enabled)
                        }
                    }
                    places
                    sources
                }
                .padding(.horizontal, HelmSpace.lg)
                .padding(.bottom, HelmSpace.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .helmScreen()
            .navigationTitle(MissionStyle.sourceTitle(item.kind))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { nav.detail = nil }
                        .accessibilityIdentifier("attention-close")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            Text(item.title)
                .font(HelmFont.headline)
                .foregroundStyle(HelmColor.textPrimary)
                .textSelection(.enabled)
            if !item.org.isEmpty {
                Text(item.org).font(HelmFont.subhead).foregroundStyle(HelmColor.textSecondary)
            }
            HStack(spacing: HelmSpace.xs) {
                if let v = item.verdict {
                    HelmTag(text: v.title, systemImage: v.icon)
                } else {
                    HelmTag(text: item.priority.title, tint: MissionStyle.priorityTint(item.priority))
                }
                if let d = item.due {
                    HelmTag(text: "Due \(MissionDate.label(d))", systemImage: "calendar",
                            tint: MissionStyle.dueTint(MissionDate.daysFromToday(d)))
                }
                if let m = item.effort, m > 0 { HelmTag(text: Fmt.duration(m * 60), systemImage: "clock") }
            }
            if item.verdict == nil {
                if let chat = item.chat { AgentState(chat: chat) } else { WhoTag(item: item) }
            }
        }
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.xs) {
            HelmSectionHeader(title: title)
            Text(text)
                .font(HelmFont.body)
                .foregroundStyle(HelmColor.prose)
                .textSelection(.enabled)
        }
    }

    // MARK: Where it lives

    private var opp: MissionOpp? {
        item.oppId.flatMap { id in mission.data?.opps.first { $0.id == id } }
    }
    private var track: MissionTrack? { item.track.flatMap { mission.data?.track($0) } }

    @ViewBuilder private var places: some View {
        if item.verdict == nil || item.link != nil || opp != nil || track != nil {
            VStack(spacing: HelmSpace.sm) {
                if item.verdict == nil {
                    Button {
                        // Read now: the sheet is gone by the time the chat opens.
                        let n = nav, s = store
                        n.leaveDetail { n.handOff(item, store: s) }
                    } label: {
                        place(item.chat == nil ? "Hand to agent" : "Open chat",
                              item.chat == nil ? "arrow.up.forward" : "bubble.left")
                    }
                    .accessibilityIdentifier("attention-hand")
                }
                if let url = item.link {
                    Link(destination: url) { place("Open link", "safari") }
                }
                if let o = opp {
                    Button { nav.leaveDetail { nav.push(.opp(o.id)) } } label: { place("Open application", "doc.text") }
                }
                if let t = track {
                    Button { nav.leaveDetail { nav.push(.project(t.id)) } } label: { place("Open \(t.name)", "flask") }
                    if let p = t.paths.first {
                        Button { nav.leaveDetail { nav.startChat(in: p) } } label: { place("New chat on this", "plus.bubble") }
                    }
                }
            }
            .buttonStyle(HelmSecondaryButtonStyle())
        }
    }

    private func place(_ title: String, _ icon: String) -> some View {
        Label(title, systemImage: icon).lineLimit(1).frame(maxWidth: .infinity)
    }

    @ViewBuilder private var sources: some View {
        if !item.sources.isEmpty || item.vettedAt != nil {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                HelmSectionHeader(title: "Checked against",
                                  trailing: item.vettedAt.map { MissionStyle.ago($0) })
                ForEach(item.sources, id: \.self) { s in
                    if let url = MissionLink.url(s) {
                        Link(destination: url) {
                            Label(url.host() ?? s, systemImage: "link").lineLimit(1)
                        }
                    } else {
                        Label(s, systemImage: "doc")
                    }
                }
                .font(HelmFont.subhead)
                .foregroundStyle(HelmColor.textSecondary)
            }
        }
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: HelmSpace.sm) {
            if item.verdict != nil {
                Button { act { await mission.keep(item, api: $0) } } label: {
                    Label("Move to your list", systemImage: "arrow.up")
                }
                .buttonStyle(HelmPrimaryButtonStyle())
                .accessibilityIdentifier("attention-keep")
            } else {
                Button { act { await mission.dismiss(item, api: $0) } } label: {
                    Label("Done", systemImage: "checkmark")
                }
                .buttonStyle(HelmPrimaryButtonStyle())
                .accessibilityIdentifier("attention-done")
                Menu {
                    snooze("1 day", 1)
                    snooze("3 days", 3)
                    snooze("1 week", 7)
                    snooze("1 month", 30)
                    if item.kept {
                        Divider()
                        Button { act { await mission.unkeep(item, api: $0) } } label: {
                            Label("Hand back to the check", systemImage: "tray.and.arrow.down")
                        }
                    }
                } label: {
                    Label("Later", systemImage: "moon.zzz")
                        .font(HelmFont.subhead)
                        .foregroundStyle(HelmColor.textPrimary)
                        .padding(.horizontal, HelmSpace.lg)
                        .frame(minHeight: 48)
                        .background(HelmColor.raised, in: Capsule())
                }
                .accessibilityIdentifier("attention-later")
            }
        }
        .padding(.horizontal, HelmSpace.lg)
        .padding(.vertical, HelmSpace.sm)
        .background(HelmColor.bg)
    }

    private func snooze(_ title: String, _ days: Int) -> some View {
        Button(title) { act { await mission.snooze(item, days: days, api: $0) } }
    }

    private func act(_ change: @escaping @MainActor (APIClient) async -> Void) {
        let api = store.api
        nav.detail = nil
        Task { await change(api) }
    }

    /// Plain text with its web addresses made tappable.
    private static func linked(_ body: String) -> AttributedString {
        let text = body.replacingOccurrences(of: " | ", with: "\n\n")
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return AttributedString(text)
        }
        var out = AttributedString()
        var cursor = text.startIndex
        for m in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = m.url, let r = Range(m.range, in: text), r.lowerBound >= cursor else { continue }
            out += AttributedString(String(text[cursor..<r.lowerBound]))
            var link = AttributedString(String(text[r]))
            link.link = url
            out += link
            cursor = r.upperBound
        }
        return out + AttributedString(String(text[cursor...]))
    }
}

/// To-dos kept off the list, grouped by why. Any of them can be pulled up by hand.
struct MissionHeldView: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var mission = MissionStore.shared

    var body: some View {
        List {
            MissionLoadState(mission: mission)
            if let held = mission.data?.held {
                if held.isEmpty {
                    MissionEmptyRow(title: "Nothing held back", message: "Every to-do has been checked.",
                                    systemImage: "tray")
                }
                ForEach(HeldVerdict.allCases) { v in
                    let rows = held.filter { $0.verdict == v }
                    if !rows.isEmpty { section(v, rows) }
                }
            }
        }
        .helmScreen()
        .navigationTitle("Held back")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    private func section(_ v: HeldVerdict, _ rows: [AttentionItem]) -> some View {
        Section {
            ForEach(rows) { item in
                Button {
                    Haptics.tap()
                    nav.detail = item
                } label: {
                    AttentionRowLabel(item: item, line: item.reason)
                }
                .buttonStyle(.pressable)
                .accessibilityIdentifier("held-\(item.id)")
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button { keep(item) } label: { Label("Needs me", systemImage: "arrow.up") }
                        .tint(HelmColor.raised)
                }
                .contextMenu {
                    Button { keep(item) } label: { Label("Move to your list", systemImage: "arrow.up") }
                    Button { MissionNav.copy(item.title) } label: { Label("Copy title", systemImage: "doc.on.doc") }
                }
                .helmRow()
            }
        } header: {
            HelmSectionHeader(title: v.title, trailing: "\(rows.count)")
        }
    }

    private func keep(_ item: AttentionItem) {
        let api = store.api
        Task { await mission.keep(item, api: api) }
    }
}
