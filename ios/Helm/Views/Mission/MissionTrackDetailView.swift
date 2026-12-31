import SwiftUI

/// One track: where it stands, what moved lately, what it is waiting for and
/// what it connects to.
struct MissionTrackDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var mission = MissionStore.shared
    let trackId: String

    private var track: MissionTrack? { mission.data?.track(trackId) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HelmSpace.section) {
                if let t = track {
                    if let e = mission.fullError {
                        HelmErrorCard(message: e, retry: { await mission.loadFull(store.api) })
                    }
                    TrackHeaderCard(track: t, stages: mission.data?.stages ?? []).fadeSlideIn()
                    agent(t)
                    if !t.needs.isEmpty { TrackNeedsCard(needs: t.needs) }
                    TrackActivityCard(track: t)
                    TrackConnectionsCard(nodeId: "p:" + t.id, graph: mission.graph)
                    TrackNotebooksCard(track: t)
                    let papers = mission.data?.papers.filter { $0.track == t.id } ?? []
                    if !papers.isEmpty { TrackPapersCard(papers: papers) }
                    if !t.live.isEmpty {
                        VStack(alignment: .leading, spacing: HelmSpace.sm) {
                            HelmSectionHeader(title: "Running now", trailing: "\(t.live.count)")
                            LiveBadges(live: t.live)
                        }
                    }
                    actions(t)
                } else {
                    MissionDetailFallback(mission: mission, systemImage: "flask")
                }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.bottom, HelmSpace.xxl)
        }
        .helmScreen()
        .navigationTitle(track?.name ?? "Track")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await mission.loadFull(store.api)
            await mission.loadGraph(store.api)
        }
        .task {
            await mission.ensureFull(store.api)
            if mission.graph == nil { await mission.loadGraph(store.api) }
        }
    }

    /// Puts an agent on the next step. While one is working, the button opens its chat instead.
    @ViewBuilder private func agent(_ t: MissionTrack) -> some View {
        let busy = mission.sending.contains("t:" + t.id)
        let working = t.chat?.isWorking ?? false
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            if let chat = t.chat { AgentState(chat: chat).padding(.horizontal, HelmSpace.xs) }
            Button { nav.continueTrack(t, store: store) } label: {
                Label(working ? "Open chat" : "Continue with agent",
                      systemImage: working ? "bubble.left" : "arrow.up.forward")
                    .opacity(busy ? 0 : 1)
                    .overlay { if busy { ProgressView().controlSize(.small) } }
            }
            .buttonStyle(HelmPrimaryButtonStyle())
            .disabled(busy)
            .accessibilityIdentifier("track-continue")
            if let chat = t.chat, !working {
                Button { nav.openChat(chat.id) } label: {
                    Label("Open the last chat", systemImage: "bubble.left").frame(maxWidth: .infinity)
                }
                .buttonStyle(HelmSecondaryButtonStyle())
                .accessibilityIdentifier("track-last-chat")
            }
        }
    }

    @ViewBuilder private func actions(_ t: MissionTrack) -> some View {
        if let first = t.paths.first {
            VStack(spacing: HelmSpace.sm) {
                Button { nav.startChat(in: first) } label: {
                    Label("New chat here", systemImage: "plus.bubble").frame(maxWidth: .infinity)
                }
                .buttonStyle(HelmSecondaryButtonStyle())
                ForEach(t.paths, id: \.self) { p in
                    Button { nav.openFolder(p) } label: {
                        Label(t.paths.count == 1 ? "Open folder" : (p as NSString).lastPathComponent,
                              systemImage: "folder")
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(HelmSecondaryButtonStyle())
                    .contextMenu { MissionFolderActions(nav: nav, path: p) }
                }
            }
        }
    }
}

extension View {
    /// The padded card every Mission detail block sits in.
    func missionCard() -> some View {
        padding(HelmSpace.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .helmCard()
    }
}

private struct TrackHeaderCard: View {
    let track: MissionTrack
    let stages: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            HStack(spacing: HelmSpace.xs) {
                HelmTag(text: track.category)
                if !track.field.isEmpty { HelmTag(text: track.field) }
            }
            if !track.desc.isEmpty {
                Text(track.desc).font(HelmFont.body).foregroundStyle(HelmColor.prose)
            }
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                TrackStatusLabel(status: track.status)
                if !track.reason.isEmpty {
                    Text(track.reason).font(HelmFont.subhead).foregroundStyle(HelmColor.textSecondary)
                }
            }
            if let i = track.stageIndex, stages.indices.contains(i) {
                StageStrip(stages: stages, index: i, guessed: track.stageGuessed)
            } else if !track.stage.isEmpty {
                fact("Stage", track.stage)
            }
            if !track.next.isEmpty { fact("Next", track.next) }
            if let d = track.due {
                fact("Milestone", "\(d) (\(MissionDate.label(d)))",
                     tint: MissionStyle.dueTint(MissionDate.daysFromToday(d)))
            }
            if !track.health.isEmpty { fact("Status note", MissionStyle.sentence(track.health)) }
        }
        .missionCard()
    }

    private func fact(_ label: String, _ value: String, tint: Color = HelmColor.textPrimary) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.xxs) {
            Text(label).font(HelmFont.caption).foregroundStyle(HelmColor.muted)
            Text(value).font(HelmFont.subhead).monospacedDigit().foregroundStyle(tint)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Where a paper is between idea and published.
private struct StageStrip: View {
    let stages: [String]
    let index: Int
    let guessed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HStack(spacing: HelmSpace.xxs) {
                ForEach(stages.indices, id: \.self) { i in
                    Capsule()
                        .fill(i <= index ? HelmColor.textPrimary : HelmColor.fill)
                        .frame(height: 4)
                }
            }
            HStack {
                Text(stages[index] + (guessed ? " (guessed from the files)" : ""))
                    .foregroundStyle(HelmColor.textPrimary)
                Spacer(minLength: HelmSpace.sm)
                if index + 1 < stages.count {
                    Text("Then \(stages[index + 1].lowercased())").foregroundStyle(HelmColor.muted)
                }
            }
            .font(HelmFont.caption)
        }
        .accessibilityElement()
        .accessibilityLabel("Stage")
        .accessibilityValue("\(stages[index])\(guessed ? ", guessed from the files" : ""), step \(index + 1) of \(stages.count)")
    }
}

