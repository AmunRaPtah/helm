import SwiftUI

/// Docker containers grouped by compose project, with live stats and actions.
struct ContainersView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", running = "Running", stopped = "Stopped", trouble = "Trouble"
        var id: String { rawValue }
    }

    @State private var listing: DockerListing?
    @State private var error: String?
    @State private var query = ""
    @State private var filter: Filter = .all
    @State private var busy: String?
    @State private var result: ShellResult?
    @State private var resultTitle = ""
    @State private var showResult = false
    @State private var pending: HelmConfirm?

    private var filtered: [DockerContainer] {
        (listing?.containers ?? []).filter { c in
            switch filter {
            case .all: break
            case .running: if !c.isRunning { return false }
            case .stopped: if c.isRunning { return false }
            case .trouble: if !c.isTrouble { return false }
            }
            guard !query.isEmpty else { return true }
            return c.name.localizedCaseInsensitiveContains(query)
                || c.image.localizedCaseInsensitiveContains(query)
                || c.project.localizedCaseInsensitiveContains(query)
        }
    }

    private var groups: [(String, [DockerContainer])] {
        let d = Dictionary(grouping: filtered) { $0.project.isEmpty ? "standalone" : $0.project }
        return d.keys.sorted { a, b in
            if a == "standalone" { return false }
            if b == "standalone" { return true }
            return a < b
        }.map { k in
            (k, d[k]!.sorted { ($0.isTrouble ? 0 : $0.isRunning ? 1 : 2, $0.name) < ($1.isTrouble ? 0 : $1.isRunning ? 1 : 2, $1.name) })
        }
    }

    var body: some View {
        List {
            filterSection
            if listing == nil {
                firstLoad
            } else if filtered.isEmpty {
                emptyState.controlPlainRow()
            }
            ForEach(groups, id: \.0) { project, items in
                Section {
                    ForEach(items) { c in containerRow(c) }
                } header: {
                    HelmSectionHeader(title: project, trailing: "\(items.filter(\.isRunning).count)/\(items.count)")
                }
            }
        }
        .helmScreen()
        .navigationTitle("Containers")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Name, image, project")
        .refreshable { await load(wait: true) }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await load(wait: listing == nil)
                try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
        }
        .sheet(isPresented: $showResult) {
            CommandOutputSheet(title: resultTitle, result: result, running: busy != nil)
        }
        .helmConfirm($pending)
    }

    private var filterSection: some View {
        Section {
            HelmSegmented(options: Filter.allCases.map { HelmSegmented<Filter>.Option(value: $0, label: $0.rawValue) },
                          selection: $filter)
                .controlPlainRow()
                .accessibilityIdentifier("containers-filter")
            if let error, listing != nil {
                HelmErrorCard(message: error, retry: { await load(wait: true) })
                    .padding(.top, HelmSpace.md)
                    .controlPlainRow()
            }
        } footer: {
            if let l = listing {
                Text(footer(l)).font(HelmFont.caption).monospacedDigit().foregroundStyle(HelmColor.muted)
            }
        }
    }

    @ViewBuilder private var firstLoad: some View {
        if let error {
            HelmLoadFailed(title: "Couldn't load containers", message: error) { await load(wait: true) }
                .controlPlainRow()
        } else {
            ControlSkeletonRows()
        }
    }

    private var emptyState: some View {
        HelmEmptyState(title: query.isEmpty && filter == .trouble ? "No trouble" : "No containers",
                       message: query.isEmpty ? "Nothing matches this filter." : "Nothing matches \u{201C}\(query)\u{201D}.",
                       showMark: false, systemImage: "shippingbox")
            .frame(maxWidth: .infinity)
    }

    private func containerRow(_ c: DockerContainer) -> some View {
        NavigationLink { ContainerDetailView(container: c).helmPushed() } label: { row(c) }
            .helmRow()
            .contextMenu { actionButtons(c) }
            .swipeActions(edge: .trailing) {
                if c.isRunning {
                    Button { ask(c, "restart") } label: { Label("Restart", systemImage: "arrow.clockwise") }
                        .tint(HelmColor.raised)
                } else {
                    Button { Task { await act(c, "start") } } label: { Label("Start", systemImage: "play.fill") }
                        .tint(HelmColor.raised)
                }
            }
    }

    private func row(_ c: DockerContainer) -> some View {
        HStack(spacing: HelmSpace.md) {
            PulseDot(color: dotColor(c), size: 7, isActive: c.isTrouble)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(c.name)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(1)
                Text(c.status)
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(c.isTrouble ? HelmColor.danger : HelmColor.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: HelmSpace.xs)
            if busy == c.name {
                ProgressView().controlSize(.small)
            } else if let cpu = c.cpu {
                usage(cpu, c.mem)
            }
        }
        .frame(minHeight: 44)
    }

    private func usage(_ cpu: Double, _ mem: String?) -> some View {
        VStack(alignment: .trailing, spacing: HelmSpace.xxs) {
            Text(String(format: "%.1f%%", cpu))
                .font(HelmFont.subhead)
                .foregroundStyle(cpu > 80 ? HelmColor.warning : HelmColor.textSecondary)
            if let mem {
                Text(mem.components(separatedBy: " /").first ?? mem)
                    .font(HelmFont.caption).foregroundStyle(HelmColor.muted)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }

    @ViewBuilder private func actionButtons(_ c: DockerContainer) -> some View {
        if c.isRunning {
            Button { ask(c, "restart") } label: { Label("Restart", systemImage: "arrow.clockwise") }
            Button { ask(c, "stop") } label: { Label("Stop", systemImage: "stop.fill") }
            Button { ask(c, "pause") } label: { Label("Pause", systemImage: "pause.fill") }
            Button(role: .destructive) { ask(c, "kill") } label: { Label("Kill", systemImage: "xmark.octagon") }
        } else if c.state == "paused" {
            Button { Task { await act(c, "unpause") } } label: { Label("Resume", systemImage: "play.fill") }
        } else {
            Button { Task { await act(c, "start") } } label: { Label("Start", systemImage: "play.fill") }
        }
    }

    private func ask(_ c: DockerContainer, _ action: String) {
        pending = DockerAction.confirm(action, name: c.name) { await act(c, action) }
    }

    private func dotColor(_ c: DockerContainer) -> Color {
        if c.isTrouble { return HelmColor.danger }
        if c.state == "paused" { return HelmColor.warning }
        return c.isRunning ? HelmColor.lime : HelmColor.muted
    }

    private func footer(_ l: DockerListing) -> String {
        let run = l.containers.filter(\.isRunning).count
        var s = "\(run) running · \(l.containers.count) total"
        if let a = l.ageSeconds { s += " · updated \(Int(a))s ago" }
        if l.refreshing { s += " · refreshing" }
        return s
    }

    private func load(wait: Bool) async {
        guard store.config.isConfigured else { return }
        do {
            listing = try await store.api.boxDocker(stats: true)
            error = listing?.error
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
    }

    private func act(_ c: DockerContainer, _ action: String) async {
        busy = c.name
        defer { busy = nil }
        Haptics.tap()
        resultTitle = "\(action.capitalized) \(c.name)"
        do {
            let r = ShellResult(json: try await store.api.boxDockerAction(c.name, action: action))
            if r.ok {
                HelmToast.success("\(c.name) \(DockerAction.done(action))")
            } else {
                Haptics.warning()
                result = r
                showResult = true
            }
        } catch {
            HelmToast.error(APIClient.describe(error))
        }
        busy = nil
        do {
            listing = try await DockerAction.freshListing(store.api)
            error = listing?.error
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
    }
}

/// Wording and follow-up shared by the container list and the detail screen.
private enum DockerAction {
    static func confirm(_ action: String, name: String, run: @escaping @MainActor () async -> Void) -> HelmConfirm {
        let message: String
        switch action {
        case "restart": message = "It is unavailable until it is back up."
        case "stop": message = "It stays down until you start it again."
        case "pause": message = "Its processes freeze until you resume it."
        default: message = "Sends SIGKILL. The container stops immediately without cleanup."
        }
        return HelmConfirm(title: "\(action.capitalized) \(name)?", message: message,
                           button: action.capitalized, action: run)
    }

    static func done(_ action: String) -> String {
        switch action {
        case "restart": return "restarted"
        case "stop": return "stopped"
        case "start": return "started"
        case "pause": return "paused"
        case "unpause": return "resumed"
        default: return "killed"
        }
    }

    /// The server re-reads its container list in the background after an action, so the first
    /// answer can still be the old one. Ask again, briefly, until it is newer than the action.
    @MainActor
    static func freshListing(_ api: APIClient) async throws -> DockerListing {
        let acted = Date()
        var listing = try await api.boxDocker(stats: true)
        for _ in 0..<5 {
            if let age = listing.ageSeconds, age <= Date().timeIntervalSince(acted) + 0.5 { break }
            try await Task.sleep(nanoseconds: 600_000_000)
            listing = try await api.boxDocker(stats: true)
        }
        return listing
    }
}

/// One container: facts, actions and its log tail.
struct ContainerDetailView: View {
    @Environment(AppStore.self) private var store
    let container: DockerContainer
    @State private var current: DockerContainer?
    @State private var busy: String?
    @State private var error: String?
    @State private var pending: HelmConfirm?

    /// The latest known state; the one passed in is only where it starts.
    private var c: DockerContainer { current ?? container }

    var body: some View {
        List {
            if let error {
                HelmErrorCard(message: error, retry: { await load() })
                    .controlPlainRow()
            }
            factsSection
            actionsSection
            Section {
                NavigationLink {
                    LogView(title: container.name) { try await store.api.boxDockerLogs(container.name, lines: 400) }
                        .helmPushed()
                } label: {
                    HelmNavRow(title: "Logs", systemImage: "text.alignleft", chevron: false)
                }
                .accessibilityIdentifier("container-logs")
                .helmRow()
            }
        }
        .helmScreen()
        .navigationTitle(container.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .helmConfirm($pending)
    }

    private var factsSection: some View {
        Section {
            ControlFactRow(label: "State", value: c.state + (c.health.isEmpty ? "" : " · \(c.health)"),
                           tint: c.isTrouble ? HelmColor.danger : HelmColor.textPrimary)
            ControlFactRow(label: "Status", value: c.status)
            ControlFactRow(label: "Image", value: c.image, mono: true)
            if !c.project.isEmpty { ControlFactRow(label: "Project", value: c.project) }
            if !c.ports.isEmpty { ControlFactRow(label: "Ports", value: c.ports, mono: true) }
            if let cpu = c.cpu { ControlFactRow(label: "CPU", value: String(format: "%.1f%%", cpu)) }
            if let mem = c.mem { ControlFactRow(label: "Memory", value: mem) }
            ControlFactRow(label: "ID", value: c.id, mono: true)
        } header: {
            HelmSectionHeader(title: "Container")
        }
    }

    private var actionsSection: some View {
        Section {
            ControlButtonRow {
                ControlActionButton(title: "Restart", systemImage: "arrow.clockwise", busy: busy == "restart") { ask("restart") }
                if c.isRunning {
                    ControlActionButton(title: "Stop", systemImage: "stop.fill", busy: busy == "stop") { ask("stop") }
                } else {
                    ControlActionButton(title: "Start", systemImage: "play.fill", busy: busy == "start") {
                        Task { await act("start") }
                    }
                }
                ControlActionButton(title: "Kill", systemImage: "xmark.octagon", tint: HelmColor.danger,
                                    busy: busy == "kill") { ask("kill") }
            }
            .disabled(busy != nil)
        } header: {
            HelmSectionHeader(title: "Actions")
        }
    }

    private func ask(_ action: String) {
        pending = DockerAction.confirm(action, name: container.name) { await act(action) }
    }

    private func load() async {
        await reload { try await store.api.boxDocker(stats: true) }
    }

    private func reload(_ fetch: () async throws -> DockerListing) async {
        do {
            let listing = try await fetch()
            if let fresh = listing.containers.first(where: { $0.name == container.name }) {
                current = fresh
                error = listing.error
            } else {
                error = listing.error ?? "\(container.name) is no longer listed."
            }
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
    }

    private func act(_ action: String) async {
        busy = action
        defer { busy = nil }
        Haptics.tap()
        do {
            let r = ShellResult(json: try await store.api.boxDockerAction(container.name, action: action))
            if r.ok {
                HelmToast.success("\(container.name) \(DockerAction.done(action))")
            } else {
                HelmToast.error("\(action.capitalized) failed: \(r.output)")
            }
        } catch {
            HelmToast.error(APIClient.describe(error))
        }
        await reload { try await DockerAction.freshListing(store.api) }
    }
}
