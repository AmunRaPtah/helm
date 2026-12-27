import SwiftUI

struct NewSessionSheet: View {
    /// Preselects a harness (e.g. "pc" from the PC tab's shortcut).
    var initialHarness: String? = nil
    /// Preselects a box folder (e.g. a project from Mission's "New chat here").
    var initialCwd: String? = nil
    var onCreated: (Session) -> Void

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @AppStorage("helm.lastHarness") private var harnessId = "claude"
    @State private var restoreHarness: String?
    @AppStorage("helm.lastProfile") private var profile = ""
    @AppStorage("helm.lastCwd") private var cwd = "/root/projects"
    @State private var model = ""
    @State private var text = ""
    @State private var creating = false
    @State private var error: String?
    @State private var pickingModel = false
    @FocusState private var messageFocused: Bool

    private var harness: Harness? { store.harnesses.first { $0.id == harnessId } }

    private var cwdName: String {
        let last = (cwd as NSString).lastPathComponent
        return last.isEmpty ? cwd : last
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HelmSpace.section) {
                    Text("What should we work on?")
                        .font(HelmFont.title)
                        .foregroundStyle(HelmColor.textPrimary)
                        .padding(.top, HelmSpace.sm)
                    HarnessGrid(harnesses: store.harnesses, selection: $harnessId)
                    options
                    if let note = harness?.note {
                        Text(note)
                            .font(HelmFont.caption)
                            .foregroundStyle(harness?.available == false ? HelmColor.warning : HelmColor.textSecondary)
                    }
                }
                .padding(.horizontal, HelmSpace.lg)
                .padding(.bottom, HelmSpace.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .helmScreen()
            .tint(HelmColor.lime)
            .helmAnimation(HelmMotion.smooth, value: error)
            .navigationTitle("New chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(HelmColor.textSecondary)
                }
            }
            .sheet(isPresented: $pickingModel) {
                ModelSheet(models: harness?.modelInfo ?? [], selected: model) { model = $0.id }
            }
            .task { await store.refreshUsage() }
            .task {
                if let initialHarness {
                    restoreHarness = harnessId
                    harnessId = initialHarness
                }
                if let initialCwd { cwd = initialCwd }
                await store.refreshHarnesses()
                // A box folder needs a box harness; don't let a remembered PC harness swap it out.
                if initialCwd != nil, harness?.isPC == true,
                   let box = store.harnesses.first(where: { !$0.isPC && $0.available }) {
                    harnessId = box.id
                }
                // A shortcut's harness stays selected even when offline, so its note explains why.
                if initialHarness == nil, harness == nil || harness?.available == false,
                   let first = store.harnesses.first(where: { $0.available }) {
                    harnessId = first.id
                }
                // Keep a model picked while the list was still loading.
                if model.isEmpty || harness?.models.contains(model) != true { resetModel() }
                fitCwd(switched: initialHarness != nil)
            }
            .onDisappear {
                // A shortcut (e.g. the PC tab) must not become the remembered default for the Chats list.
                if let prev = restoreHarness, harnessId == initialHarness { harnessId = prev }
            }
            .onChange(of: harnessId) { _, _ in
                resetModel()
                fitCwd(switched: true)
            }
        }
        .presentationDragIndicator(.visible)
    }

    /// Model, folder and the week's allowance.
    private var options: some View {
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            if let h = harness {
                HStack(spacing: HelmSpace.sm) {
                    if h.modelInfo.isEmpty {
                        ComposerChip(text: h.defaultModelName ?? "Default model", opens: false) {
                            Image(systemName: "sparkles")
                        }
                    } else {
                        Button { Haptics.tap(); pickingModel = true } label: {
                            ComposerChip(text: modelName) { Image(systemName: "sparkles") }
                        }
                        .buttonStyle(.pressable)
                        .accessibilityLabel("Model, \(modelName)")
                        .accessibilityIdentifier("new-chat-model")
                    }
                    UsageChip(harness: h.id)
                }
            }
            NavigationLink {
                DirectoryPicker(selection: $cwd, startPath: pickerStart, pc: harness?.isPC ?? false, remembers: true)
            } label: {
                ComposerChip(text: cwdName) { Image(systemName: "folder.fill") }
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Folder, \(cwd)")
            .accessibilityIdentifier("new-chat-folder")
            if let h = harness, h.supportsProfiles {
                Picker("Profile", selection: $profile) {
                    Text("Default").tag("")
                    ForEach(h.profiles, id: \.self) { Text($0).tag($0) }
                }
            }
        }
    }

    private var modelName: String {
        harness?.modelInfo.first { $0.id == model }?.name ?? harness?.defaultModelName ?? "Default model"
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.danger)
                    .lineLimit(4)
                    .transition(.opacity)
            }
            HStack(alignment: .bottom, spacing: HelmSpace.sm) {
                TextField("Message\u{2026}", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($messageFocused)
                    .foregroundStyle(HelmColor.textPrimary)
                    .padding(.horizontal, HelmSpace.lg)
                    .padding(.vertical, HelmSpace.sm)
                    .frame(minHeight: 44)
                    .background(HelmColor.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(HelmColor.line, lineWidth: 1))
                    .accessibilityIdentifier("new-chat-message")
                Button { Task { await create() } } label: {
                    ZStack {
                        if creating {
                            ProgressView().tint(HelmColor.onLime)
                        } else {
                            Image(systemName: "arrow.up").font(.system(size: 18, weight: .bold))
                        }
                    }
                    .foregroundStyle(canStart ? HelmColor.onLime : HelmColor.muted)
                    .frame(width: 44, height: 44)
                    .background(canStart ? HelmColor.lime : HelmColor.raised, in: Circle())
                }
                .buttonStyle(.pressable)
                .disabled(!canStart || creating)
                .accessibilityLabel("Start chat")
                .accessibilityIdentifier("new-chat-start")
            }
        }
        .padding(.horizontal, HelmSpace.md)
        .padding(.vertical, HelmSpace.sm)
        .background { HelmChrome() }
    }

    private var canStart: Bool { harness?.available == true }

    private var pickerStart: String {
        harness?.isPC == true ? (harness?.defaultCwd ?? PCPath.defaultHome) : "/root/projects"
    }

    /// A PC harness needs a Windows folder and a box harness a box one: picking
    /// the PC lands on its default_cwd, switching back drops a Windows path.
    /// On open (switched false) a Windows folder chosen last time is kept.
    private func fitCwd(switched: Bool) {
        guard let h = harness else { return }
        if h.isPC {
            if switched || !PCPath.isWindows(cwd) {
                cwd = h.defaultCwd ?? PCPath.defaultHome
            }
        } else if PCPath.isWindows(cwd) {
            cwd = Recents.all.first(where: { $0.hasPrefix("/") }) ?? "/root/projects"
        }
    }

    /// A model chosen for one harness is meaningless for another, so switching
    /// harness drops it and preselects the new harness's default_model (when it
    /// is one of the picker's entries), else the "Default" row.
    private func resetModel() {
        if let h = harness, let d = h.defaultModel, h.models.contains(d) {
            model = d
        } else {
            model = ""
        }
    }

    private func create() async {
        creating = true
        error = nil
        defer { creating = false }
        let h = harness
        let req = APIClient.NewSession(
            harness: harnessId,
            profile: (h?.supportsProfiles ?? false) && !profile.isEmpty ? profile : nil,
            model: model.trimmingCharacters(in: .whitespaces),
            cwd: cwd,
            text: text.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        do {
            let s = try await store.create(req)
            Haptics.send()
            onCreated(s)
        } catch {
            self.error = APIClient.describe(error)
            Haptics.warning()
        }
    }
}
