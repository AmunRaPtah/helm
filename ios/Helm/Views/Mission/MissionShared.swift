import SwiftUI
import Observation

/// Screens pushed inside the Mission tab.
enum MissionRoute: Hashable {
    case projects
    case project(String)            // MissionTrack.id
    case oppsBoard
    case jobsBoard
    case ladder
    case opportunities(OppFilter)
    case opp(String)                // MissionOpp.id ("src|id")
    case graph(String?)             // graph node to start on
    case research
    case held
    case later                      // to-dos past this week
    case folder(String)             // box path, opened in the Files browser
    case notebook
    case book(String)               // NotebookBook.id
    case note(NoteTarget)
    case source(String, Int?)       // NotebookSource.id, passage to show
    case notebookTrash
}

struct OppFilter: Hashable {
    var area: OppArea = .opportunity
    var stage: OppStage = .needs
    var group: String? = nil
}

/// A box folder to start a chat in.
struct NewChatTarget: Identifiable {
    let path: String
    var id: String { path }
}

/// Navigation for the Mission tab, shared with every screen pushed inside it so
/// a context-menu action can push a folder or ask for a new chat.
@MainActor @Observable
final class MissionNav {
    var path: [MissionRoute] = []
    var newChat: NewChatTarget?
    /// The to-do open in the detail sheet.
    var detail: AttentionItem?

    func push(_ r: MissionRoute) { path.append(r) }
    func openFolder(_ p: String) { Haptics.tap(); push(.folder(p)) }
    func startChat(in p: String) { Haptics.tap(); newChat = NewChatTarget(path: p) }

    /// Closes the to-do sheet, then acts once it is out of the way.
    func leaveDetail(_ then: @escaping @MainActor () -> Void) {
        detail = nil
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            then()
        }
    }

    static func copy(_ text: String) {
        UIPasteboard.general.string = text
        HelmToast.success("Copied")
    }

    /// Opens a chat the way the Chats list does after creating one.
    func openChat(_ id: String) {
        Haptics.tap()
        HelmRouter.shared.openChat(id)
    }

    /// Hands a to-do to an agent and opens the chat, or opens the chat it already has.
    func handOff(_ item: AttentionItem, store: AppStore) {
        if let chat = item.chat { return openChat(chat.id) }
        Haptics.tap()
        let api = store.api
        Task {
            guard let s = await MissionStore.shared.handOff(item, api: api) else { return }
            store.upsert(s)
            HelmRouter.shared.openChat(s.id)
        }
    }

    /// Puts an agent on a track's next step and opens the chat, or opens the one still working.
    func continueTrack(_ track: MissionTrack, store: AppStore) {
        if let chat = track.chat, chat.isWorking { return openChat(chat.id) }
        Haptics.tap()
        let api = store.api
        Task {
            guard let s = await MissionStore.shared.continueTrack(track, api: api) else { return }
            store.upsert(s)
            HelmRouter.shared.openChat(s.id)
        }
    }
}

enum MissionStyle {
    static func priorityTint(_ p: MissionPriority) -> Color {
        switch p {
        case .high: return HelmColor.danger
        case .medium: return HelmColor.warning
        case .low: return HelmColor.textSecondary
        }
    }

    /// Days-left colouring for deadlines.
    static func dueTint(_ days: Int?) -> Color {
        guard let d = days else { return HelmColor.muted }
        if d <= 3 { return HelmColor.danger }
        if d <= 14 { return HelmColor.warning }
        return HelmColor.textSecondary
    }

    static func ago(_ epoch: Double?) -> String {
        guard let e = epoch, e > 0 else { return "never" }
        return Date(timeIntervalSince1970: e).formatted(.relative(presentation: .named))
    }

    static func sourceTitle(_ src: String) -> String {
        switch src {
        case "grants": return "Grants"
        case "opps500": return "Opportunity campaign"
        case "checklist": return "Checklist"
        case "jobs": return "JobFinder"
        case "campaign": return "Job campaign"
        case "ladder": return "Career ladder"
        case "work": return "Work list"
        case "task": return "To-do"
        default: return src.capitalized
        }
    }

    /// Server labels ("needs", "cover-letters") as sentence-case text.
    static func sentence(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "-", with: " ")
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    static func statusTint(_ s: TrackStatus) -> Color {
        switch s {
        case .waiting: return HelmColor.warning
        case .drifting: return HelmColor.danger
        case .moving: return HelmColor.success
        default: return HelmColor.textSecondary
        }
    }

    static func needYou(_ n: Int) -> String { n == 1 ? "1 needs you" : "\(n) need you" }

    /// Minutes as "45 min", "2 h" or "2 h 20 min".
    static func span(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(n) \(n == 1 ? one : many ?? one + "s")"
    }
}

/// Shown on a sub-screen while the full payload has never been fetched.
struct MissionLoadingRows: View {
    var body: some View {
        ForEach(0..<6, id: \.self) { _ in SkeletonRow().helmRow() }
    }
}

/// The top rows of every pushed list: skeleton on the first load, a full failure
/// with Retry when there is nothing to show, a card when cached rows stay on screen.
struct MissionLoadState: View {
    @Environment(AppStore.self) private var store
    let mission: MissionStore

    var body: some View {
        if let e = mission.fullError {
            Group {
                if mission.data == nil {
                    HelmLoadFailed(message: e, retry: { await mission.loadFull(store.api) })
                } else {
                    HelmErrorCard(message: e, retry: { await mission.loadFull(store.api) })
                }
            }
            .missionPlainRow()
        } else if mission.data == nil {
            MissionLoadingRows()
        }
    }
}

