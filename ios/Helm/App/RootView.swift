import SwiftUI

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inbox = FileInbox.shared
    @State private var drop = DropStore.shared
    @State private var mission = MissionStore.shared
    @State private var router = HelmRouter.shared
    @State private var shell = TabShell.shared
    @State private var askInbox = false
    @State private var showInbox = false
    @State private var tab = HelmTab.chats

    var body: some View {
        if store.config.isConfigured {
            TabView(selection: $tab) {
                SessionsListView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(HelmTab.chats)
                MissionView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(HelmTab.mission)
                DropView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(HelmTab.drop)
                // Box and PC share one tab (Box | PC switch) so the bar holds five tabs
                // and nothing lands under More, which broke Back navigation.
                MachinesView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(HelmTab.box)
                FilesHomeView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(HelmTab.files)
            }
            .overlay { tabBar }
            .scaleEffect(shell.isReceded && !reduceMotion ? 0.94 : 1)
            .tint(HelmColor.lime)
            .onChange(of: tab) { _, _ in Haptics.tap() }
            // Keeps the Drop thread (and its tab badge) current while the app is open.
            .task(id: "\(scenePhase == .active)\(store.config.normalizedURLString)") {
                guard scenePhase == .active else { return }
                await drop.run(api: store.api)
            }
            // Mission summary for the tab badge (the Mission screen refreshes on its own too).
            .task(id: "mission\(scenePhase == .active)\(store.config.normalizedURLString)") {
                guard scenePhase == .active else { return }
                await mission.run(api: store.api)
            }
            // The chat list polls faster, but only on its own tab. This one notices
            // agents that finish while another tab is open.
            .task(id: "chats\(scenePhase == .active)\(store.config.normalizedURLString)") {
                while scenePhase == .active, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard !Task.isCancelled else { return }
                    await store.refresh()
                }
            }
            .onChange(of: store.actionError) { _, error in
                guard let error else { return }
                HelmToast.error(error)
                store.actionError = nil
            }
            // Another screen asked for a tab (Mission -> Box, Mission -> a new chat).
            .onChange(of: router.tabRequest) { _, t in
                guard let t else { return }
                tab = t == HelmTab.pc ? HelmTab.box : t
                router.tabRequest = nil
            }
            // Files shared into Helm from another app ("Open in Helm"): Drop or a box folder.
            .onChange(of: inbox.pending.count) { _, n in if n > 0 { askInbox = true } }
            .onAppear { if !inbox.pending.isEmpty { askInbox = true } }
            #if DEBUG
            .task { DebugLaunch.route() }
            #endif
            .confirmationDialog(inboxTitle, isPresented: $askInbox, titleVisibility: .visible) {
                Button("Send to Drop") {
                    let urls = inbox.pending
                    inbox.pending = []
                    tab = HelmTab.drop
                    drop.send(urls, owned: true)
                }
                Button("Upload to a box folder\u{2026}") { showInbox = true }
                Button("Cancel", role: .cancel) {
                    for u in inbox.pending { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
                    inbox.pending = []
                }
            }
            .sheet(isPresented: $showInbox) {
                NavigationStack { BoxUploadView() }
                    .environment(store)
            }
        } else {
            NavigationStack {
                SettingsView(isOnboarding: true)
            }
        }
    }

    private var tabBar: some View {
        GeometryReader { geo in
            let gap = FloatingTabBar.gap(safeBottom: geo.safeAreaInsets.bottom)
            FloatingTabBar(items: [
                HelmTabItem(id: HelmTab.chats, title: "Chats", symbol: "bubble.left.and.bubble.right"),
                HelmTabItem(id: HelmTab.mission, title: "Mission", symbol: "scope", badge: mission.urgent),
                HelmTabItem(id: HelmTab.drop, title: "Drop", symbol: "paperplane", badge: drop.unread),
                HelmTabItem(id: HelmTab.box, title: "Box", symbol: "server.rack"),
                HelmTabItem(id: HelmTab.files, title: "Files", symbol: "folder"),
            ], selection: $tab, isVisible: shell.isBarVisible(on: tab))
            .padding(.bottom, gap)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .onChange(of: gap, initial: true) { _, g in
                shell.inset = FloatingTabBar.height + g + HelmSpace.sm
            }
        }
        .ignoresSafeArea(.keyboard)
    }

    private var inboxTitle: String {
        let n = inbox.pending.count
        return n == 1 ? "Send \(inbox.pending[0].lastPathComponent)" : "Send \(n) files"
    }
}
