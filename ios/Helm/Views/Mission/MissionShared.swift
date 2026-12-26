import SwiftUI
import Observation

/// Screens pushed inside the Mission tab.
enum MissionRoute: Hashable {
    case projects
    case project(String)            // path
    case opportunities(OppFilter)
    case opp(String)                // MissionOpp.id ("src|id")
    case research
    case tasks
    case folder(String)             // box path, opened in the Files browser
}

struct OppFilter: Hashable {
    var stage: OppStage = .needs
    var source: String? = nil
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
    var taskBody: AttentionItem?

    func push(_ r: MissionRoute) { path.append(r) }
    func openFolder(_ p: String) { Haptics.tap(); push(.folder(p)) }
    func startChat(in p: String) { Haptics.tap(); newChat = NewChatTarget(path: p) }

    static func copy(_ text: String) {
        UIPasteboard.general.string = text
        HelmToast.success("Copied")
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
        case "jobs": return "Jobs"
        case "campaign": return "Campaign"
        case "checklist": return "Checklist"
        default: return src.capitalized
        }
    }

    /// Server labels ("needs", "cover-letters") as sentence-case text.
    static func sentence(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "-", with: " ")
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    static let sources = ["checklist", "grants", "jobs", "campaign"]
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