/// What a pushed detail screen shows when its item can't be found: still loading,
/// failed to load, or gone from the latest build.
struct MissionDetailFallback: View {
    @Environment(AppStore.self) private var store
    let mission: MissionStore
    let systemImage: String

    var body: some View {
        if let e = mission.fullError {
            HelmLoadFailed(message: e, retry: { await mission.loadFull(store.api) })
        } else if mission.loadingFull || mission.data == nil {
            SkeletonBlock(height: 160, radius: HelmRadius.card)
        } else {
            HelmEmptyState(title: "Not found", message: "This is no longer in the latest build.",
                           showMark: false, systemImage: systemImage)
                .frame(maxWidth: .infinity)
        }
    }
}

/// An empty state as a List row, so pull to refresh keeps working.
struct MissionEmptyRow: View {
    let title: String
    let message: String
    let systemImage: String

    var body: some View {
        HelmEmptyState(title: title, message: message, showMark: false, systemImage: systemImage)
            .frame(maxWidth: .infinity)
            .missionPlainRow()
    }
}

extension View {
    /// A List row with no card behind it, flush with the cards around it.
    func missionPlainRow() -> some View {
        listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
    }
}

/// "Open folder" / "New chat here" buttons for context menus.
struct MissionFolderActions: View {
    let nav: MissionNav
    let path: String
    var allowChat = true

    var body: some View {
        if allowChat {
            Button { nav.startChat(in: path) } label: { Label("New chat here", systemImage: "plus.bubble") }
        }
        Button { nav.openFolder(path) } label: { Label("Open folder", systemImage: "folder") }
        Button { MissionNav.copy(path) } label: { Label("Copy path", systemImage: "doc.on.doc") }
    }
}

// MARK: - Figures

/// A number over its label, for rows of figures inside a card.
struct MissionStat: View {
    let value: String
    let label: String
    var tint: Color = HelmColor.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.xxs) {
            Text(value)
                .font(HelmFont.headline)
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(label)
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Count per week as thin bars, oldest first, the current week brighter. An empty
/// week keeps a stub so the time axis stays readable.
struct WeekBars: View {
    let weeks: [Int]
    var height: CGFloat = 20
    var spacing: CGFloat = 2
    /// What is being counted, for VoiceOver ("applications").
    let noun: String

    private var top: Int { max(1, weeks.max() ?? 1) }

    var body: some View {
        HStack(alignment: .bottom, spacing: spacing) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { i, n in
                UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                    .fill(fill(i, n))
                    .frame(maxWidth: .infinity)
                    .frame(height: n == 0 ? 2 : max(4, height * CGFloat(n) / CGFloat(top)))
            }
        }
        .frame(height: height, alignment: .bottom)
        .accessibilityElement()
        .accessibilityLabel("Last \(weeks.count) weeks")
        .accessibilityValue("\(weeks.reduce(0, +)) \(noun), \(weeks.last ?? 0) this week")
    }

    private func fill(_ i: Int, _ n: Int) -> Color {
        if n == 0 { return HelmColor.fill }
        return i == weeks.count - 1 ? HelmColor.textPrimary : HelmColor.muted
    }
}

/// WeekBars with its time axis and this week's count written out.
struct WeekChart: View {
    let title: String
    let weeks: [Int]
    let noun: String

    var body: some View {
        if weeks.contains(where: { $0 > 0 }) {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                HStack {
                    Text(title)
                    Spacer(minLength: HelmSpace.sm)
                    Text("Busiest week \(weeks.max() ?? 0)").monospacedDigit()
                }
                WeekBars(weeks: weeks, height: 48, spacing: 4, noun: noun)
                HStack {
                    Text("\(weeks.count) weeks ago")
                    Spacer(minLength: HelmSpace.sm)
                    Text("This week \(weeks.last ?? 0)").monospacedDigit()
                }
            }
            .font(HelmFont.caption)
            .foregroundStyle(HelmColor.muted)
        }
    }
}

/// Applications sent against a goal: the headline of both career dashboards.
struct GoalHeader: View {
    let sent: Int
    let goal: Int
    let noun: String

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
                Text("\(sent)")
                    .font(.system(.largeTitle, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.textPrimary)
                Text(goal > 0 ? "of \(goal) \(noun) sent" : "\(noun) sent")
                    .font(HelmFont.subhead)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.textSecondary)
            }
            if goal > 0 {
                HelmBar(value: Double(sent) / Double(goal), tint: HelmColor.success, height: 6)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Show all 12" under a section that starts folded.
struct MissionMoreRow: View {
    let count: Int
    @Binding var expanded: Bool

    var body: some View {
        Button {
            Haptics.tap()
            withHelmAnimation(HelmMotion.smooth) { expanded.toggle() }
        } label: {
            HStack {
                Text(expanded ? "Show fewer" : "Show all \(count)")
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textSecondary)
                Spacer(minLength: HelmSpace.sm)
                DisclosureChevron(isExpanded: expanded).foregroundStyle(HelmColor.muted)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

/// An icon beside its words. Lists give a plain Label a wide icon column, which leaves a hole in small rows.
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: HelmSpace.xs) {
            configuration.icon
            configuration.title
        }
    }
}

/// A track's status: icon and word together, never colour alone.
struct TrackStatusLabel: View {
    let status: TrackStatus

    var body: some View {
        Label(status.title, systemImage: status.icon)
            .labelStyle(TightLabelStyle())
            .font(HelmFont.caption)
            .foregroundStyle(MissionStyle.statusTint(status))
            .lineLimit(1)
    }
}
