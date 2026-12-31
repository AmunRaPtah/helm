import SwiftUI

extension MissionTrack {
    /// What needs a look first, then the most recently active.
    static func byStatus(_ a: MissionTrack, _ b: MissionTrack) -> Bool {
        let order = TrackStatus.allCases
        let x = order.firstIndex(of: a.status) ?? 0, y = order.firstIndex(of: b.status) ?? 0
        return x != y ? x < y : (a.last ?? 0) > (b.last ?? 0)
    }
}

/// R&D: every line of research, publication and venture work, by category,
/// with how each is going.
struct MissionTracksView: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var mission = MissionStore.shared
    @State private var status: TrackStatus?
    @State private var query = ""

    var body: some View {
        List {
            MissionLoadState(mission: mission)
            if let d = mission.data { content(d) }
        }
        .helmScreen()
        .navigationTitle("R&D")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Name, field, stage")
        .safeAreaInset(edge: .top, spacing: 0) { chips }
        .refreshable { await mission.loadFull(store.api) }
        .task { await mission.ensureFull(store.api) }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    private var searched: [MissionTrack] {
        let all = mission.data?.tracks ?? []
        return trimmed.isEmpty ? all : all.filter { $0.matches(trimmed) }
    }

    @ViewBuilder private func content(_ d: MissionData) -> some View {
        let rows = searched.filter { status == nil || $0.status == status }
        if rows.isEmpty {
            MissionEmptyRow(title: "Nothing here",
                            message: trimmed.isEmpty ? "No tracks to show." : "Nothing matches \u{201C}\(trimmed)\u{201D}.",
                            systemImage: "flask")
        }
        ForEach(d.categories, id: \.self) { c in
            let group = rows.filter { $0.category == c }.sorted(by: MissionTrack.byStatus)
            if !group.isEmpty {
                Section {
                    ForEach(group) { TrackRow(track: $0).helmRow() }
                } header: {
                    HelmSectionHeader(title: c, trailing: "\(group.count)")
                }
            }
        }
        if status == nil, trimmed.isEmpty, !d.unfiled.isEmpty { unfiled(d.unfiled) }
    }

    /// Folders on the box that nobody has sorted into a track yet.
    private func unfiled(_ rows: [UnfiledFolder]) -> some View {
        Section {
            ForEach(rows) { u in
                Button { nav.openFolder(u.path) } label: {
                    HelmNavRow(title: u.name, subtitle: u.path, systemImage: "folder")
                }
                .buttonStyle(.pressable)
                .contextMenu { MissionFolderActions(nav: nav, path: u.path) }
                .helmRow()
            }
        } header: {
            HelmSectionHeader(title: "Not sorted yet", trailing: "\(rows.count)")
        }
    }

    private var chips: some View {
        let list = searched
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: HelmSpace.sm) {
                HelmFilterChip(title: "All", count: list.count, isOn: status == nil) { status = nil }
                    .accessibilityIdentifier("track-status-all")
                ForEach(TrackStatus.allCases) { s in
                    let n = list.filter { $0.status == s }.count
                    if n > 0 || status == s {
                        HelmFilterChip(title: s.title, count: n, isOn: status == s) { status = s }
                            .accessibilityIdentifier("track-status-\(s.rawValue)")
                    }
                }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.vertical, HelmSpace.xs)
        }
        .background(HelmColor.bg)
    }
}

/// A track in a list: how it is going and why, with twelve weeks of activity.
struct TrackRow: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    let track: MissionTrack

    var body: some View {
        NavigationLink(value: MissionRoute.project(track.id)) {
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                HStack(spacing: HelmSpace.sm) {
                    Text(track.name)
                        .font(HelmFont.body)
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(1)
                    LiveBadges(live: track.live, compact: true)
                    if track.chat?.isWorking == true {
                        PulseDot(color: HelmColor.lime, size: 6).accessibilityLabel("Agent working")
                    }
                    Spacer(minLength: HelmSpace.sm)
                    WeekBars(weeks: track.weeks, height: 18, spacing: 2, noun: "updates")
                        .frame(width: 64)
                }
                HStack(spacing: HelmSpace.sm) {
                    TrackStatusLabel(status: track.status)
                    if !track.stage.isEmpty {
                        Text(track.stage)
                            .font(HelmFont.caption)
                            .foregroundStyle(HelmColor.muted)
                            .lineLimit(1)
                    }
                }
                if !detail.isEmpty {
                    Text(detail)
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, HelmSpace.xs)
        }
        .accessibilityIdentifier("track-\(track.id)")
        .swipeActions(edge: .leading) {
            if let p = track.paths.first {
                Button { nav.startChat(in: p) } label: { Label("New chat", systemImage: "plus.bubble") }
                    .tint(HelmColor.raised)
            }
        }
        .swipeActions(edge: .trailing) {
            if let p = track.paths.first {
                Button { nav.openFolder(p) } label: { Label("Folder", systemImage: "folder") }
                    .tint(HelmColor.raised)
            }
        }
        .contextMenu {
            Button { nav.continueTrack(track, store: store) } label: {
                if track.chat?.isWorking == true {
                    Label("Open chat", systemImage: "bubble.left")
                } else {
                    Label("Continue with agent", systemImage: "arrow.up.forward")
                }
            }
            Button { nav.push(.graph("p:" + track.id)) } label: {
                Label("Show in graph", systemImage: "point.3.connected.trianglepath.dotted")
            }
            if let p = track.paths.first { MissionFolderActions(nav: nav, path: p) }
        }
    }

    /// A track off course says why; the rest say what comes next.
    private var detail: String {
        track.status.needsLook || track.next.isEmpty ? track.reason : "Next: \(track.next)"
    }
}

/// service / tmux / container markers for a project's live processes.
struct LiveBadges: View {
    let live: [String]
    var compact = false

    var body: some View {
        if compact {
            HStack(spacing: HelmSpace.xs) {
                ForEach(kinds, id: \.self) { k in
                    Image(systemName: Self.icon(k))
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.lime)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(live.isEmpty ? "" : "Live: \(kinds.joined(separator: ", "))")
            .accessibilityHidden(live.isEmpty)
        } else {
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                ForEach(live, id: \.self) { l in
                    HelmTag(text: l, systemImage: Self.icon(Self.kind(l)), tint: HelmColor.lime)
                }
            }
        }
    }

    private var kinds: [String] {
        var seen: [String] = []
        for l in live { let k = Self.kind(l); if !seen.contains(k) { seen.append(k) } }
        return seen
    }

    static func kind(_ entry: String) -> String {
        String(entry.split(separator: " ", maxSplits: 1).first ?? "")
    }

    static func icon(_ kind: String) -> String {
        switch kind {
        case "service": return "gearshape.2"
        case "tmux": return "rectangle.split.3x1"
        case "container": return "shippingbox"
        default: return "dot.radiowaves.left.and.right"
        }
    }
}
