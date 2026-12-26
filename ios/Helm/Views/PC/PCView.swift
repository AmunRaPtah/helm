import SwiftUI

/// The Windows PC, reached from the box through a reverse ssh tunnel (helmd pc.py).
/// Status, system info, power, a PowerShell console, processes and files, plus a
/// shortcut to start a Claude session that runs on the PC. Every call takes ~2-5 s,
/// so it polls slowly: status every 20 s, system info every 60 s.
struct PCView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    @State private var status: PCStatus?
    @State private var system: PCSystem?
    @State private var error: String?
    @State private var checking = false
    @State private var tick = 0

    @State private var pending: HelmConfirm?
    @State private var powerRunning: PowerAction?
    @State private var powerResult: ShellResult?
    @State private var showPowerOutput = false

    @State private var showNew = false
    @State private var chatId: String?

    init(status: PCStatus? = nil, system: PCSystem? = nil) {
        _status = State(initialValue: status)
        _system = State(initialValue: system)
    }

    private var online: Bool { status?.online ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HelmSpace.section) {
                if let error, online { HelmErrorCard(message: error, retry: { await refreshAll() }) }
                statusCard
                if online {
                    newSessionButton
                    systemSection
                    toolsSection
                    powerSection
                } else if status != nil {
                    toolsSection.opacity(0.5)
                }
            }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.bottom, HelmSpace.xxl)
        }
        .helmScreen()
        .navigationTitle(system?.hostname ?? "PC")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refreshAll() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refreshAll()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if Task.isCancelled { break }
                tick += 1
                await loadStatus()
                if online && (tick % 3 == 0 || system == nil) { await loadSystem() }
            }
        }
        .navigationDestination(item: $chatId) { id in
            ChatScreen(sessionId: id)
                .helmPushed()
        }
        .sheet(isPresented: $showNew) {
            NewSessionSheet(initialHarness: "pc") { session in
                showNew = false
                chatId = session.id
            }
        }
        .sheet(isPresented: $showPowerOutput) {
            CommandOutputSheet(title: "Power", result: powerResult, running: powerRunning != nil)
        }
        .helmConfirm($pending)
    }

    // MARK: Status

    @ViewBuilder private var statusCard: some View {
        if let s = status {
            VStack(alignment: .leading, spacing: HelmSpace.md) {
                statusHeader(s)
                if s.online { onlineTags(s) } else { offlineDetails(s) }
                if let c = s.checked {
                    Text("Checked " + c.formatted(.relative(presentation: .named)))
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.muted)
                }
            }
            .padding(HelmSpace.lg)
            .helmCard(stroke: s.online ? nil : HelmColor.danger.opacity(0.35))
        } else if let error {
            HelmLoadFailed(title: "Can't check the PC", message: error) { await refreshAll() }
        } else {
            VStack(alignment: .leading, spacing: HelmSpace.md) {
                Text("Reaching the PC…")
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textSecondary)
                SkeletonBlock(width: 180, height: 14)
                SkeletonBlock(width: 120, height: 10)
            }
            .padding(HelmSpace.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .helmCard()
        }
    }

    private func statusHeader(_ s: PCStatus) -> some View {
        HStack(spacing: HelmSpace.sm) {
            PulseDot(color: s.online ? HelmColor.success : HelmColor.danger, size: 8, isActive: false)
            Text(system?.hostname ?? s.host)
                .font(HelmFont.headline)
                .foregroundStyle(HelmColor.textPrimary)
                .lineLimit(1)
            Spacer()
            if checking {
                ProgressView().controlSize(.small)
            } else {
                HelmTag(text: s.online ? "Online" : "Offline", tint: s.online ? HelmColor.success : HelmColor.danger)
            }
        }
        .frame(minHeight: 24)
    }

    private func onlineTags(_ s: PCStatus) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: HelmSpace.sm) {
                if let ms = s.latencyMs {
                    HelmTag(text: "\(ms) ms", systemImage: "bolt.horizontal",
                            tint: ms > 400 ? HelmColor.warning : HelmColor.textSecondary)
                }
                if let c = s.claude, !c.isEmpty { HelmTag(text: claudeShort(c), systemImage: "sparkle") }
                if let sys = system { HelmTag(text: "Up " + Fmt.duration(sys.uptime), systemImage: "clock") }
            }
        }
    }

    @ViewBuilder private func offlineDetails(_ s: PCStatus) -> some View {
        Text("The PC can't be reached. It may be asleep, off, or not connected to the server.")
            .font(HelmFont.subhead)
            .foregroundStyle(HelmColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        if let e = s.error, !e.isEmpty {
            Text(e)
                .font(HelmFont.mono(.caption2))
                .foregroundStyle(HelmColor.muted)
                .lineLimit(3)
        }
        Button { Haptics.tap(); Task { await refreshAll() } } label: {
            Label("Check again", systemImage: "arrow.clockwise")
        }
        .buttonStyle(HelmSecondaryButtonStyle())
        .disabled(checking)
    }

    /// "2.1.329 (Claude Code)" -> "Claude 2.1.329"
    private func claudeShort(_ v: String) -> String {
        let first = v.split(separator: " ").first.map(String.init) ?? v
        return "Claude " + first
    }

    private var newSessionButton: some View {
        Button {
            Haptics.tap()
            showNew = true
        } label: {
            Label("New Claude session on PC", systemImage: "plus.bubble")
        }
        .buttonStyle(HelmPrimaryButtonStyle())
    }

    // MARK: System

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "System", trailing: system.map { "\($0.os) \($0.version)".trimmingCharacters(in: .whitespaces) })
            Group {
                if let sys = system {
                    VStack(alignment: .leading, spacing: HelmSpace.lg) {
                        gauges(sys)
                        facts(sys)
                        ForEach(sys.disks) { d in diskMeter(d) }
                        ForEach(sys.gpus) { g in gpuRow(g) }
                    }
                } else if error != nil {
                    Text("System details aren't available right now.")
                        .font(HelmFont.subhead).foregroundStyle(HelmColor.textSecondary)
                } else {
                    VStack(alignment: .leading, spacing: HelmSpace.md) {
                        HStack {
                            ForEach(0..<2, id: \.self) { _ in
                                SkeletonBlock(width: 58, height: 58, radius: 29).frame(maxWidth: .infinity)
                            }
                        }
                        SkeletonBlock(height: 10)
                        SkeletonBlock(width: 200, height: 10)
                    }
                }
            }
            .padding(HelmSpace.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .helmCard()
        }
    }

    private func gauges(_ sys: PCSystem) -> some View {
        HStack {
            RingGauge(label: "CPU", value: sys.cpuPct)
            RingGauge(label: "Memory", value: sys.memPct)
            if let b = sys.batteryPct {
                RingGauge(label: (sys.onAC ?? false) ? "Charging" : "Battery", value: b, tint: batteryTint(b))
            }
        }
    }

    private func batteryTint(_ pct: Double) -> Color {
        if pct < 20 { return HelmColor.danger }
        return pct < 40 ? HelmColor.warning : HelmColor.textSecondary
    }

    private func facts(_ sys: PCSystem) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.xs) {
            if !sys.cpu.isEmpty {
                Text(sys.cores > 0 ? "\(sys.cpu) · \(sys.cores) cores" : sys.cpu)
                    .foregroundStyle(HelmColor.textSecondary)
                    .lineLimit(2)
            }
            Text(String(format: "%.1f of %.1f GB memory used", sys.memUsedMB / 1024, sys.memTotalMB / 1024))
            if !sys.user.isEmpty { Text("Signed in as \(sys.user)") }
        }
        .font(HelmFont.caption)
        .monospacedDigit()
        .foregroundStyle(HelmColor.muted)
    }

    private func diskMeter(_ d: PCSystem.Disk) -> some View {
        Meter(label: d.label.isEmpty ? d.mount : "\(d.mount) \(d.label)",
              value: d.totalGB - d.freeGB, limit: max(d.totalGB, 0.001),
              text: String(format: "%.0f%% · %@ free", d.usedPct, gb(d.freeGB)),
              tint: levelTint(d.usedPct))
    }

    private func gpuRow(_ g: PCSystem.GPU) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.xxs) {
            Text(g.name).foregroundStyle(HelmColor.textPrimary).lineLimit(1)
            Text(gpuDetail(g)).monospacedDigit().foregroundStyle(HelmColor.muted).lineLimit(1)
        }
        .font(HelmFont.caption)
        .accessibilityElement(children: .combine)
    }

    private func gpuDetail(_ g: PCSystem.GPU) -> String {
        var parts: [String] = []
        if let u = g.util { parts.append(String(format: "%.0f%%", u)) }
        if let used = g.memUsedMB, let total = g.memTotalMB, total > 0 {
            parts.append(String(format: "%.1f/%.0f GB", used / 1024, total / 1024))
        }
        if let t = g.tempC { parts.append(String(format: "%.0f°C", t)) }
        return parts.joined(separator: " · ")
    }

    private func gb(_ v: Double) -> String { v >= 1000 ? String(format: "%.1f TB", v / 1000) : String(format: "%.0f GB", v) }

    // MARK: Tools

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "Tools")
            VStack(spacing: 0) {
                MachineToolRow("PowerShell", "terminal") { ShellConsoleView(pc: true, home: status?.home) }
                MachineToolRow("Processes", "cpu") { PCProcessesView() }
                MachineToolRow("Files", "folder", last: true) { PCFileBrowserView() }
            }
            .helmCard()
        }
        .disabled(!online)
    }

    // MARK: Power

    enum PowerAction: String, Identifiable {
        case restart, shutdown, sleep, cancel
        var id: String { rawValue }

        var title: String {
            switch self {
            case .restart: return "Restart"
            case .shutdown: return "Shut down"
            case .sleep: return "Sleep"
            case .cancel: return "Cancel shutdown"
            }
        }

        var icon: String {
            switch self {
            case .restart: return "arrow.clockwise.circle"
            case .shutdown: return "power"
            case .sleep: return "moon"
            case .cancel: return "xmark.circle"
            }
        }

        var warning: String {
            switch self {
            case .restart: return "Restarts in 15 s. Unsaved work on the PC is lost; Cancel shutdown aborts it."
            case .shutdown: return "Shuts down in 15 s. Helm can't turn it back on; Cancel shutdown aborts it."
            case .sleep: return "The PC goes offline until something wakes it."
            case .cancel: return "The PC stays on."
            }
        }
    }

    private var powerSection: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "Power")
            HStack(spacing: HelmSpace.sm) {
                ForEach([PowerAction.restart, .shutdown, .sleep]) { a in
                    Button { ask(a) } label: { powerLabel(a) }
                        .buttonStyle(HelmSecondaryButtonStyle(tint: a == .sleep ? HelmColor.textPrimary : HelmColor.danger))
                }
            }
            Button { Task { await power(.cancel) } } label: { powerLabel(.cancel) }
                .buttonStyle(HelmSecondaryButtonStyle())
        }
        .disabled(powerRunning != nil)
    }

    private func ask(_ a: PowerAction) {
        pending = HelmConfirm(title: "\(a.title) the PC?", message: a.warning, button: a.title) { await power(a) }
    }

    private func powerLabel(_ a: PowerAction) -> some View {
        HStack(spacing: 6) {
            if powerRunning == a {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: a.icon)
            }
            Text(a.title).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    private func power(_ a: PowerAction) async {
        powerRunning = a
        powerResult = nil
        defer { powerRunning = nil }
        do {
            let r = try await store.api.pcPower(a.rawValue)
            powerResult = r
            if r.ok { Haptics.send() } else { Haptics.warning() }
            if !r.ok || !r.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { showPowerOutput = true }
            if a == .sleep {
                status = PCStatus(offline: "The PC was put to sleep.")
                system = nil
            }
        } catch {
            if error.isPCOffline {
                status = PCStatus(offline: "The PC is offline.")
            }
            HelmToast.error("\(a.title) failed: \(APIClient.describe(error))")
        }
    }

    // MARK: Loading

    private func refreshAll() async {
        await loadStatus()
        if online { await loadSystem() }
    }

    private func loadStatus() async {
        guard store.config.isConfigured, !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let s = try await store.api.pcStatus()
            withHelmAnimation(HelmMotion.gentle) { status = s }
            error = nil
            if !s.online { system = nil }
        } catch {
            guard !Task.isCancelled else { return }
            if error.isPCOffline {
                withHelmAnimation(HelmMotion.gentle) { status = PCStatus(offline: APIClient.describe(error)) }
                system = nil
                self.error = nil
            } else {
                self.error = APIClient.describe(error)
            }
        }
    }

    private func loadSystem() async {
        guard store.config.isConfigured else { return }
        do {
            let s = try await store.api.pcSystem()
            withHelmAnimation(HelmMotion.gentle) { system = s }
        } catch {
            guard !Task.isCancelled else { return }
            if error.isPCOffline {
                withHelmAnimation(HelmMotion.gentle) { status = PCStatus(offline: APIClient.describe(error)) }
                system = nil
            } else {
                self.error = APIClient.describe(error)
            }
        }
    }
}
