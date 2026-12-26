import SwiftUI

/// Runs a quick action with an optional confirm and shows its output.
@Observable
final class ActionRunner {
    var running: QuickAction?
    var result: ShellResult?
    var duration: Double?
    var presented = false
    var pendingConfirm: QuickAction?

    func trigger(_ a: QuickAction, api: APIClient) {
        if a.confirm { pendingConfirm = a } else { Task { await run(a, api: api) } }
    }

    @MainActor
    func run(_ a: QuickAction, api: APIClient) async {
        Haptics.tap()
        running = a
        result = nil
        duration = nil
        presented = true
        let start = Date()
        do {
            let r = try await api.boxRunAction(a)
            result = r
            r.ok ? Haptics.success() : Haptics.warning()
        } catch {
            result = ShellResult(json: .object(["ok": .bool(false), "exit": .number(-1),
                                                "output": .string(APIClient.describe(error))]))
            Haptics.warning()
        }
        duration = Date().timeIntervalSince(start)
        running = nil
    }
}

/// Modifier that attaches the confirm dialog and output sheet for an ActionRunner.
struct ActionRunnerHost: ViewModifier {
    @Bindable var runner: ActionRunner
    let api: APIClient
    @State private var lastTitle = ""
    @State private var pending: HelmConfirm?

    func body(content: Content) -> some View {
        content
            .helmConfirm($pending)
            .onChange(of: runner.pendingConfirm) { _, a in
                guard let a else { return }
                runner.pendingConfirm = nil
                pending = HelmConfirm(title: "Run \u{201C}\(a.title)\u{201D}?", message: a.cmd, button: "Run") {
                    await runner.run(a, api: api)
                }
            }
            .sheet(isPresented: $runner.presented) {
                CommandOutputSheet(title: runner.running?.title ?? lastTitle, result: runner.result,
                                   running: runner.running != nil, duration: runner.duration)
            }
            .onChange(of: runner.running) { _, a in if let a { lastTitle = a.title } }
    }
}

extension View {
    func actionRunner(_ runner: ActionRunner, api: APIClient) -> some View {
        modifier(ActionRunnerHost(runner: runner, api: api))
    }
}

/// Manage the quick-action list (stored server-side in ~/.helm/actions.json).
struct ActionsView: View {
    @Environment(AppStore.self) private var store
    @State private var actions: [QuickAction] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var editing: QuickAction?
    @State private var runner = ActionRunner()
    @State private var pending: HelmConfirm?

    var body: some View {
        content
            .helmScreen()
            .navigationTitle("Actions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) { newButton }
            }
            .task { await load() }
            .refreshable { await load() }
            .sheet(item: $editing) { a in
                ActionEditor(action: a, isNew: !actions.contains { $0.id == a.id }) { updated in
                    change { list in
                        if let i = list.firstIndex(where: { $0.id == updated.id }) { list[i] = updated }
                        else { list.append(updated) }
                    }
                }
            }
            .helmConfirm($pending)
            .actionRunner(runner, api: store.api)
    }

    private var content: some View {
        List {
            if loaded {
                if let error {
                    HelmErrorCard(message: error, retry: { await load() }).controlPlainRow()
                }
                if actions.isEmpty {
                    HelmEmptyState(title: "No actions yet", message: "Save a command here to run it with one tap.",
                                   showMark: false, systemImage: "bolt")
                        .frame(maxWidth: .infinity)
                        .controlPlainRow()
                } else {
                    actionSection
                }
            } else if let error {
                HelmLoadFailed(title: "Couldn't load actions", message: error) { await load() }
                    .controlPlainRow()
            } else {
                ControlSkeletonRows(count: 4)
            }
        }
    }

    private var actionSection: some View {
        Section {
            ForEach(actions) { a in
                row(a)
                    .helmRow()
                    .swipeActions(edge: .trailing) {
                        Button { askDelete(a) } label: { Label("Delete", systemImage: "trash") }
                            .tint(HelmColor.danger)
                    }
            }
            .onDelete { idx in
                if let i = idx.first, actions.indices.contains(i) { askDelete(actions[i]) }
            }
            .onMove { from, to in
                change { $0.move(fromOffsets: from, toOffset: to) }
            }
        } header: {
            HelmSectionHeader(title: "Quick actions", trailing: "\(actions.count)")
        } footer: {
            Text("Tap to edit, play to run. Commands run as root through bash on the box.")
                .font(HelmFont.caption).foregroundStyle(HelmColor.muted)
        }
    }

