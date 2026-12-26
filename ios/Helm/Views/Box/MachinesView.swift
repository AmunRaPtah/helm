import SwiftUI
import UIKit

/// What the Box tab can push.
enum MachineRoute: String, Hashable, Identifiable {
    case box, pc, boxShell, pcShell
    var id: String { rawValue }
}

/// The Box tab: one card per machine. A tap opens the machine's page, a long press
/// offers the terminal, the ssh command and (PC only) a restart.
struct MachinesView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    private var router: HelmRouter { .shared }

    @State private var route: MachineRoute?
    @State private var overview: BoxOverview?
    @State private var boxError: String?
    @State private var status: PCStatus?
    @State private var system: PCSystem?
    @State private var pcError: String?
    @State private var pending: HelmConfirm?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: HelmSpace.section) {
                    boxCard.fadeSlideIn()
                    pcCard.fadeSlideIn(delay: 0.05)
                }
                .padding(.horizontal, HelmSpace.lg)
                .padding(.vertical, HelmSpace.sm)
            }
            .helmScreen()
            .helmTabRoot(HelmTab.box)
            .navigationTitle("Box")
            .navigationBarTitleDisplayMode(.large)
            .refreshable { await refresh() }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await poll()
            }
            .navigationDestination(item: $route) { destination($0).helmPushed() }
            .onChange(of: router.machineRequest, initial: true) { _, request in
                guard let request else { return }
                route = request
                router.machineRequest = nil
            }
            .helmConfirm($pending)
        }
    }

    @ViewBuilder private func destination(_ route: MachineRoute) -> some View {
        switch route {
        case .box: BoxView(overview: overview)
        case .pc: PCView(status: status, system: system)
        case .boxShell: ShellConsoleView()
        case .pcShell: ShellConsoleView(pc: true, home: status?.home)
        }
    }

    // MARK: Cards

    private var boxCard: some View {
        MachineCard(name: overview?.system.hostname ?? "Server",
                    host: boxHost ?? "",
                    icon: "server.rack",
                    state: boxState,
                    note: boxNote,
                    readings: boxReadings) { route = .box }
            .contextMenu {
                Button { route = .boxShell } label: { Label("Open terminal", systemImage: "terminal") }
                if let boxHost {
                    Button { copy("ssh root@\(boxHost)", "Copied the ssh command") } label: {
                        Label("Copy SSH command", systemImage: "doc.on.doc")
                    }
                }
            }
            .accessibilityIdentifier("machine-box")
    }

    private var pcCard: some View {
        MachineCard(name: system?.hostname ?? "PC",
                    host: status?.host ?? "pc",
                    icon: "desktopcomputer",
                    state: pcState,
                    note: pcNote,
                    readings: pcReadings) { route = .pc }
            .contextMenu {
                Button { route = .pcShell } label: { Label("Open terminal", systemImage: "terminal") }
                    .disabled(pcState == .offline)
                // The PC is only reachable through the server, under this ssh name.
                Button { copy("ssh \(status?.host ?? "pc")", "Copied. Run it on the server.") } label: {
                    Label("Copy SSH command", systemImage: "doc.on.doc")
                }
                Button(role: .destructive) { askRestart() } label: { Label("Restart", systemImage: "arrow.clockwise") }
                    .disabled(pcState == .offline)
            }
            .accessibilityIdentifier("machine-pc")
    }

    private var boxHost: String? { store.config.baseURL?.host }

    private var boxState: MachineCard.Status {
        if boxError != nil { return .offline }
        guard let overview else { return .checking }
        return overview.alerts.isEmpty ? .online : .degraded
    }

    private var boxNote: String? {
        if let boxError { return boxError }
        guard let alerts = overview?.alerts, let first = alerts.first else { return nil }
        return alerts.count == 1 ? first.title : "\(first.title), and \(alerts.count - 1) more"
    }

    private var boxReadings: [MachineCard.Reading]? {
        guard let o = overview else { return nil }
        return [.init(label: "CPU", percent: o.latest?.cpu ?? 0),
                .init(label: "Memory", percent: o.latest?.mem ?? Double(o.system.memUsedPct)),
                .init(label: "Disk", percent: Double(o.system.diskUsedPct ?? 0))]
    }

    private var pcState: MachineCard.Status {
        if let status { return !status.online ? .offline : (pcError == nil ? .online : .degraded) }
        return pcError == nil ? .checking : .offline
    }

    private var pcNote: String? {
        if let status, !status.online { return "Asleep, off, or not connected to the server" }
        return pcError
    }

    private var pcReadings: [MachineCard.Reading]? {
        guard let s = system else { return nil }
        let disk = s.disks.first
        return [.init(label: "CPU", percent: s.cpuPct), .init(label: "Memory", percent: s.memPct),
                .init(label: "Disk", percent: disk?.usedPct ?? 0)]
    }

    // MARK: Actions

    private func copy(_ text: String, _ message: String) {
        UIPasteboard.general.string = text
        HelmToast.success(message)
    }

    private func askRestart() {
        pending = HelmConfirm(title: "Restart the PC?",
                              message: "It restarts in 15 s and unsaved work is lost. You can cancel on the PC's page.",
                              button: "Restart") {
            do {
                let r = try await store.api.pcPower("restart")
                if r.ok { HelmToast.success("The PC restarts in 15 s") } else { HelmToast.error("Restart failed: \(r.output)") }
            } catch {
                HelmToast.error("Restart failed: \(APIClient.describe(error))")
            }
        }
    }

    // MARK: Loading

    /// The PC is slow to answer, so the two machines never wait for each other.
    private func poll() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await pollBox() }
            group.addTask { await pollPC() }
        }
    }

    private func pollBox() async {
        while !Task.isCancelled {
            await loadBox()
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
    }

    private func pollPC() async {
        var round = 0
        while !Task.isCancelled {
            await loadPC(withSystem: round % 3 == 0 || system == nil)
            round += 1
            try? await Task.sleep(nanoseconds: 20_000_000_000)
        }
    }

    private func refresh() async {
        async let a: Void = loadBox()
        async let b: Void = loadPC(withSystem: true)
        _ = await (a, b)
    }

    private func loadBox() async {
        guard store.config.isConfigured else { return }
        do {
            let o = try await store.api.boxOverview()
            withHelmAnimation(HelmMotion.gentle) { overview = o; boxError = nil }
        } catch {
            guard !Task.isCancelled else { return }
            withHelmAnimation(HelmMotion.gentle) { boxError = APIClient.describe(error) }
        }
    }

    private func loadPC(withSystem: Bool) async {
        guard store.config.isConfigured else { return }
        do {
            let s = try await store.api.pcStatus()
            withHelmAnimation(HelmMotion.gentle) {
                status = s
                pcError = nil
                if !s.online { system = nil }
            }
            guard s.online, withSystem else { return }
            let details = try await store.api.pcSystem()
            withHelmAnimation(HelmMotion.gentle) { system = details }
        } catch {
            guard !Task.isCancelled else { return }
            withHelmAnimation(HelmMotion.gentle) {
                if error.isPCOffline {
                    status = PCStatus(offline: APIClient.describe(error))
                    system = nil
                    pcError = nil
                } else {
                    pcError = APIClient.describe(error)
                }
            }
        }
    }
}

