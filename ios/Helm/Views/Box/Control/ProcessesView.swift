import SwiftUI

/// Live process table (top-style) with search, sort and signals.
struct ProcessesView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    @State private var procs: [BoxProcess] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var query = ""
    @State private var sort = "cpu"
    @State private var paused = false
    @State private var target: BoxProcess?
    @State private var pending: HelmConfirm?

    private static let sorts = [
        HelmSegmented<String>.Option(value: "cpu", label: "CPU"),
        HelmSegmented<String>.Option(value: "mem", label: "Memory"),
        HelmSegmented<String>.Option(value: "time", label: "Age"),
    ]

    var body: some View {
        content
            .helmScreen()
            .navigationTitle("Processes")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Command or args")
            .onSubmit(of: .search) { Task { await load() } }
            .onChange(of: query) { _, q in if q.isEmpty { Task { await load() } } }
            .onChange(of: sort) { _, _ in Task { await load() } }
            .refreshable { await load() }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { pauseButton } }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    if !paused { await load() }
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                }
            }
            .sheet(item: $target) { p in
                ProcessSheet(process: p) { sig in
                    target = nil
                    Task { await signal(p, sig) }
                }
            }
            .helmConfirm($pending)
    }

    private var content: some View {
        List {
            Section {
                HelmSegmented(options: Self.sorts, selection: $sort)
                    .controlPlainRow()
                    .accessibilityIdentifier("processes-sort")
                if let error, loaded {
                    HelmErrorCard(message: error, retry: { await load() })
                        .padding(.top, HelmSpace.md)
                        .controlPlainRow()
                }
            }
            if loaded { processSection } else { firstLoad }
        }
    }

    @ViewBuilder private var firstLoad: some View {
        if let error {
            HelmLoadFailed(title: "Couldn't load processes", message: error) { await load() }
                .controlPlainRow()
        } else {
            ControlSkeletonRows(count: 8)
        }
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
                Button { target = p } label: { row(p) }
                    .buttonStyle(.pressable)
                    .helmRow()
                    .swipeActions(edge: .trailing) { swipeButtons(p) }
            }
        } header: {
            HelmSectionHeader(title: "Processes", trailing: paused ? "Paused" : "Live · \(procs.count)")
        }
    }

    @ViewBuilder private func swipeButtons(_ p: BoxProcess) -> some View {
        Button { ask(p, "KILL") } label: { Label("Kill", systemImage: "xmark.octagon") }
            .tint(HelmColor.danger)
        Button { ask(p, "TERM") } label: { Label("Term", systemImage: "stop.circle") }
            .tint(HelmColor.raised)
    }

    private var pauseButton: some View {
        Button { paused.toggle(); Haptics.tap() } label: {
            Image(systemName: paused ? "play.fill" : "pause.fill")
                .foregroundStyle(HelmColor.textSecondary)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(paused ? "Resume live updates" : "Pause live updates")
        .accessibilityIdentifier("processes-pause")
    }

    private func row(_ p: BoxProcess) -> some View {
        HStack(alignment: .center, spacing: HelmSpace.md) {
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                HStack(spacing: HelmSpace.xs) {
                    Text(p.comm)
                        .font(HelmFont.body)
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(1)
                    Text(String(p.pid))
                        .font(HelmFont.caption).monospacedDigit().foregroundStyle(HelmColor.muted)
                    if p.stat.hasPrefix("D") { HelmTag(text: "D-state", tint: HelmColor.danger) }
                    if p.stat.hasPrefix("Z") { HelmTag(text: "Zombie", tint: HelmColor.warning) }
                }
                Text(p.args)
                    .font(HelmFont.mono(.caption))
                    .foregroundStyle(HelmColor.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: HelmSpace.xs)
            usage(p)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func usage(_ p: BoxProcess) -> some View {
        VStack(alignment: .trailing, spacing: HelmSpace.xxs) {
            Text(String(format: "%.0f%%", p.cpu))
                .font(HelmFont.subhead)
                .foregroundStyle(p.cpu >= 90 ? HelmColor.warning : HelmColor.textPrimary)
            Text(p.rssMB >= 1024 ? String(format: "%.1f GB", p.rssMB / 1024) : String(format: "%.0f MB", p.rssMB))
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }

    private func ask(_ p: BoxProcess, _ sig: String) {
        pending = signalConfirm(p, sig) { await signal(p, sig) }
    }

    private func load() async {
        guard store.config.isConfigured else { return }
        do {
            let p = try await store.api.boxProcs(sort: sort, limit: 80, query: query)
            withHelmAnimation(HelmMotion.snappy) { procs = p }
            loaded = true
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
    }

    private func signal(_ p: BoxProcess, _ sig: String) async {
        Haptics.tap()
        do {
            let v = try await store.api.boxSignal(pid: p.pid, signal: sig)
            if v["ok"]?.bool == true {
                HelmToast.success("Sent SIG\(sig) to \(p.comm) (\(p.pid))")
            } else {
                HelmToast.error(v["error"]?.string ?? "Couldn't signal \(p.comm)")
            }
        } catch {
            HelmToast.error(APIClient.describe(error))
        }
        await load()
    }
}

private func signalConfirm(_ p: BoxProcess, _ sig: String,
                           run: @escaping @MainActor () async -> Void) -> HelmConfirm {
    let message: String?
    switch sig {
    case "KILL": message = "It stops immediately without cleanup. Unsaved work in it is lost."
    case "TERM": message = "Asks it to shut down cleanly."
    case "STOP": message = "It freezes until you send Continue."
    default: message = nil
    }
    return HelmConfirm(title: "Send SIG\(sig) to \(p.comm) (\(p.pid))?", message: message,
                       button: "Send SIG\(sig)", action: run)
}

private struct ProcessSheet: View {
    let process: BoxProcess
    let onSignal: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pending: HelmConfirm?

    var body: some View {
        NavigationStack {
            List {
                factsSection
                Section {
                    Text(process.args)
                        .font(HelmFont.mono(.caption))
                        .foregroundStyle(HelmColor.textPrimary)
                        .textSelection(.enabled)
                        .helmRow()
                } header: { HelmSectionHeader(title: "Command") }
                signalSection
            }
            .helmScreen()
            .navigationTitle(process.comm)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .helmConfirm($pending)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var factsSection: some View {
        Section {
            ControlFactRow(label: "PID", value: "\(process.pid)")
            ControlFactRow(label: "Parent", value: "\(process.ppid)")
            ControlFactRow(label: "User", value: process.user)
            ControlFactRow(label: "CPU", value: String(format: "%.1f%%", process.cpu))
            ControlFactRow(label: "Memory", value: String(format: "%.1f%% · %.0f MB", process.mem, process.rssMB))
            ControlFactRow(label: "Running", value: Fmt.duration(process.elapsed))
            ControlFactRow(label: "State", value: process.stat)
        }
    }

    private var signalSection: some View {
        Section {
            signalRow("Terminate", "TERM", "stop.circle")
            signalRow("Kill", "KILL", "xmark.octagon", tint: HelmColor.danger)
            signalRow("Hang up (reload)", "HUP", "arrow.triangle.2.circlepath")
            signalRow("Interrupt", "INT", "hand.raised")
            if process.stat.hasPrefix("T") {
                signalRow("Continue", "CONT", "play.fill")
            } else {
                signalRow("Suspend", "STOP", "pause.fill")
            }
        } header: { HelmSectionHeader(title: "Send signal") }
    }

    private func signalRow(_ title: String, _ sig: String, _ icon: String,
                           tint: Color = HelmColor.textPrimary) -> some View {
        Button {
            pending = signalConfirm(process, sig) { onSignal(sig) }
        } label: {
            HStack {
                Label(title, systemImage: icon).font(HelmFont.body).foregroundStyle(tint)
                Spacer()
                Text("SIG\(sig)").font(HelmFont.mono(.caption)).foregroundStyle(HelmColor.muted)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("signal-\(sig)")
        .helmRow()
    }
}
