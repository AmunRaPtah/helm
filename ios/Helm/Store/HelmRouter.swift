import Foundation
import Observation

/// Tab tags. They are stable identifiers, not positions (Mission was added later
/// as the second tab with tag 5).
enum HelmTab {
    static let chats = 0
    static let box = 1
    static let files = 2
    static let drop = 3
    static let pc = 4
    static let mission = 5
}

/// Cross-tab navigation requests: one screen asks, RootView / SessionsListView
/// carry it out and clear the request.
@MainActor @Observable
final class HelmRouter {
    static let shared = HelmRouter()

    /// A tab RootView should switch to.
    var tabRequest: Int?
    /// A chat the Chats tab should push.
    var chatRequest: String?

    private init() {}

    func show(tab: Int) { tabRequest = tab }

    /// Opens a chat the way the Chats list does after creating one.
    func openChat(_ id: String) {
        chatRequest = id
        tabRequest = HelmTab.chats
    }
}
