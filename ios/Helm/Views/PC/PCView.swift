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

    @State private var confirmPower: PowerAction?
    @State private var powerRunning: PowerAction?
    @State private var powerResult: ShellResult?
    @State private var showPowerOutput = false

    @State private var showNew = false
    @State private var chatId: String?

    private var online: Bool { status?.online ?? false }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HelmSpace.xl) {
                    MachinePicker()
                    if let error, online { errorBanner(error) }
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
            .helmTabRoot(HelmTab.box)
            .navigationTitle("PC")
            .navigationBarTitleDisplayMode(.large)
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
            }
            .sheet(isPresented: $showNew) {
                NewSessionSheet(initialHarness: "pc") { session in
                    showNew = false
                    chatId = session.id
                }
            }
            .sheet(isPresented: $showPowerOutput) {
                CommandOutputSheet(title: "Power",
                                   result: powerResult, running: powerRunning != nil)
            }
            .confirmationDialog(confirmPower.map { "\($0.title) the PC?" } ?? "",
                                isPresented: Binding(get: { confirmPower != nil }, set: { if !$0 { confirmPower = nil } }),
                                titleVisibility: .visible, presenting: confirmPower) { a in
                Button(a.title, role: .destructive) { Task { await power(a) } }
            } message: { a in
                Text(a.warning)
            }
        }
    }

    // MARK: Status

    @ViewBuilder private var statusCard: some View {
        if let s = status {
            VStack(alignment: .leading, spacing: HelmSpace.md) {
                HStack(spacing: HelmSpace.sm) {
                    PulseDot(color: s.online ? HelmColor.lime : HelmColor.danger, size: 8, isActive: s.online)
                    Text(system?.hostname ?? s.host)
                        .font(HelmFont.headline)
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    if checking {
                        ProgressView().controlSize(.small)
                    } else {
                        StatusChip(text: s.online ? "online" : "offline", tint: s.online ? HelmColor.lime : HelmColor.danger)
                    }
                }
                if s.online {
                    HStack(spacing: HelmSpace.sm) {
                        if let ms = s.latencyMs {
                            MonoTag(text: "\(ms) ms", systemImage: "bolt.horizontal", tint: ms > 400 ? HelmColor.warning : HelmColor.textSecondary)
                        }
                        if let c = s.claude, !c.isEmpty {
                            MonoTag(text: claudeShort(c), systemImage: "sparkle", tint: HarnessStyle.of("pc").color)
                        }
                        if let sys = system {
                            MonoTag(text: "up " + Fmt.duration(sys.uptime), systemImage: "clock")
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: HelmSpace.xs) {
                        Text("The PC can't be reached through the tunnel. It may be asleep, off, or its ssh link to the box is down.")
                            .font(.footnote)
                            .foregroundStyle(HelmColor.textSecondary)
                        if let e = s.error, !e.isEmpty {
                            Text(e)
                                .font(HelmFont.mono(.caption2))
                                .foregroundStyle(HelmColor.muted)
                                .lineLimit(3)
                        }
                    }
                    Button { Task { await refreshAll() } } label: {
                        Label("Check again", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(HelmSecondaryButtonStyle(tint: HelmColor.lime))
                    .disabled(checking)
                }
                if let c = s.checked {
                    Text("checked " + c.formatted(.relative(presentation: .named)))
                        .font(HelmFont.mono(.caption2))
                        .foregroundStyle(HelmColor.muted)
                }
            }
            .padding(HelmSpace.lg)
            .helmCard(stroke: s.online ? nil : HelmColor.danger.opacity(0.3))
        } else if let error {
            VStack(alignment: .leading, spacing: HelmSpace.md) {
                errorBanner(error)
                Button { Task { await refreshAll() } } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(HelmSecondaryButtonStyle(tint: HelmColor.lime))
                .disabled(checking)
            }
        } else {
            VStack(alignment: .leading, spacing: HelmSpace.md) {
                HStack(spacing: HelmSpace.sm) {
                    ProgressView().controlSize(.small)
                    Text("Reaching the PC\u{2026}")
                        .font(HelmFont.mono(.caption))
                        .foregroundStyle(HelmColor.textSecondary)
                }
                SkeletonBlock(width: 180, height: 14)
                SkeletonBlock(width: 120, height: 10)
            }
            .padding(HelmSpace.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .helmCard()
        }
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

    @ViewBuilder private var systemSection: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "System", trailing: system.map { "\($0.os) \($0.version)".trimmingCharacters(in: .whitespaces) })
            if let sys = system {
                VStack(alignment: .leading, spacing: HelmSpace.lg) {
                    HStack {
                        RingGauge(label: "CPU", value: sys.cpuPct)
                        RingGauge(label: "Memory", value: sys.memPct)
                        if let b = sys.batteryPct {
                            RingGauge(label: (sys.onAC ?? false) ? "Battery ⚡" : "Battery", value: b,
                                      tint: b < 20 ? HelmColor.danger : (b < 40 ? HelmColor.warning : HelmColor.lime))
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        if !sys.cpu.isEmpty {
                            Text(sys.cores > 0 ? "\(sys.cpu) · \(sys.cores) cores" : sys.cpu)
                                .font(HelmFont.mono(.caption2))
                                .foregroundStyle(HelmColor.textSecondary)
                                .lineLimit(1)
                        }
                        Text(String(format: "%.1f of %.1f GB memory used", sys.memUsedMB / 1024, sys.memTotalMB / 1024))
                            .font(HelmFont.mono(.caption2))
                            .foregroundStyle(HelmColor.muted)
                        if !sys.user.isEmpty {
                            Text("user \(sys.user)")
                                .font(HelmFont.mono(.caption2))
                                .foregroundStyle(HelmColor.muted)
                        }
                    }
                    if !sys.disks.isEmpty {
                        VStack(alignment: .leading, spacing: HelmSpace.md) {
                            ForEach(sys.disks) { d in
                                Meter(label: d.label.isEmpty ? d.mount : "\(d.mount) \(d.label)",
                                      value: d.totalGB - d.freeGB, limit: max(d.totalGB, 0.001),
                                      text: String(format: "%.0f%% · %@ free", d.usedPct, gb(d.freeGB)),
                                      tint: levelTint(d.usedPct))
                            }
                        }
                    }
                    ForEach(sys.gpus) { g in
                        HStack(spacing: HelmSpace.sm) {
                            Image(systemName: "rectangle.3.group")
                                .font(.system(.caption))
                                .foregroundStyle(HelmColor.textSecondary)
                            Text(g.name)
                                .font(HelmFont.mono(.caption2, weight: .medium))
                                .foregroundStyle(HelmColor.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Text(gpuDetail(g))
                                .font(HelmFont.mono(.caption2))
                                .foregroundStyle(HelmColor.muted)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(HelmSpace.lg)
                .helmCard()
            } else {
                VStack(alignment: .leading, spacing: HelmSpace.md) {
                    HStack {
                        ForEach(0..<2, id: \.self) { _ in SkeletonBlock(width: 58, height: 58, radius: 29).frame(maxWidth: .infinity) }
                    }
                    SkeletonBlock(height: 10)
                    SkeletonBlock(width: 200, height: 10)
                }
                .padding(HelmSpace.lg)
                .helmCard()
            }
        }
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
                toolRow("PowerShell", "terminal") { ShellConsoleView(pc: true, home: status?.home) }
                toolRow("Processes", "cpu") { PCProcessesView() }
                toolRow("Files", "folder", last: true) { PCFileBrowserView() }
            }
            .helmCard()
        }
        .disabled(!online)
    }

    private func toolRow<D: View>(_ title: String, _ icon: String, last: Bool = false,
                                  @ViewBuilder dest: @escaping () -> D) -> some View {
        VStack(spacing: 0) {
            NavigationLink { dest() } label: {
                HStack(spacing: HelmSpace.md) {
                    Image(systemName: icon).font(.system(.subheadline)).foregroundStyle(HelmColor.textSecondary).frame(width: 22)
                    Text(title).font(.subheadline).foregroundStyle(HelmColor.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(HelmColor.muted)
                }
                .padding(.horizontal, HelmSpace.lg)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            if !last { Divider().overlay(HelmColor.line).padding(.leading, 50) }
        }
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
            case .cancel: return ""
            }
        }
    }

    private var powerSection: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "Power")
            HStack(spacing: HelmSpace.sm) {
                ForEach([PowerAction.restart, .shutdown, .sleep]) { a in
                    Button { confirmPower = a } label: { powerLabel(a) }
                        .buttonStyle(HelmSecondaryButtonStyle(tint: a == .sleep ? HelmColor.textPrimary : HelmColor.warning))
                }
            }
            Button { Task { await power(.cancel) } } label: { powerLabel(.cancel) }
                .buttonStyle(HelmSecondaryButtonStyle(tint: HelmColor.lime))
        }
        .disabled(powerRunning != nil)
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
        confirmPower = nil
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
            } else {
                self.error = APIClient.describe(error)
            }
            Haptics.warning()
        }
    }

    private func errorBanner(_ msg: String) -> some View {
        HStack(spacing: HelmSpace.sm) {
            Image(systemName: "wifi.exclamationmark")
            Text(msg).lineLimit(2)
            Spacer()
        }
        .font(.footnote)
        .foregroundStyle(HelmColor.warning)
        .padding(HelmSpace.md)
        .helmCard(stroke: HelmColor.warning.opacity(0.3))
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
            withAnimation(HelmMotion.gentle) { status = s }
            error = nil
            if !s.online { system = nil }
        } catch is CancellationError {
        } catch {
            if error.isPCOffline {
                withAnimation(HelmMotion.gentle) { status = PCStatus(offline: APIClient.describe(error)) }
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
            withAnimation(HelmMotion.gentle) { system = s }
        } catch is CancellationError {
        } catch {
            if error.isPCOffline {
                withAnimation(HelmMotion.gentle) { status = PCStatus(offline: APIClient.describe(error)) }
                system = nil
            } else {
                self.error = APIClient.describe(error)
            }
        }
    }
}
