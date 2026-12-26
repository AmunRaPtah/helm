#if DEBUG
import Foundation

/// Launch overrides for UI tests and CI screenshots. Compiled out of release
/// builds. Values come from the process environment:
///   HELM_SERVER, HELM_TOKEN   use this server instead of the stored one
///   HELM_TAB                  open on this HelmTab tag
///   HELM_CHAT                 push this session id
enum DebugLaunch {
    private static var env: [String: String] { ProcessInfo.processInfo.environment }

    static var config: ServerConfig? {
        guard let url = env["HELM_SERVER"] else { return nil }
        return ServerConfig(urlString: url, token: env["HELM_TOKEN"] ?? "fixture")
    }

    @MainActor static func route() {
        if let t = env["HELM_TAB"].flatMap(Int.init) { HelmRouter.shared.tabRequest = t }
        if let id = env["HELM_CHAT"] { HelmRouter.shared.openChat(id) }
    }
}
#endif
