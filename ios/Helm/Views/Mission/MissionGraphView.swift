import SwiftUI

/// How the work connects: tracks, applications and notes, with the links the
/// box found and the ones the user drew.
struct MissionGraphView: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var mission = MissionStore.shared
    @State private var positions: [String: CGPoint] = [:]
    @State private var mode = Mode.map
    @State private var hidden: Set<String> = []
    @State private var selected: String?
    @State private var query = ""
    /// Node waiting for its other end.
    @State private var linkFrom: String?
    @State private var pair: Pair?
    @State private var note = ""
    @State private var showSuggestions = false

    private enum Mode: Hashable { case map, list }
    private struct Pair { var a: MissionGraph.Node; var b: MissionGraph.Node }

    init(focus: String?) { _selected = State(initialValue: focus) }

    var body: some View {
        Group {
            if let g = mission.graph {
                loaded(g)
            } else if let e = mission.graphError {
                HelmLoadFailed(message: e, retry: { await mission.loadGraph(store.api) })
            } else {
                ProgressView().tint(HelmColor.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .helmScreen()
        .navigationTitle("Graph")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Find a track, application or note")
        .toolbar {
            if let n = mission.graph?.suggested.count, n > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSuggestions = true } label: {
                        Label("\(n) to review", systemImage: "link.badge.plus").labelStyle(.titleAndIcon)
                    }
                    .accessibilityIdentifier("graph-suggestions")
                }
            }
        }
        .task { await mission.loadGraph(store.api) }
        .task(id: mission.graph?.nodes.map(\.id)) { await layOut() }
        .sheet(isPresented: $showSuggestions) { SuggestionsSheet(mission: mission) }
        .alert("Connect", isPresented: Binding(get: { pair != nil }, set: { if !$0 { pair = nil } }), presenting: pair) { p in
            TextField("Why (optional)", text: $note)
            Button("Connect") { connect(p) }
            Button("Cancel", role: .cancel) {}
        } message: { p in
            Text("\(p.a.label) and \(p.b.label)")
        }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    private func loaded(_ g: MissionGraph) -> some View {
        Group {
            if g.nodes.isEmpty {
                HelmEmptyState(title: "Nothing to map yet",
                               message: "Projects, papers and applications appear here once the box has tracked some.",
                               systemImage: "point.3.connected.trianglepath.dotted")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if mode == .list || !trimmed.isEmpty {
                GraphList(graph: g, hidden: hidden, query: trimmed) { pick($0, g) }
            } else if positions.isEmpty {
                ProgressView().tint(HelmColor.textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GraphMap(graph: g, positions: positions, hidden: hidden, selected: selected) { pick($0, g) }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { controls(g) }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer(g) }
    }

    // MARK: Picking and connecting

    private func pick(_ id: String?, _ g: MissionGraph) {
        if let from = linkFrom {
            guard let id, id != from, let a = g.node(from), let b = g.node(id) else { return }
            Haptics.tap()
            linkFrom = nil
            query = ""
            if g.edges.contains(where: { $0.other(from) == id }) {
                HelmToast.info("Already connected")
            } else {
                note = ""
                pair = Pair(a: a, b: b)
            }
            return
        }
        if id != nil { Haptics.selection() }
        query = ""
        mode = .map
        withHelmAnimation(HelmMotion.snappy) { selected = id }
    }

    private func connect(_ p: Pair) {
        let why = note.trimmingCharacters(in: .whitespacesAndNewlines), api = store.api
        Task {
            if await mission.connect(p.a.id, p.b.id, note: why.isEmpty ? nil : why, api: api) {
                Haptics.success()
                selected = p.a.id
            }
        }
    }

    private func layOut() async {
        guard let g = mission.graph else { return }
        let index = Dictionary(g.nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let input = GraphLayout.Input(
            ids: g.nodes.map(\.id),
            themes: g.nodes.map { GraphStyle.themes.firstIndex(of: $0.theme) ?? GraphStyle.themes.count - 1 },
            themeCount: GraphStyle.themes.count,
            links: g.edges.compactMap { e in
                guard let a = index[e.a], let b = index[e.b] else { return nil }
                return GraphLayout.Link(a: a, b: b)
            })
        let placed = await Task.detached(priority: .userInitiated) { GraphLayout.positions(input) }.value
        if !Task.isCancelled { positions = placed }
    }

    // MARK: Controls

    private func controls(_ g: MissionGraph) -> some View {
        VStack(spacing: HelmSpace.sm) {
            if let e = mission.graphError {
                HelmErrorCard(message: "Showing the last copy. \(e)", retry: { await mission.loadGraph(store.api) })
                    .padding(.horizontal, HelmSpace.lg)
            }
            HelmSegmented(options: [.init(value: Mode.map, label: "Map"), .init(value: Mode.list, label: "List")],
                          selection: $mode)
                .padding(.horizontal, HelmSpace.lg)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: HelmSpace.sm) {
                    ForEach(GraphStyle.themes(in: g), id: \.self) { t in
                        ThemeChip(theme: t, type: t == "Applications" ? "application" : t == "Notes" ? "note" : "track",
                                  isOn: !hidden.contains(t)) {
                            if hidden.remove(t) == nil { hidden.insert(t) }
                        }
                    }
                }
                .padding(.horizontal, HelmSpace.lg)
            }
        }
        .padding(.vertical, HelmSpace.sm)
        .background(HelmColor.bg)
    }

    @ViewBuilder private func footer(_ g: MissionGraph) -> some View {
        if let from = linkFrom.flatMap(g.node) {
            HStack {
                Text("Pick what \(from.label) connects to")
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textPrimary)
                Spacer(minLength: HelmSpace.sm)
                Button("Cancel") { linkFrom = nil }.buttonStyle(HelmSecondaryButtonStyle())
            }
            .padding(HelmSpace.lg)
            .background(HelmColor.surface)
        } else if mode == .map, trimmed.isEmpty {
            if let n = selected.flatMap(g.node) {
                GraphNodeCard(node: n, graph: g, onPick: { pick($0, g) },
                              onConnect: { linkFrom = n.id }, onClose: { pick(nil, g) },
                              onUnlink: { id in
                                  let api = store.api
                                  Task { await mission.unlink(id, api: api) }
                              })
            } else {
                GraphKey(hasMine: g.edges.contains(where: \.mine))
            }
        }
    }
}

/// Colour key and filter in one.
private struct ThemeChip: View {
    let theme: String
    let type: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: HelmSpace.xs) {
                GraphMark(type: type)
                    .fill(GraphStyle.color(theme).opacity(isOn ? 1 : 0.3))
                    .frame(width: 10, height: 10)
                Text(theme)
                    .font(HelmFont.caption)
                    .foregroundStyle(isOn ? HelmColor.textPrimary : HelmColor.muted)
                    .strikethrough(!isOn)
            }
            .padding(.horizontal, HelmSpace.md)
            .frame(minHeight: 32)
            .background(isOn ? HelmColor.raised : HelmColor.surface, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(theme)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("graph-theme-\(theme)")
    }
}