    private var newButton: some View {
        Button { editing = QuickAction() } label: {
            Image(systemName: "plus").frame(minWidth: 44, minHeight: 44)
        }
        // Saving replaces the whole list, so there is no adding before it has loaded.
        .disabled(!loaded)
        .accessibilityLabel("New action")
        .accessibilityIdentifier("actions-new")
    }

    private func row(_ a: QuickAction) -> some View {
        HStack(spacing: HelmSpace.md) {
            Button { editing = a } label: {
                HStack(spacing: HelmSpace.md) {
                    HelmIconTile(systemImage: a.icon, tint: a.confirm ? HelmColor.warning : HelmColor.textSecondary)
                    VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                        Text(a.title).font(HelmFont.body).foregroundStyle(HelmColor.textPrimary).lineLimit(2)
                        Text(a.cmd).font(HelmFont.mono(.caption)).foregroundStyle(HelmColor.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Edit \(a.title)")
            Button { runner.trigger(a, api: store.api) } label: { Image(systemName: "play.fill") }
                .buttonStyle(HelmSecondaryButtonStyle())
                .accessibilityLabel("Run \(a.title)")
                .accessibilityIdentifier("action-run-\(a.id)")
        }
    }

    private func askDelete(_ a: QuickAction) {
        pending = HelmConfirm(title: "Delete \u{201C}\(a.title)\u{201D}?", message: "It is removed from every device.",
                              button: "Delete") {
            change { list in list.removeAll { $0.id == a.id } }
        }
    }

    private func load() async {
        guard store.config.isConfigured else { return }
        do { actions = try await store.api.boxActions(); loaded = true; error = nil }
        catch is CancellationError {}
        catch { self.error = APIClient.describe(error) }
    }

    /// Edits the list on screen at once, then saves it; puts the old one back if the save fails.
    private func change(_ edit: (inout [QuickAction]) -> Void) {
        let before = actions
        var list = actions
        edit(&list)
        withHelmAnimation(HelmMotion.snappy) { actions = list }
        Task {
            do {
                actions = try await store.api.boxSaveActions(list)
                Haptics.success()
            } catch {
                withHelmAnimation(HelmMotion.snappy) { actions = before }
                HelmToast.error("Couldn't save actions: \(APIClient.describe(error))")
            }
        }
    }
}

private struct ActionEditor: View {
    @State var action: QuickAction
    let isNew: Bool
    let onSave: (QuickAction) -> Void
    @Environment(\.dismiss) private var dismiss

    private static let icons: [(symbol: String, label: String)] = [
        ("bolt", "Bolt"), ("heart.text.square", "Health"), ("exclamationmark.triangle", "Warning"),
        ("internaldrive", "Disk"), ("memorychip", "Memory"), ("shippingbox", "Container"),
        ("trash", "Trash"), ("arrow.clockwise", "Restart"), ("network", "Network"),
        ("lock.shield", "Security"), ("chart.bar", "Chart"), ("terminal", "Terminal"),
    ]

    private var canSave: Bool {
        !action.title.trimmingCharacters(in: .whitespaces).isEmpty
            && !action.cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                textSections
                Section {
                    iconGrid.helmRow()
                } header: { HelmSectionHeader(title: "Icon") }
                Section {
                    Toggle("Ask before running", isOn: $action.confirm)
                        .tint(HelmColor.lime)
                        .helmRow()
                    Stepper("Timeout \(action.timeout) s", value: $action.timeout, in: 10...900, step: 10)
                        .monospacedDigit()
                        .helmRow()
                }
                .font(HelmFont.body)
            }
            .helmScreen()
            .navigationTitle(isNew ? "New action" : "Edit action")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(action); dismiss() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("action-save")
                }
            }
        }
    }

    @ViewBuilder private var textSections: some View {
        Section {
            TextField("Disk report", text: $action.title)
                .font(HelmFont.body)
                .accessibilityIdentifier("action-title")
                .helmRow()
        } header: { HelmSectionHeader(title: "Title") }
        Section {
            TextEditor(text: $action.cmd)
                .font(HelmFont.mono(.footnote))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 120)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("Command")
                .accessibilityIdentifier("action-command")
                .helmRow()
        } header: { HelmSectionHeader(title: "Command") }
    }

    private var iconGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: HelmSpace.xs)], spacing: HelmSpace.xs) {
            ForEach(Self.icons, id: \.symbol) { icon in
                let isOn = action.icon == icon.symbol
                Button {
                    action.icon = icon.symbol
                    Haptics.selection()
                } label: {
                    Image(systemName: icon.symbol)
                        .font(HelmFont.headline)
                        .foregroundStyle(isOn ? HelmColor.lime : HelmColor.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous)
                            .fill(isOn ? HelmColor.raised : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(icon.label)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.vertical, HelmSpace.xs)
    }
}
