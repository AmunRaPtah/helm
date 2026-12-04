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
    @State private var toast: String?
    @State private var query = ""
    @State private var sort = "cpu"
    @State private var target: PCProcess?
    @State private var killing: Int?

    var body: some View {
        List {
            Section {
                Picker("Sort", selection: $sort) {
                    Text("CPU").tag("cpu")
                    Text("Memory").tag("mem")
                    Text("Started").tag("time")
                }
                .pickerStyle(.segmented)
                .helmRow()
                if offline {
                    Label("The PC is offline. Processes come back when it does.", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                        .font(.footnote).foregroundStyle(HelmColor.amber).helmRow()
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(HelmColor.amber).helmRow()
                }
                if let toast {
                    Label(toast, systemImage: "checkmark.circle")
                        .font(.footnote).foregroundStyle(HelmColor.lime).helmRow()
                }
            }

            Section {
                if !loaded && !offline {
                    ForEach(0..<8, id: \.self) { _ in SkeletonRow().helmRow() }
                }
                if loaded && procs.isEmpty && error == nil && !offline {
                    HelmEmptyState(title: "No processes", message: query.isEmpty ? "Nothing came back." : "Nothing matches \u{201C}\(query)\u{201D}.",
                                   systemImage: "cpu")
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
                ForEach(procs) { p in
                    Button { target = p } label: { row(p) }
                        .buttonStyle(.plain)
                        .helmRow()
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { target = p } label: {
                                Label("Kill", systemImage: "xmark.octagon")
                            }
                        }
                }
            } header: {
                HStack(spacing: 6) {
                    HelmSectionHeader(title: "Processes", trailing: loaded ? "\(procs.count) · every 20 s" : nil)
                    if loading { ProgressView().controlSize(.mini) }
                }
            }
        }
        .helmScreen()
        .tint(HelmColor.lime)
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
        .confirmationDialog(target.map { "Kill \($0.name) (\($0.pid))?" } ?? "",
                            isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
                            titleVisibility: .visible) {
            Button("Kill process", role: .destructive) {
                if let p = target { Task { await kill(p) } }
            }
        } message: {
            Text("Stop-Process -Force on the PC. Unsaved work in it is lost.")
        }
    }

    private func row(_ p: PCProcess) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HelmSpace.md) {
            VStack(alignment: .leading, spacing: 3) {
                Text(p.name)
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(1)
                Text(p.title.isEmpty ? "pid \(p.pid)" : "pid \(p.pid) · \(p.title)")
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(HelmColor.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: HelmSpace.sm)
            if killing == p.pid {
                ProgressView().controlSize(.small)
            } else {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(Fmt.duration(Int(p.cpuSeconds)) + " cpu")
                        .font(HelmFont.mono(.caption, weight: .medium))
                        .foregroundStyle(sort == "cpu" ? HelmColor.lime : HelmColor.textSecondary)
                    Text(Fmt.bytes(p.rssMB * 1_000_000))
                        .font(HelmFont.mono(.caption2))
                        .foregroundStyle(sort == "mem" ? HelmColor.lime : HelmColor.textTertiary)
                }
                .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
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
            withAnimation(HelmMotion.gentle) { procs = list }
            loaded = true
            offline = false
            error = nil
        } catch is CancellationError {
        } catch {
            if error.isPCOffline {
                offline = true
                procs = []
            } else {
                self.error = APIClient.describe(error)
            }
            loaded = true
        }
    }

    private func kill(_ p: PCProcess) async {
        target = nil
        if p.pid <= 4 {
            error = "System processes (pid \(p.pid)) can't be killed."
            Haptics.warning()
            return
        }
        killing = p.pid
        defer { killing = nil }
        do {
            if let refused = try await store.api.pcKill(pid: p.pid) {
                error = "\(p.name): \(refused)"
                Haptics.warning()
            } else {
                Haptics.tap()
                toast = "Killed \(p.name) (\(p.pid))"
                withAnimation(HelmMotion.gentle) { procs.removeAll { $0.pid == p.pid } }
                Task {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    toast = nil
                }
            }
        } catch {
            self.error = error.isPCOffline ? "The PC is offline." : APIClient.describe(error)
            Haptics.warning()
        }
    }
}
