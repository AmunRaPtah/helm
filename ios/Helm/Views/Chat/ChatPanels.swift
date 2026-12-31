import SwiftUI

/// The sheets a chat opens from its title, its menu and the strip above the message field.
enum ChatPanel: String, Identifiable {
    case info, commands, models
    var id: String { rawValue }
}

/// Small capsule button used above a message field.
struct ComposerChip<Leading: View>: View {
    let text: String
    var tint: Color = HelmColor.textPrimary
    var opens = true
    @ViewBuilder var leading: Leading

    var body: some View {
        HStack(spacing: 6) {
            leading
            Text(text).lineLimit(1)
            if opens {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(HelmColor.muted)
            }
        }
        .font(HelmFont.caption.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, HelmSpace.md)
        .frame(minHeight: 32)
        .background(HelmColor.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
        // The capsule is slim; the finger gets 44 points.
        .contentShape(Rectangle().inset(by: -6))
    }
}

/// 5-hour and weekly allowance used by an agent, or why there is none to show.
struct UsageChip: View {
    let harness: String
    @Environment(AppStore.self) private var store

    static func tint(_ used: Double) -> Color {
        used >= 0.95 ? HelmColor.danger : used >= 0.8 ? HelmColor.warning : HelmColor.textSecondary
    }

    var body: some View {
        if let all = store.usage {
            let u = all[harness]
            if let u, u.blocked {
                ComposerChip(text: u.note ?? "Out of credit", tint: HelmColor.warning, opens: false) {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
            } else if let u, let w = u.weekly {
                // The ring follows whichever window is closest to running out.
                let peak = max(w.used, u.session?.used ?? 0)
                ComposerChip(text: u.session.map { "5h \($0.percent)% · Week \(w.percent)%" } ?? "Week \(w.percent)%",
                             opens: false) {
                    HelmRing(value: peak, size: 14, lineWidth: 2.5, tint: Self.tint(peak))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel((u.session.map { "5-hour usage, \($0.percent) percent used. " } ?? "")
                                    + "Weekly usage, \(w.percent) percent used")
            } else {
                ComposerChip(text: u?.note ?? "Usage unavailable", tint: HelmColor.textSecondary, opens: false) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                }
            }
        }
    }
}

/// The models of one agent. The caller decides what picking one does.
struct ModelList: View {
    let models: [HarnessModel]
    let selected: String?
    var onPick: (HarnessModel) -> Void

    var body: some View {
        List(models) { m in
            Button {
                Haptics.selection()
                onPick(m)
            } label: {
                HStack(spacing: HelmSpace.md) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.name)
                            .font(HelmFont.headline)
                            .foregroundStyle(HelmColor.textPrimary)
                        if let note = m.note {
                            Text(note)
                                .font(HelmFont.caption)
                                .foregroundStyle(HelmColor.textSecondary)
                        }
                    }
                    Spacer(minLength: HelmSpace.sm)
                    if m.id == selected {
                        Image(systemName: "checkmark")
                            .font(HelmFont.headline)
                            .foregroundStyle(HelmColor.lime)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(m.id == selected ? .isSelected : [])
            .accessibilityIdentifier("model-\(m.id)")
            .helmRow()
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .navigationTitle("Model")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ModelSheet: View {
    let models: [HarnessModel]
    let selected: String?
    var onPick: (HarnessModel) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ModelList(models: models, selected: selected) { m in
                dismiss()
                onPick(m)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground { HelmChrome(hairline: false) }
    }
}

/// Every command the chat's agent accepts. A tap runs it, or asks for the one thing it needs.
struct CommandsSheet: View {
    let model: ChatModel

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ForEach(groups, id: \.self) { g in
                        Section(g) {
                            ForEach(model.commands.filter { $0.group == g }) { row($0) }
                        }
                    }
                } else {
                    ForEach(SlashCommand.search(model.commands, query)) { row($0) }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .overlay {
                if model.commands.isEmpty {
                    if loading {
                        ProgressView()
                    } else {
                        Text("Couldn't load the commands.").foregroundStyle(HelmColor.textSecondary)
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search commands")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Commands")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                await model.loadCommands()
                loading = false
            }
        }
    }

    /// In the order the server lists them.
    private var groups: [String] {
        var seen = Set<String>()
        return model.commands.map(\.group).filter { seen.insert($0).inserted }
    }

    @ViewBuilder
    private func row(_ c: SlashCommand) -> some View {
        Group {
            switch c.run {
            case .now:
                Button { run(c) } label: { CommandLabel(command: c) }
            case .text:
                Button {
                    Haptics.tap()
                    dismiss()
                    model.compose(c)
                } label: { CommandLabel(command: c) }
            case .choices:
                NavigationLink { choices(c) } label: { CommandLabel(command: c) }
            case .model:
                NavigationLink {
                    ModelList(models: store.harness(model.session.harness)?.modelInfo ?? [],
                              selected: model.session.modelChoice.id) { m in
                        dismiss()
                        Task { await model.switchModel(to: m) }
                    }
                } label: { CommandLabel(command: c) }
            }
        }
        .accessibilityIdentifier("command-\(c.name)")
        .helmRow()
    }

    private func choices(_ c: SlashCommand) -> some View {
        List(c.choices, id: \.self) { choice in
            Button { run(c, choice) } label: {
                Text(choice.prefix(1).uppercased() + choice.dropFirst())
                    .foregroundStyle(HelmColor.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("choice-\(choice)")
            .helmRow()
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .navigationTitle("/\(c.name)")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func run(_ c: SlashCommand, _ argument: String? = nil) {
        Haptics.send()
        dismiss()
        Task { await model.run(c, argument) }
    }
}

struct CommandLabel: View {
    let command: SlashCommand

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("/\(command.name)")
                    .font(HelmFont.mono(.subheadline, weight: .medium))
                    .foregroundStyle(HelmColor.textPrimary)
                if !command.hint.isEmpty {
                    Text(command.hint)
                        .font(HelmFont.mono(.caption))
                        .foregroundStyle(HelmColor.muted)
                }
            }
            .lineLimit(1)
            if !command.description.isEmpty {
                Text(command.description)
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}
