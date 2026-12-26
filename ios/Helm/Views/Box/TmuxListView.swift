import SwiftUI

/// All tmux sessions on the box. Tap to view the live pane; swipe to kill.
/// The top section controls helmd's reaper, which kills idle sessions on its own.
struct TmuxListView: View {
    @Environment(AppStore.self) private var store
    @State private var sessions: [TmuxSession] = []
    @State private var reaper: ReaperState?
    @State private var error: String?
    @State private var loaded = false
    @State private var pending: HelmConfirm?

    var body: some View {
        List {
            if loaded {
                if let error {
                    HelmErrorCard(message: error, retry: { await load() }).controlPlainRow()
                }
                if let r = reaper { reaperSection(r) }
                sessionSection
            } else if let error {
                HelmLoadFailed(title: "Couldn't load tmux", message: error) { await load() }
                    .controlPlainRow()
            } else {
                ControlSkeletonRows(count: 4)
            }
        }
        .helmScreen()
        .navigationTitle("tmux")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .helmConfirm($pending)
    }

    private var sessionSection: some View {
        Section {
            if sessions.isEmpty {
                HelmEmptyState(title: "No tmux sessions",
                               message: "Nothing is running in tmux on the box right now.",
                               showMark: false, systemImage: "rectangle.split.3x1")
                    .frame(maxWidth: .infinity)
                    .controlPlainRow()
            }
            ForEach(sessions) { s in
                NavigationLink {
                    TmuxCaptureView(name: s.name).helmPushed()
                } label: {
                    sessionLabel(s)
                }
                .swipeActions {
                    Button { askKill(s) } label: { Label("Kill", systemImage: "xmark.octagon") }
                        .tint(HelmColor.danger)
                }
                .helmRow()
            }
        } header: {
            if !sessions.isEmpty {
                HelmSectionHeader(title: "Sessions", trailing: "\(sessions.count)")
            }
        }
    }

    private func reaperSection(_ r: ReaperState) -> some View {
        Section {
            Toggle("Auto-kill idle sessions", isOn: Binding(
                get: { r.enabled },
                set: { v in saveReaper(enabled: v) }))
                .tint(HelmColor.lime)
                .accessibilityIdentifier("tmux-auto-kill")
                .helmRow()
            Stepper("After \(Int(r.idleHours)) h idle", value: Binding(
                get: { r.idleHours },
                set: { v in saveReaper(idleHours: v) }), in: 1...336, step: 1)
                .monospacedDigit()
                .helmRow()
            Toggle("Include non-Helm sessions", isOn: Binding(
                get: { r.includeNonHelm },
                set: { v in saveReaper(includeNonHelm: v) }))
                .tint(HelmColor.lime)
                .helmRow()
            Button { askReap(r) } label: {
                Text(r.candidates.isEmpty ? "No stale sessions" : "Kill \(r.candidates.count) stale now")
                    .foregroundStyle(r.candidates.isEmpty ? HelmColor.muted : HelmColor.danger)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .disabled(r.candidates.isEmpty)
            .accessibilityIdentifier("tmux-kill-stale")
            .helmRow()
        } header: {
            HelmSectionHeader(title: "Auto-kill")
        } footer: {
            Text("Checked every 15 min. Attached sessions and \"main\" are never killed. Killed chats can be resumed.")
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
        }
        .font(HelmFont.body)
    }

    private func sessionLabel(_ s: TmuxSession) -> some View {
        HStack(spacing: HelmSpace.md) {
            HelmIconTile(systemImage: s.isHelm ? "bubble.left.and.text.bubble.right" : "rectangle.split.3x1")
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(s.name)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(1)
                Text("\(s.windows) window\(s.windows == 1 ? "" : "s")\(s.attached ? " · attached" : "")\(s.idleLabel.map { " · " + $0 } ?? "")")
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.muted)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: 44)
    }

