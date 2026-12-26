import SwiftUI

/// Windows PC process list (GET /pc/procs) with sort, search and kill.
/// Each call crosses the tunnel (~2-5 s), so it refreshes every 20 s, not live.
struct PCProcessesView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    @State private var procs: [PCProcess] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var reloadPending = false
    @State private var offline = false
    @State private var error: String?
    @State private var query = ""
    @State private var sort = "cpu"
    @State private var pending: HelmConfirm?
    @State private var killing: Int?

    private static let sorts = [
        HelmSegmented<String>.Option(value: "cpu", label: "CPU"),
        HelmSegmented<String>.Option(value: "mem", label: "Memory"),
        HelmSegmented<String>.Option(value: "time", label: "Started"),
    ]

    var body: some View {
        List {
            Section {
                HelmSegmented(options: Self.sorts, selection: $sort)
                    .controlPlainRow()
                    .accessibilityIdentifier("pc-processes-sort")
                if let error, loaded, !offline {
                    HelmErrorCard(message: error, retry: { await load() })
                        .padding(.top, HelmSpace.md)
                        .controlPlainRow()
                }
            }
            if offline {
                HelmLoadFailed(title: "The PC is offline", message: "Processes come back when it does.") { await load() }
                    .controlPlainRow()
            } else if loaded {
                processSection
            } else if let error {
                HelmLoadFailed(title: "Couldn't load processes", message: error) { await load() }
                    .controlPlainRow()
            } else {
                ControlSkeletonRows(count: 8)
            }
        }
        .helmScreen()
        .navigationTitle("PC processes")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Filter by process name")
        .onSubmit(of: .search) { Task { await load() } }
        .onChange(of: query) { _, q in if q.isEmpty { Task { await load() } } }
        .onChange(of: sort) { _, _ in Task { await load() } }
        .refreshable { await load() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await load()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if Task.isCancelled { break }
                await load()
            }
        }
        .helmConfirm($pending)
    }

    private var processSection: some View {
        Section {
            if procs.isEmpty {
                HelmEmptyState(title: "No processes",
                               message: query.isEmpty ? "Nothing came back." : "Nothing matches \u{201C}\(query)\u{201D}.",
                               showMark: false, systemImage: "cpu")
                    .frame(maxWidth: .infinity)
                    .controlPlainRow()
            }
            ForEach(procs) { p in
                Button { askKill(p) } label: { row(p) }
                    .buttonStyle(.pressable)
                    .accessibilityHint("Asks before killing it")
                    .helmRow()
                    .swipeActions(edge: .trailing) {
                        Button { askKill(p) } label: { Label("Kill", systemImage: "xmark.octagon") }
                            .tint(HelmColor.danger)
                    }
            }
        } header: {
            HStack(spacing: HelmSpace.sm) {
                HelmSectionHeader(title: "Processes", trailing: "\(procs.count) · every 20 s")
                if loading { ProgressView().controlSize(.mini) }
            }
        }
    }

    private func row(_ p: PCProcess) -> some View {
        HStack(spacing: HelmSpace.md) {
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(p.name)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                Text(p.title.isEmpty ? "pid \(String(p.pid))" : "pid \(String(p.pid)) · \(p.title)")
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
            }
            .lineLimit(1)
            Spacer(minLength: HelmSpace.sm)
            if killing == p.pid {
                ProgressView().controlSize(.small)
            } else {
                usage(p)
            }
        }
        .monospacedDigit()
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func usage(_ p: PCProcess) -> some View {
        VStack(alignment: .trailing, spacing: HelmSpace.xxs) {
            Text(Fmt.duration(Int(p.cpuSeconds)) + " cpu")
                .font(HelmFont.subhead)
                .foregroundStyle(sort == "cpu" ? HelmColor.textPrimary : HelmColor.muted)
            Text(Fmt.bytes(p.rssMB * 1_000_000))
                .font(HelmFont.caption)
                .foregroundStyle(sort == "mem" ? HelmColor.textPrimary : HelmColor.muted)
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func askKill(_ p: PCProcess) {
        pending = HelmConfirm(title: "Kill \(p.name) (\(p.pid))?",
                              message: "Stop-Process -Force on the PC. Unsaved work in it is lost.",
                              button: "Kill process") { await kill(p) }
    }

    private func load() async {
        guard store.config.isConfigured else { return }
        // A sort or search change while a load is in flight is re-run once that load finishes.
        if loading { reloadPending = true; return }
        loading = true
        defer {
            loading = false
            if reloadPending { reloadPending = false; Task { await load() } }
        }
        do {
            let q = query.trimmingCharacters(in: .whitespaces)
            let list = try await store.api.pcProcs(sort: sort, limit: 80, query: q)
            withHelmAnimation(HelmMotion.gentle) { procs = list }
            loaded = true
            offline = false
            error = nil
        } catch is CancellationError {
        } catch {
            if error.isPCOffline {
                offline = true
                procs = []
            } else {
                offline = false
                self.error = APIClient.describe(error)
            }
        }
    }

    private func kill(_ p: PCProcess) async {
        if p.pid <= 4 {
            HelmToast.error("System processes (pid \(p.pid)) can't be killed.")
            return
        }
        killing = p.pid
        defer { killing = nil }
        do {
            if let refused = try await store.api.pcKill(pid: p.pid) {
                HelmToast.error("\(p.name): \(refused)")
            } else {
                HelmToast.success("Killed \(p.name) (\(p.pid))")
                withHelmAnimation(HelmMotion.gentle) { procs.removeAll { $0.pid == p.pid } }
            }
        } catch {
            HelmToast.error(error.isPCOffline ? "The PC is offline." : APIClient.describe(error))
        }
    }
}