// MARK: - Card

/// Name, address, status and three live bars.
struct MachineCard: View {
    enum Status {
        case checking, online, degraded, offline

        var label: String {
            switch self {
            case .checking: return "Checking"
            case .online: return "Online"
            case .degraded: return "Needs attention"
            case .offline: return "Offline"
            }
        }

        var tint: Color {
            switch self {
            case .checking: return HelmColor.muted
            case .online: return HelmColor.success
            case .degraded: return HelmColor.warning
            case .offline: return HelmColor.danger
            }
        }
    }

    struct Reading: Identifiable {
        let label: String
        let percent: Double
        var id: String { label }
    }

    let name: String
    let host: String
    let icon: String
    let state: Status
    let note: String?
    /// nil while nothing has been measured.
    let readings: [Reading]?
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(alignment: .leading, spacing: HelmSpace.lg) {
                header
                if let note {
                    Text(note)
                        .font(HelmFont.subhead)
                        .foregroundStyle(HelmColor.textSecondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
                if state != .offline { bars }
            }
            .padding(HelmSpace.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .helmCard()
            .contentShape(RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous))
        }
        .buttonStyle(.pressable)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: HelmSpace.md) {
            HelmIconTile(systemImage: icon)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(name)
                    .font(HelmFont.headline)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(1)
                if !host.isEmpty {
                    Text(host)
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: HelmSpace.sm)
            HStack(spacing: 6) {
                Circle().fill(state.tint).frame(width: 8, height: 8)
                Text(state.label)
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.textSecondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
        }
    }

    private var bars: some View {
        HStack(spacing: HelmSpace.lg) {
            if let readings {
                ForEach(readings) { bar($0) }
            } else {
                ForEach(0..<3, id: \.self) { _ in SkeletonBlock(height: 24) }
            }
        }
    }

    private func bar(_ r: Reading) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: HelmSpace.xs) {
                Text(r.label).foregroundStyle(HelmColor.muted)
                Spacer(minLength: 0)
                Text("\(Int(r.percent.rounded()))%").monospacedDigit().foregroundStyle(HelmColor.textPrimary)
            }
            .font(HelmFont.caption)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            HelmBar(value: r.percent / 100, tint: levelTint(r.percent))
        }
    }
}
