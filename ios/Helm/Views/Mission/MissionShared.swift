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

    static let sources = ["checklist", "grants", "jobs", "campaign"]
}

/// Square icon badge in the Files/Box row style.
struct MissionIconBadge: View {
    let systemImage: String
    var tint: Color = HelmColor.textSecondary

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(.footnote, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).fill(tint.opacity(0.12)))
    }
}

/// Shown on a sub-screen while the full payload has never been fetched.
struct MissionLoadingRows: View {
    var body: some View {
        ForEach(0..<6, id: \.self) { _ in SkeletonRow().helmRow() }
    }
}

/// Small amber banner for a failed fetch while cached data is on screen.
struct MissionErrorBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: HelmSpace.sm) {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(HelmColor.warning)
            Text(message)
                .font(.footnote)
                .foregroundStyle(HelmColor.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(HelmSpace.md)
        .helmCard(radius: HelmRadius.chip, fill: HelmColor.warning.opacity(0.08), stroke: HelmColor.warning.opacity(0.25))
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
        Button { UIPasteboard.general.string = path } label: { Label("Copy path", systemImage: "doc.on.doc") }
    }
}
