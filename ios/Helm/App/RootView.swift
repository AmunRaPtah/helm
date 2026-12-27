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
            TabView(selection: selection) {
                SessionsListView()
                    .tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right") }
                    .tag(HelmTab.chats)
                MissionView()
                    .tabItem { Label("Mission", systemImage: "scope") }
                    .badge(mission.urgent)
                    .tag(HelmTab.mission)
                DropView()
                    .tabItem { Label("Drop", systemImage: "paperplane") }
                    .badge(drop.unread)
                    .tag(HelmTab.drop)
                // Box and PC share one tab (Box | PC switch) so the bar holds five tabs
                // and nothing lands under More, which broke Back navigation.
                MachinesView()
                    .tabItem { Label("Box", systemImage: "server.rack") }
                    .tag(HelmTab.box)
                FilesHomeView()
                    .tabItem { Label("Files", systemImage: "folder") }
                    .tag(HelmTab.files)
            }
            .scaleEffect(shell.isReceded && !reduceMotion ? 0.94 : 1)
            .tint(HelmColor.lime)
            .onChange(of: tab) { _, _ in Haptics.selection() }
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
            // Notes written without a connection go out as soon as there is one.
            .task(id: "notes\(scenePhase == .active)\(store.config.normalizedURLString)") {
                if scenePhase == .active { NotebookStore.shared.flush(store.api) }
                else { NotebookStore.shared.flushInBackground(store.api) }
                while scenePhase == .active, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(20))
                    if !Task.isCancelled { NotebookStore.shared.flush(store.api) }
                }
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

    /// The tab bar sets the same value again when the selected tab is tapped.
    private var selection: Binding<Int> {
        Binding(get: { tab }, set: { new in
            if new == tab { shell.scrollToTop(new) } else { tab = new }
        })
    }

    private var inboxTitle: String {
        let n = inbox.pending.count
        return n == 1 ? "Send \(inbox.pending[0].lastPathComponent)" : "Send \(n) files"
    }
}