    private func load() async {
        do {
            sessions = try await store.api.boxTmux()
            loaded = true
            reaper = try await store.api.boxReaper()
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
    }

    private func saveReaper(enabled: Bool? = nil, idleHours: Double? = nil, includeNonHelm: Bool? = nil) {
        guard let r = reaper else { return }
        Task {
            Haptics.tap()
            do {
                reaper = try await store.api.boxReaperSet(
                    enabled: enabled ?? r.enabled,
                    idleHours: idleHours ?? r.idleHours,
                    includeNonHelm: includeNonHelm ?? r.includeNonHelm)
            } catch {
                HelmToast.error(APIClient.describe(error))
            }
        }
    }

    private func askReap(_ r: ReaperState) {
        let n = r.candidates.count
        let names = r.candidates.prefix(5).joined(separator: ", ") + (n > 5 ? " and \(n - 5) more" : "")
        pending = HelmConfirm(title: "Kill \(n) stale session\(n == 1 ? "" : "s")?", message: names, button: "Kill") {
            await runReaper()
        }
    }

    private func runReaper() async {
        Haptics.tap()
        do {
            reaper = try await store.api.boxReaperRun()
            HelmToast.success("Stale sessions killed")
        } catch {
            HelmToast.error(APIClient.describe(error))
        }
        await load()
    }

    private func askKill(_ s: TmuxSession) {
        pending = HelmConfirm(title: "Kill \(s.name)?",
                              message: s.isHelm ? "Whatever runs in it stops. The chat can be resumed."
                                : "Whatever runs in it stops.",
                              button: "Kill") { await kill(s.name) }
    }

    private func kill(_ name: String) async {
        Haptics.tap()
        do {
            try await store.api.boxTmuxKill(name)
            HelmToast.success("Killed \(name)")
        } catch {
            HelmToast.error(APIClient.describe(error))
        }
        await load()
    }
}

/// Live pane capture for one tmux session, with a key-send bar.
struct TmuxCaptureView: View {
    @Environment(AppStore.self) private var store
    let name: String

    @State private var text = ""
    @State private var keys = ""
    @State private var error: String?
    @State private var loaded = false
    @State private var autoRefresh = true
    @State private var follower = BottomFollower()

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                GeometryReader { outer in
                    ScrollView {
                        VStack(spacing: 0) {
                            pane
                            BottomFollowSentinel()
                                .id("bottom")
                        }
                        .coordinateSpace(name: bottomFollowContent)
                    }
                    .coordinateSpace(name: bottomFollowViewport)
                    .startsAtBottom()
                    .background(HelmColor.well)
                    .refreshable { await load() }
                    .onPreferenceChange(BottomFollowKey.self) { m in
                        follower.update(m, viewport: outer.size.height)
                    }
                    .onChange(of: text) { _, _ in
                        // Only follow new output if the user is at the bottom.
                        guard follower.following else { return }
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
            if let error, loaded {
                HelmErrorCard(message: error, retry: { await load() })
                    .padding(HelmSpace.sm)
            }
            sendBar
        }
        .background(HelmColor.bg.ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { liveButton } }
        .task(id: autoRefresh) {
            while !Task.isCancelled && autoRefresh {
                await load()
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
            if !autoRefresh { await load() }
        }
    }

    @ViewBuilder private var pane: some View {
        if loaded {
            Text(text.isEmpty ? "(empty pane)" : text)
                .font(HelmFont.mono(.caption))
                .foregroundStyle(text.isEmpty ? HelmColor.muted : HelmColor.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(HelmSpace.md)
        } else if let error {
            HelmLoadFailed(title: "Couldn't read the pane", message: error) { await load() }
        } else {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                ForEach(0..<8, id: \.self) { i in SkeletonBlock(width: i % 3 == 2 ? 160 : nil, height: 11) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(HelmSpace.md)
            .accessibilityHidden(true)
        }
    }

    private var liveButton: some View {
        Button { Haptics.tap(); autoRefresh.toggle() } label: {
            HStack(spacing: HelmSpace.xs) {
                if autoRefresh { PulseDot(size: 6) }
                Image(systemName: autoRefresh ? "pause.fill" : "play.fill")
                    .foregroundStyle(HelmColor.textSecondary)
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(autoRefresh ? "Pause live updates" : "Resume live updates")
        .accessibilityIdentifier("tmux-live")
    }

    private var sendBar: some View {
        HStack(spacing: HelmSpace.sm) {
            Text("›")
                .font(HelmFont.mono(.body, weight: .bold))
                .foregroundStyle(HelmColor.muted)
                .accessibilityHidden(true)
            TextField("Send keys", text: $keys)
                .font(HelmFont.mono(.callout))
                .foregroundStyle(HelmColor.textPrimary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(send)
                .frame(minHeight: 44)
                .accessibilityIdentifier("tmux-keys")
            Button { send() } label: {
                Image(systemName: "paperplane.fill")
                    .foregroundStyle(keys.isEmpty ? HelmColor.muted : HelmColor.lime)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .disabled(keys.isEmpty)
            .accessibilityLabel("Send keys")
            .accessibilityIdentifier("tmux-send")
        }
        .padding(.leading, HelmSpace.md)
        .helmCard(fill: HelmColor.raised)
        .padding(HelmSpace.sm)
        .background(HelmColor.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(HelmColor.line).frame(height: 1)
        }
    }

    private func load() async {
        do {
            text = try await store.api.boxTmuxCapture(name, lines: 300)
            loaded = true
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
    }

    private func send() {
        let k = keys
        guard !k.isEmpty else { return }
        keys = ""
        Task {
            Haptics.tap()
            do {
                try await store.api.boxTmuxSend(name, keys: k)
            } catch {
                if keys.isEmpty { keys = k }
                HelmToast.error(APIClient.describe(error))
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            await load()
        }
    }
}