/// What the rings and lines mean.
private struct GraphKey: View {
    let hasMine: Bool

    var body: some View {
        HStack(spacing: HelmSpace.lg) {
            entry("Waiting on you") { Circle().stroke(HelmColor.textPrimary, lineWidth: 1.5).frame(width: 12, height: 12) }
            entry("Drifting") {
                Circle().stroke(HelmColor.textPrimary, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])).frame(width: 12, height: 12)
            }
            if hasMine {
                entry("Your link") { Capsule().fill(HelmColor.lime).frame(width: 16, height: 2) }
            }
        }
        .padding(.vertical, HelmSpace.sm)
        .frame(maxWidth: .infinity)
        .background(HelmColor.bg)
        .accessibilityElement(children: .combine)
    }

    private func entry(_ title: String, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: HelmSpace.xs) {
            mark()
            Text(title).font(HelmFont.caption).foregroundStyle(HelmColor.textSecondary)
        }
    }
}

/// The picked node: what it is, what it touches and why.
private struct GraphNodeCard: View {
    @Environment(MissionNav.self) private var nav
    let node: MissionGraph.Node
    let graph: MissionGraph
    let onPick: (String) -> Void
    let onConnect: () -> Void
    let onClose: () -> Void
    let onUnlink: (String) -> Void

    var body: some View {
        let links = graph.neighbours(of: node.id)
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HStack(alignment: .top, spacing: HelmSpace.sm) {
                VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                    Text(node.label)
                        .font(HelmFont.headline)
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(2)
                    HStack(spacing: HelmSpace.sm) {
                        Text(node.type == "track" ? node.theme : GraphStyle.typeTitle(node.type))
                            .font(HelmFont.caption)
                            .foregroundStyle(HelmColor.muted)
                        if let s = node.status { TrackStatusLabel(status: s) }
                    }
                    if !node.info.isEmpty {
                        Text(node.info).font(HelmFont.caption).foregroundStyle(HelmColor.textSecondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .foregroundStyle(HelmColor.textSecondary)
                .accessibilityLabel("Close")
            }
            if links.isEmpty {
                Text("Not connected to anything yet.").font(HelmFont.subhead).foregroundStyle(HelmColor.textSecondary)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(links, id: \.edge) { l in row(l.edge, l.node) }
                    }
                }
                .frame(height: min(CGFloat(links.count) * 52, 156))
            }
            HStack(spacing: HelmSpace.sm) {
                if let r = GraphStyle.route(node) {
                    Button { nav.push(r) } label: { Text("Open").frame(maxWidth: .infinity) }
                        .accessibilityIdentifier("graph-open")
                }
                Button(action: onConnect) { Text("Connect").frame(maxWidth: .infinity) }
                    .accessibilityIdentifier("graph-connect")
            }
            .buttonStyle(HelmSecondaryButtonStyle())
        }
        .padding(HelmSpace.lg)
        .background(HelmColor.surface)
    }

    private func row(_ e: MissionGraph.Edge, _ n: MissionGraph.Node) -> some View {
        HStack(spacing: 0) {
            Button { onPick(n.id) } label: { GraphLinkLabel(node: n, why: e.why, mine: e.mine) }
                .buttonStyle(.pressable)
            if let id = e.linkId, e.mine {
                Button { onUnlink(id) } label: {
                    Image(systemName: "link.badge.minus").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .foregroundStyle(HelmColor.textSecondary)
                .accessibilityLabel("Remove link to \(n.label)")
            }
        }
        .padding(.vertical, HelmSpace.xxs)
    }
}

