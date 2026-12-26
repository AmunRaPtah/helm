import SwiftUI

/// The server's page: live vitals and history, alerts that link to the
/// fix, tiles into every subsystem (containers, services, processes, network,
/// cron), quick actions, disks, GPU burst and the shell/tmux/files tools.
struct BoxView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    @State private var overview: BoxOverview?
    @State private var points: [MetricPoint] = []
    @State private var burst: [BurstModel] = []
    /// nil until the first load.
    @State private var actions: [QuickAction]?
    @State private var error: String?
    @State private var metricsError: String?
    @State private var actionsError: String?
    @State private var busyModel: String?
    @State private var pending: HelmConfirm?
    @State private var series: MetricChart.Series = .cpu
    @State private var minutes = 15
    @State private var runner = ActionRunner()
    @State private var tick = 0

    /// `overview`: what the machine list already has, so the page opens filled in.
    init(overview: BoxOverview? = nil) {
        _overview = State(initialValue: overview)
    }

    private let grid = [GridItem(.flexible(), spacing: HelmSpace.md), GridItem(.flexible(), spacing: HelmSpace.md)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HelmSpace.section) {
                if let error, overview == nil {
                    HelmLoadFailed(title: "Can't reach the server", message: error) { await refreshAll() }
                } else {
                    if let error { HelmErrorCard(message: error, retry: { await refreshAll() }) }
                    live
                }
                toolsSection
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.bottom, HelmSpace.xxl)
        }
        .helmScreen()
        .navigationTitle(overview?.system.hostname ?? "Server")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refreshAll() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refreshAll()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { break }
                tick += 1
                await loadOverview()
                if tick % 2 == 0 { await loadMetrics() }
                if tick % 6 == 0 { await loadBurst() }
            }
        }
        .onChange(of: minutes) { _, _ in Task { await loadMetrics() } }
        .actionRunner(runner, api: store.api)
        .helmConfirm($pending)
    }

    @ViewBuilder private var live: some View {
        hero
        alertsSection
        tilesSection
        actionsSection
        disksSection
        burstSection
    }

    // MARK: Hero: gauges and chart

    private var hero: some View {
        VStack(alignment: .leading, spacing: HelmSpace.lg) {
            heroHeader
            gauges
            seriesPicker
            chart
            if series == .net || series == .disk {
                HStack(spacing: HelmSpace.lg) {
                    legend(series == .net ? "In" : "Read", MetricChart.firstTint)
                    legend(series == .net ? "Out" : "Write", MetricChart.secondTint)
                }
            }
        }
        .padding(HelmSpace.lg)
        .helmCard()
    }

    private var heroHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
            PulseDot(color: heroColor, size: 8, isActive: false)
            Text(heroSubtitle)
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: HelmSpace.sm)
            if let l = overview?.latest {
                VStack(alignment: .trailing, spacing: HelmSpace.xxs) {
                    Text("↓ \(Fmt.rate(l.rx))").accessibilityLabel("Receiving \(Fmt.rate(l.rx))")
                    Text("↑ \(Fmt.rate(l.tx))").accessibilityLabel("Sending \(Fmt.rate(l.tx))")
                }
                .font(HelmFont.caption)
                .monospacedDigit()
                .foregroundStyle(HelmColor.muted)
            }
        }
    }

    @ViewBuilder private var gauges: some View {
        if let o = overview {
            HStack(spacing: 0) {
                RingGauge(label: "CPU", value: o.latest?.cpu ?? 0)
                RingGauge(label: "Memory", value: o.latest?.mem ?? Double(o.system.memUsedPct))
                RingGauge(label: "Load", value: loadPct(o), display: String(format: "%.1f", o.system.loadavg.first ?? 0),
                          tint: levelTint(loadPct(o), warn: 100, crit: 200))
                RingGauge(label: "Disk", value: Double(o.system.diskUsedPct ?? 0))
            }
        } else {
            HStack {
                ForEach(0..<4, id: \.self) { _ in
                    SkeletonBlock(width: 58, height: 58, radius: 29).frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var seriesPicker: some View {
        VStack(spacing: HelmSpace.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: HelmSpace.sm) {
                    ForEach(MetricChart.Series.allCases) { s in
                        HelmFilterChip(title: s.rawValue, isOn: series == s) { series = s }
                    }
                }
                .padding(.horizontal, HelmSpace.lg)
            }
            .padding(.horizontal, -HelmSpace.lg)
            HelmSegmented(options: [.init(value: 15, label: "15 min"), .init(value: 60, label: "1 hour")],
                          selection: $minutes)
        }
    }

    @ViewBuilder private var chart: some View {
        Group {
            if points.count >= 2 {
                MetricChart(points: points, series: series, cpus: overview?.system.cpus ?? 1)
            } else if let metricsError {
                VStack(spacing: HelmSpace.sm) {
                    Text(metricsError)
                        .font(HelmFont.caption).foregroundStyle(HelmColor.textSecondary)
                        .multilineTextAlignment(.center).lineLimit(3)
                    RetryButton { await loadMetrics() }
                }
                .frame(maxWidth: .infinity)
            } else {
                SkeletonBlock(height: 140, radius: HelmRadius.chip)
            }
        }
        .frame(minHeight: 140)
    }

    private func legend(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(c).frame(width: 12, height: 3)
            Text(t).font(HelmFont.caption).foregroundStyle(HelmColor.muted)
        }
    }

    private var heroColor: Color {
        guard error == nil, let o = overview else { return HelmColor.warning }
        if o.critCount > 0 { return HelmColor.danger }
        return o.alerts.isEmpty ? HelmColor.success : HelmColor.warning
    }

    private var heroSubtitle: String {
        guard let o = overview else { return "Connecting…" }
        var s = "Up \(o.system.uptimeText)"
        if let c = o.system.cpus { s += " · \(c) CPUs" }
        s += " · \(o.system.memTotalMB / 1024) GB RAM"
        return s
    }

    private func loadPct(_ o: BoxOverview) -> Double {
        guard let l = o.system.loadavg.first, let c = o.system.cpus, c > 0 else { return 0 }
        return l / Double(c) * 100
    }

    // MARK: Alerts

    @ViewBuilder private var alertsSection: some View {
        if let o = overview {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                HelmSectionHeader(title: "Attention", trailing: o.alerts.isEmpty ? "All clear" : "\(o.alerts.count)")
                if o.alerts.isEmpty {
                    HStack(spacing: HelmSpace.sm) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(HelmColor.success)
                        Text("Nothing needs you right now.").font(HelmFont.subhead).foregroundStyle(HelmColor.textSecondary)
                        Spacer()
                    }
                    .padding(HelmSpace.lg)
                    .helmCard()
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(o.alerts.enumerated()), id: \.element.id) { i, a in
                            NavigationLink { alertDestination(a).helmPushed() } label: { alertRow(a) }
                                .buttonStyle(.pressable)
                            if i < o.alerts.count - 1 { Divider().overlay(HelmColor.line).padding(.leading, 64) }
                        }
                    }
                    .helmCard(stroke: o.critCount > 0 ? HelmColor.danger.opacity(0.3) : nil)
                }
            }
        }
    }

    private func alertRow(_ a: BoxAlert) -> some View {
        let tint = a.level == .crit ? HelmColor.danger : HelmColor.warning
        return HStack(spacing: HelmSpace.md) {
            HelmIconTile(systemImage: alertIcon(a.kind), tint: tint)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(a.title).font(HelmFont.body).foregroundStyle(HelmColor.textPrimary).lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !a.detail.isEmpty {
                    Text(a.detail).font(HelmFont.caption).foregroundStyle(HelmColor.muted).lineLimit(1)
                }
            }
            Spacer(minLength: HelmSpace.sm)
            Image(systemName: "chevron.right").font(.system(.caption, weight: .semibold)).foregroundStyle(HelmColor.muted)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, HelmSpace.lg)
        .padding(.vertical, HelmSpace.sm)
        .contentShape(Rectangle())
    }

    private func alertIcon(_ kind: String) -> String {
        switch kind {
        case "disk": return "internaldrive"
        case "memory": return "memorychip"
        case "swap": return "arrow.left.arrow.right"
        case "load": return "speedometer"
        case "unit": return "gearshape.2"
        case "container": return "shippingbox"
        default: return "exclamationmark.triangle"
        }
    }

    @ViewBuilder private func alertDestination(_ a: BoxAlert) -> some View {
        switch a.kind {
        case "unit":
            if let t = a.target {
                LogView(title: t) { try await store.api.boxUnitLogs(t, lines: 300) }
            } else { UnitsView(initialScope: .failed) }
        case "container":
            if let t = a.target {
                LogView(title: t) { try await store.api.boxDockerLogs(t, lines: 300) }
            } else { ContainersView() }
        case "memory", "swap", "load":
            ProcessesView()
        default:
            ActionsView()
        }
    }

    // MARK: Tiles

    private var tilesSection: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "Control")
            LazyVGrid(columns: grid, spacing: HelmSpace.md) {
                let o = overview
                tile("containers", ContainersView()) {
                    StatTile(title: "Containers", value: o.map { "\($0.containersRunning)/\($0.containersTotal)" } ?? "–",
                             caption: o.map { $0.containersUnhealthy > 0 ? "\($0.containersUnhealthy) unhealthy" : "running" } ?? "",
                             systemImage: "shippingbox",
                             alert: (o?.alerts.contains { $0.kind == "container" }) ?? false)
                }
                tile("services", UnitsView(initialScope: (o?.unitsFailed ?? 0) > 0 ? .failed : .watched)) {
                    StatTile(title: "Services", value: o.map { $0.unitsFailed > 0 ? "\($0.unitsFailed)" : "OK" } ?? "–",
                             caption: o.map { $0.unitsFailed > 0 ? "failed units" : "no failures" } ?? "",
                             systemImage: "gearshape.2", alert: (o?.unitsFailed ?? 0) > 0)
                }
                tile("processes", ProcessesView()) {
                    StatTile(title: "Processes", value: o.map { String(format: "%.0f%%", $0.latest?.cpu ?? 0) } ?? "–",
                             caption: o.map { String(format: "load %.1f", $0.system.loadavg.first ?? 0) } ?? "",
                             systemImage: "cpu")
                }
                tile("network", NetworkView()) {
                    StatTile(title: "Network", value: o.map { "\($0.peersOnline)/\($0.peers)" } ?? "–",
                             caption: "WireGuard peers", systemImage: "network")
                }
                tile("tmux", TmuxListView()) {
                    StatTile(title: "tmux", value: o.map { "\($0.tmux)" } ?? "–",
                             caption: o.map { "\($0.helmChats) Helm chats" } ?? "",
                             systemImage: "rectangle.split.3x1")
                }
                tile("cron", CronView()) {
                    StatTile(title: "Cron", value: "Jobs", caption: "Scheduled commands", systemImage: "calendar.badge.clock")
                }
            }
        }
    }

    private func tile<D: View, L: View>(_ name: String, _ dest: D, @ViewBuilder label: () -> L) -> some View {
        NavigationLink { dest.helmPushed() } label: { label() }
            .buttonStyle(.pressable)
            .accessibilityIdentifier("tile-\(name)")
    }

    // MARK: Quick actions

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HelmSectionHeader(title: "Quick actions")
                Spacer()
                NavigationLink { ActionsView().helmPushed() } label: {
                    Text("Edit")
                        .font(HelmFont.subhead)
                        .foregroundStyle(HelmColor.textSecondary)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Edit quick actions")
            }
            actionsRow
        }
    }

    @ViewBuilder private var actionsRow: some View {
        if let actions, actions.isEmpty {
            NavigationLink { ActionsView().helmPushed() } label: {
                HelmNavRow(title: "Add a quick action", subtitle: "A command you run often", systemImage: "bolt")
                    .padding(.horizontal, HelmSpace.lg)
            }
            .buttonStyle(.pressable)
            .helmCard()
        } else if actions == nil, let actionsError {
            HelmErrorCard(message: actionsError, retry: { await loadActions() })
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: HelmSpace.sm) {
                    if let actions {
                        ForEach(actions) { a in actionButton(a) }
                    } else {
                        ForEach(0..<4, id: \.self) { _ in SkeletonBlock(width: 110, height: 44, radius: 22) }
                    }
                }
                .padding(.horizontal, HelmSpace.lg)
            }
            .padding(.horizontal, -HelmSpace.lg)
        }
    }

    private func actionButton(_ a: QuickAction) -> some View {
        Button { runner.trigger(a, api: store.api) } label: {
            HStack(spacing: 6) {
                if runner.running?.id == a.id {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: a.icon)
                        .foregroundStyle(a.confirm ? HelmColor.warning : HelmColor.textSecondary)
                }
                Text(a.title).foregroundStyle(HelmColor.textPrimary)
            }
            .font(HelmFont.subhead)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(Capsule().fill(HelmColor.surface))
            .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
        }
        .buttonStyle(.pressable)
        .disabled(runner.running != nil)
    }

    // MARK: Disks

    @ViewBuilder private var disksSection: some View {
        if let disks = overview?.disks, !disks.isEmpty {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                HelmSectionHeader(title: "Storage", trailing: disks.count == 1 ? "1 disk" : "\(disks.count) disks")
                VStack(alignment: .leading, spacing: HelmSpace.md) {
                    ForEach(disks) { d in
                        if d.ok {
                            Meter(label: d.mount, value: d.usedGB, limit: max(d.totalGB, 0.001),
                                  text: String(format: "%d%% · %@ free", d.usedPct, gb(d.freeGB)),
                                  tint: levelTint(Double(d.usedPct)))
                        } else {
                            HStack(spacing: HelmSpace.sm) {
                                Text(d.mount).font(HelmFont.mono(.caption)).foregroundStyle(HelmColor.textPrimary)
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(d.error ?? "Not responding").font(HelmFont.caption).foregroundStyle(HelmColor.danger)
                            }
                        }
                    }
                }
                .padding(HelmSpace.lg)
                .helmCard()
            }
        }
    }

    private func gb(_ v: Double) -> String { v >= 1000 ? String(format: "%.1f TB", v / 1000) : String(format: "%.0f GB", v) }

    // MARK: GPU burst

    @ViewBuilder private var burstSection: some View {
        if !burst.isEmpty {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                HelmSectionHeader(title: "GPU burst")
                VStack(spacing: HelmSpace.md) {
                    ForEach(burst) { m in burstRow(m) }
                }
                .padding(HelmSpace.lg)
                .helmCard()
            }
        }
    }

    private func burstRow(_ m: BurstModel) -> some View {
        HStack(spacing: HelmSpace.md) {
            HarnessBadge(harness: m.model, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.model).font(HelmFont.headline).foregroundStyle(HelmColor.textPrimary)
                HStack(spacing: 5) {
                    if m.held { PulseDot(color: HelmColor.lime, size: 6) }
                    Text(m.held ? "Running" : "Off")
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.muted)
                }
            }
            Spacer()
            if busyModel == m.model {
                ProgressView().tint(HelmColor.textSecondary)
            } else if m.held {
                Button("Release") {
                    pending = HelmConfirm(title: "Release \(m.model)?",
                                          message: "The GPU container stops. Warming it again takes a while.",
                                          button: "Release") { await burstAction(m.model, "release") }
                }
                .buttonStyle(HelmSecondaryButtonStyle(tint: HelmColor.danger))
            } else {
                Button("Warm") { Task { await burstAction(m.model, "warm") } }
                    .buttonStyle(HelmSecondaryButtonStyle())
            }
        }
    }

    // MARK: Tools

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "Tools")
            VStack(spacing: 0) {
                MachineToolRow("Shell console", "terminal") { ShellConsoleView() }
                MachineToolRow("Files", "folder") { FileBrowserView(path: "/root") }
                MachineToolRow("Claude history", "clock.arrow.circlepath") { ClaudeHistoryView() }
                MachineToolRow("Journal errors (1h)", "exclamationmark.bubble") {
                    LogView(title: "Journal errors") { try await store.api.boxJournalErrors(minutes: 60) }
                }
                MachineToolRow("All services", "gearshape.2") { UnitsView(initialScope: .all) }
                MachineToolRow("Quick actions", "bolt", last: true) { ActionsView() }
            }
            .helmCard()
        }
    }

    // MARK: Loading

    private func refreshAll() async {
        async let a: Void = loadOverview()
        async let b: Void = loadMetrics()
        async let c: Void = loadBurst()
        async let d: Void = loadActions()
        _ = await (a, b, c, d)
    }

    private func loadOverview() async {
        guard store.config.isConfigured else { return }
        do {
            let o = try await store.api.boxOverview()
            withHelmAnimation(HelmMotion.gentle) { overview = o }
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = APIClient.describe(error)
        }
    }

    private func loadMetrics() async {
        guard store.config.isConfigured else { return }
        do {
            points = try await store.api.boxMetrics(minutes: minutes, points: minutes == 15 ? 180 : 240)
            metricsError = points.count >= 2 ? nil : "No history yet. The chart fills in as the server collects it."
        } catch {
            guard !Task.isCancelled else { return }
            metricsError = APIClient.describe(error)
        }
    }

    private func loadBurst() async {
        guard store.config.isConfigured else { return }
        if let b = try? await store.api.boxBurst() { burst = b }
    }

    private func loadActions() async {
        guard store.config.isConfigured else { return }
        do {
            actions = try await store.api.boxActions()
            actionsError = nil
        } catch {
            guard !Task.isCancelled else { return }
            actionsError = APIClient.describe(error)
        }
    }

    private func burstAction(_ model: String, _ action: String) async {
        busyModel = model
        defer { busyModel = nil }
        Haptics.tap()
        do {
            try await store.api.boxBurstAction(model, action: action)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await loadBurst()
        } catch {
            HelmToast.error("Couldn't \(action) \(model): \(APIClient.describe(error))")
        }
    }
}

/// A named amount over a thin bar: disks and drives.
struct Meter: View {
    /// A mount point or drive, so it is set in mono.
    let label: String
    let value: Double
    let limit: Double
    let text: String
    var tint: Color = HelmColor.textSecondary

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(HelmFont.mono(.caption))
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: HelmSpace.sm)
                Text(text)
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.muted)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            HelmBar(value: value / max(limit, 0.001), tint: tint)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One tool on a machine's page.
struct MachineToolRow<Destination: View>: View {
    let title: String
    let icon: String
    let last: Bool
    let dest: () -> Destination

    init(_ title: String, _ icon: String, last: Bool = false, @ViewBuilder dest: @escaping () -> Destination) {
        self.title = title
        self.icon = icon
        self.last = last
        self.dest = dest
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationLink { dest().helmPushed() } label: {
                HelmNavRow(title: title, systemImage: icon)
                    .padding(.horizontal, HelmSpace.lg)
            }
            .buttonStyle(.pressable)
            if !last { Divider().overlay(HelmColor.line).padding(.leading, 64) }
        }
    }
}