private struct TrackNeedsCard: View {
    let needs: [MissionTrack.Need]

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            HelmSectionHeader(title: "Waiting on you", trailing: "\(needs.count)")
            ForEach(Array(needs.enumerated()), id: \.offset) { _, n in
                VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                    Text(n.text).font(HelmFont.subhead).foregroundStyle(HelmColor.textPrimary)
                    if let d = n.due {
                        Text("Due \(MissionDate.label(d))")
                            .font(HelmFont.caption)
                            .monospacedDigit()
                            .foregroundStyle(MissionStyle.dueTint(MissionDate.daysFromToday(d)))
                    }
                }
            }
        }
        .missionCard()
    }
}

private struct TrackActivityCard: View {
    let track: MissionTrack

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.lg) {
            HStack(alignment: .top, spacing: HelmSpace.md) {
                MissionStat(value: track.last == nil ? "None" : MissionStyle.ago(track.last), label: "Last activity")
                MissionStat(value: "\(track.commits30)", label: "Commits, 30 days")
                if track.tasksTotal > 0 {
                    MissionStat(value: "\(track.tasksDone)/\(track.tasksTotal)", label: "Tasks done")
                }
            }
            WeekChart(title: "Updates per week", weeks: track.weeks, noun: "updates")
            if !track.recent.isEmpty {
                VStack(alignment: .leading, spacing: HelmSpace.md) {
                    ForEach(Array(track.recent.prefix(8).enumerated()), id: \.offset) { _, e in event(e) }
                }
            }
        }
        .missionCard()
    }

    private func event(_ e: MissionTrack.Event) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
            Image(systemName: icon(e.kind))
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(e.text).font(HelmFont.subhead).foregroundStyle(HelmColor.textPrimary).lineLimit(3)
                Text(MissionStyle.ago(e.at)).font(HelmFont.caption).foregroundStyle(HelmColor.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "commit": return "arrow.triangle.branch"
        case "done": return "checkmark.circle"
        case "doing": return "circle.lefthalf.filled"
        case "dropped": return "xmark.circle"
        default: return "circle"
        }
    }
}

private struct TrackConnectionsCard: View {
    @Environment(MissionNav.self) private var nav
    let nodeId: String
    let graph: MissionGraph?

    private var limit: Int { 6 }

    var body: some View {
        if let g = graph, g.node(nodeId) != nil {
            let links = g.neighbours(of: nodeId)
            VStack(alignment: .leading, spacing: HelmSpace.md) {
                HelmSectionHeader(title: "Connected to", trailing: "\(links.count)")
                if links.isEmpty {
                    Text("Nothing yet. Draw a link in the graph.")
                        .font(HelmFont.subhead)
                        .foregroundStyle(HelmColor.textSecondary)
                }
                ForEach(links.prefix(limit), id: \.node.id) { l in
                    Button { nav.push(GraphStyle.route(l.node) ?? .graph(l.node.id)) } label: {
                        GraphLinkLabel(node: l.node, why: l.edge.why, mine: l.edge.mine)
                    }
                    .buttonStyle(.pressable)
                }
                Button { nav.push(.graph(nodeId)) } label: {
                    Label("Show in graph", systemImage: "point.3.connected.trianglepath.dotted")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(HelmSecondaryButtonStyle())
                .accessibilityIdentifier("track-graph")
            }
            .missionCard()
        }
    }
}

private struct TrackPapersCard: View {
    @Environment(MissionNav.self) private var nav
    let papers: [MissionPaper]

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            HelmSectionHeader(title: "Papers", trailing: "\(papers.count)")
            ForEach(papers) { p in
                Button { nav.openFolder(p.path) } label: {
                    VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                        Text(p.title).font(HelmFont.subhead).foregroundStyle(HelmColor.textPrimary)
                            .multilineTextAlignment(.leading)
                        Text(p.stage).font(HelmFont.caption).foregroundStyle(HelmColor.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
        }
        .missionCard()
    }
}
