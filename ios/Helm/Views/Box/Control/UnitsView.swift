import SwiftUI

/// All systemd services: failed first, then the watched set, then the rest.
struct UnitsView: View {
    @Environment(AppStore.self) private var store

    enum Scope: String, CaseIterable, Identifiable {
        case watched = "Watched", failed = "Failed", active = "Active", all = "All"
        var id: String { rawValue }
    }

    var initialScope: Scope = .watched
    @State private var scope: Scope = .watched
    @State private var units: [SystemdUnit] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var query = ""
    @State private var didInit = false

    private var shown: [SystemdUnit] {
        units.filter { u in
            switch scope {
            case .watched: return u.watched || u.active == "failed"
            case .failed: return u.active == "failed"
            case .active: return u.active == "active"
            case .all: return true
            }
        }
        .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
            || $0.description.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            Section {
                HelmSegmented(options: Scope.allCases.map { s in
                    HelmSegmented<Scope>.Option(value: s, label: s == .failed ? "Failed \(failedCount)" : s.rawValue)
                }, selection: $scope)
                .controlPlainRow()
                .accessibilityIdentifier("units-scope")
                if let error, loaded {
                    HelmErrorCard(message: error, retry: { await load() })
                        .padding(.top, HelmSpace.md)
                        .controlPlainRow()
                }
            }
            if loaded { unitsSection } else { firstLoad }
        }
        .helmScreen()
        .navigationTitle("Services")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Unit or description")
        .refreshable { await load() }
        .task {
            if !didInit { scope = initialScope; didInit = true }
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    @ViewBuilder private var firstLoad: some View {
        if let error {
            HelmLoadFailed(title: "Couldn't load services", message: error) { await load() }
                .controlPlainRow()
        } else {
            ControlSkeletonRows(count: 8)
        }
    }

    private var unitsSection: some View {
        Section {
            if shown.isEmpty {
                emptyState.controlPlainRow()
            }
            ForEach(shown) { u in
                NavigationLink { UnitDetailView(unit: u).helmPushed() } label: { UnitRow(unit: u) }
                    .helmRow()
            }
        } header: {
            HelmSectionHeader(title: "Services", trailing: "\(shown.count)")
        }
    }

    private var emptyState: some View {
        let healthy = scope == .failed && query.isEmpty
        return HelmEmptyState(title: healthy ? "Nothing failed" : "No services",
                              message: healthy ? "Every service is healthy."
                                : query.isEmpty ? "Nothing matches this filter." : "Nothing matches \u{201C}\(query)\u{201D}.",
                              showMark: false, systemImage: healthy ? "checkmark.seal" : "gearshape.2")
            .frame(maxWidth: .infinity)
    }

    private var failedCount: Int { units.filter { $0.active == "failed" }.count }

    private func load() async {
        guard store.config.isConfigured else { return }
        do {
            units = try await store.api.boxUnits()
            loaded = true
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
    }
}

struct UnitRow: View {
    let unit: SystemdUnit

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            PulseDot(color: unitColor(unit.active), size: 7, isActive: unit.active == "failed" || unit.active == "activating")
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                HStack(spacing: HelmSpace.xs) {
                    Text(unit.name)
                        .font(HelmFont.body)
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(1)
                    if unit.watched {
                        Image(systemName: "star.fill")
                            .font(HelmFont.caption)
                            .foregroundStyle(HelmColor.muted)
                            .accessibilityLabel("Watched")
                    }
                }
                Text(unit.description)
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: HelmSpace.xs)
            HelmTag(text: unit.sub, tint: unitTextColor(unit.active))
        }
        .frame(minHeight: 44)
    }
}

/// Status dot: lime means it is running right now.
func unitColor(_ active: String) -> Color {
    switch active {
    case "active": return HelmColor.lime
    case "failed": return HelmColor.danger
    case "activating", "deactivating", "reloading": return HelmColor.warning
    default: return HelmColor.muted
    }
}

/// Words about the state stay neutral unless something is wrong or changing.
private func unitTextColor(_ active: String) -> Color {
    active == "active" ? HelmColor.textSecondary : unitColor(active)
}

struct UnitDetailView: View {
    @Environment(AppStore.self) private var store
    let unit: SystemdUnit
    @State private var current: SystemdUnit?
    @State private var busy: String?
    @State private var error: String?
    @State private var pending: HelmConfirm?

    private var u: SystemdUnit { current ?? unit }

    var body: some View {
        List {
            if let error {
                HelmErrorCard(message: error, retry: { await load() })
                    .controlPlainRow()
            }
            Section { stateRow.helmRow() }
            controlSection
            logsSection
        }
        .helmScreen()
        .navigationTitle(unit.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .helmConfirm($pending)
    }

    private var stateRow: some View {
        HStack(spacing: HelmSpace.md) {
            PulseDot(color: unitColor(u.active), size: 10, isActive: u.active != "inactive")
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text("\(u.active.capitalized) · \(u.sub)")
                    .font(HelmFont.headline)
                    .foregroundStyle(u.active == "failed" ? HelmColor.danger : HelmColor.textPrimary)
                Text(u.description)
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textSecondary)
            }
        }
        .padding(.vertical, HelmSpace.xs)
        .accessibilityElement(children: .combine)
    }

    private var controlSection: some View {
        Section {
            ControlButtonRow {
                ControlActionButton(title: "Restart", systemImage: "arrow.clockwise", busy: busy == "restart") {
                    ask("restart", "It is unavailable until it is back up.")
                }
                if u.active == "active" {
                    ControlActionButton(title: "Stop", systemImage: "stop.fill", tint: HelmColor.danger, busy: busy == "stop") {
                        ask("stop", "It stays down until you start it again.")
                    }
                } else {
                    ControlActionButton(title: "Start", systemImage: "play.fill", busy: busy == "start") {
                        Task { await act("start") }
                    }
                }
            }
            .disabled(busy != nil)
        } header: { HelmSectionHeader(title: "Control") }
    }

    private var logsSection: some View {
        Section {
            NavigationLink {
                LogView(title: unit.name) { try await store.api.boxUnitLogs(unit.name, lines: 400) }
                    .helmPushed()
            } label: {
                HelmNavRow(title: "Journal", systemImage: "text.alignleft", chevron: false)
            }
            .accessibilityIdentifier("unit-journal")
            .helmRow()
            NavigationLink {
                LogView(title: "\(unit.name) errors") {
                    try await store.api.boxUnitLogs(unit.name, lines: 300, priority: "err")
                }
                .helmPushed()
            } label: {
                HelmNavRow(title: "Errors only", systemImage: "exclamationmark.bubble", chevron: false)
            }
            .accessibilityIdentifier("unit-errors")
            .helmRow()
        } header: { HelmSectionHeader(title: "Logs") }
    }

    private func ask(_ action: String, _ message: String) {
        pending = HelmConfirm(title: "\(action.capitalized) \(unit.name)?", message: message,
                              button: action.capitalized) { await act(action) }
    }

    private func load() async {
        do {
            if let fresh = try await store.api.boxUnits(query: unit.name).first(where: { $0.name == unit.name }) {
                current = fresh
            }
            error = nil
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
            let v = try await store.api.boxServiceAction(unit.name, action: action)
            if v["ok"]?.bool == true {
                HelmToast.success("\(unit.name) is now \(v["active"]?.string ?? "unknown")")
            } else {
                HelmToast.error(v["error"]?.string ?? "Couldn't \(action) \(unit.name)")
            }
        } catch {
            HelmToast.error(APIClient.describe(error))
        }
        await load()
    }
}