/// The same graph as text: every item with how many links it has.
private struct GraphList: View {
    let graph: MissionGraph
    let hidden: Set<String>
    let query: String
    let onPick: (String) -> Void

    var body: some View {
        var degree: [String: Int] = [:]
        for e in graph.edges {
            degree[e.a, default: 0] += 1
            degree[e.b, default: 0] += 1
        }
        let rows = graph.nodes.filter {
            query.isEmpty ? !hidden.contains($0.theme)
                : "\($0.label) \($0.info) \($0.theme)".localizedCaseInsensitiveContains(query)
        }
        return List {
            if rows.isEmpty {
                MissionEmptyRow(title: "Nothing here", message: "No items match.", systemImage: "point.3.connected.trianglepath.dotted")
            }
            ForEach(GraphStyle.themes(in: graph), id: \.self) { t in
                let group = rows.filter { $0.theme == t }
                    .sorted { (degree[$0.id] ?? 0, $1.label) > (degree[$1.id] ?? 0, $0.label) }
                if !group.isEmpty {
                    Section {
                        ForEach(group) { n in
                            Button { onPick(n.id) } label: { label(n, degree[n.id] ?? 0) }
                                .buttonStyle(.pressable)
                                .accessibilityIdentifier("node-\(n.id)")
                                .helmRow()
                        }
                    } header: {
                        HelmSectionHeader(title: t, trailing: "\(group.count)")
                    }
                }
            }
        }
        .helmScreen()
    }

    private func label(_ n: MissionGraph.Node, _ links: Int) -> some View {
        HStack(spacing: HelmSpace.md) {
            GraphMark(type: n.type).fill(GraphStyle.color(n.theme)).frame(width: 10, height: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(n.label).font(HelmFont.body).foregroundStyle(HelmColor.textPrimary).lineLimit(2)
                if let s = n.status { TrackStatusLabel(status: s) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: HelmSpace.sm)
            Text(MissionStyle.plural(links, "link"))
                .font(HelmFont.caption)
                .monospacedDigit()
                .foregroundStyle(HelmColor.muted)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Links the box thinks are missing. Saying no keeps them from coming back.
private struct SuggestionsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mission: MissionStore

    var body: some View {
        NavigationStack {
            List {
                let rows = mission.graph?.suggested ?? []
                if rows.isEmpty {
                    MissionEmptyRow(title: "All reviewed", message: "New suggestions show up as your work grows.",
                                    systemImage: "checkmark.circle")
                }
                ForEach(rows) { s in
                    if let g = mission.graph, let a = g.node(s.a), let b = g.node(s.b) {
                        card(s, a, b).missionCard().missionPlainRow()
                    }
                }
            }
            .helmScreen()
            .navigationTitle("Possible links")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func card(_ s: MissionGraph.Suggestion, _ a: MissionGraph.Node, _ b: MissionGraph.Node) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            ForEach([a, b]) { n in
                HStack(spacing: HelmSpace.sm) {
                    GraphMark(type: n.type).fill(GraphStyle.color(n.theme)).frame(width: 10, height: 10)
                    Text(n.label).font(HelmFont.subhead).foregroundStyle(HelmColor.textPrimary)
                }
            }
            if !s.why.isEmpty {
                Text(s.why).font(HelmFont.caption).foregroundStyle(HelmColor.textSecondary)
            }
            HStack(spacing: HelmSpace.sm) {
                Button {
                    let api = store.api
                    Task { if await mission.connect(s.a, s.b, api: api) { Haptics.success() } }
                } label: { Text("Connect").frame(maxWidth: .infinity) }
                Button {
                    let api = store.api
                    Task { await mission.reject(s, api: api) }
                } label: { Text("Not related").frame(maxWidth: .infinity) }
            }
            .buttonStyle(HelmSecondaryButtonStyle())
        }
    }
}
