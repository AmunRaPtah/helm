import SwiftUI

/// When the chat began and last moved, where it runs and on what.
struct ChatInfoSheet: View {
    let model: ChatModel
    var onRename: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let s = model.session
        NavigationStack {
            List {
                Section {
                    titleRow(s)
                    categoryRow(s)
                }
                Section("When") {
                    InfoRow(label: "Started", value: HelmDates.full(s.createdDate), symbol: "calendar")
                    InfoRow(label: "Last activity", value: HelmDates.full(lastActivity), symbol: "clock")
                }
                Section("Where") {
                    InfoRow(label: "Project", value: s.cwd.isEmpty ? "None" : s.cwd, symbol: "folder", mono: true, copyable: !s.cwd.isEmpty)
                    InfoRow(label: "Host", value: s.isPC ? "Windows PC" : "Box", symbol: s.isPC ? "desktopcomputer" : "server.rack")
                }
                Section("Agent") {
                    InfoRow(label: "Harness", value: harnessText(s), symbol: "cpu")
                    if let m = s.model, !m.isEmpty { InfoRow(label: "Model", value: m, symbol: "sparkles", mono: true) }
                    InfoRow(label: "Permissions", value: s.permission, symbol: "lock.open")
                    InfoRow(label: "Session", value: s.id, symbol: "number", mono: true, copyable: true)
                    InfoRow(label: "tmux", value: s.tmuxAttachCommand, symbol: "terminal", mono: true, copyable: true)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .navigationTitle("Chat info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var lastActivity: Date {
        Date(timeIntervalSince1970: max(model.lastActivity, model.session.updated))
    }

    private func harnessText(_ s: Session) -> String {
        let name = HarnessStyle.of(s.harness).shortName
        guard let p = s.profile, !p.isEmpty else { return name }
        return "\(name) (\(p))"
    }

    private func titleRow(_ s: Session) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(s.displayTitle)
                    .font(.system(.headline, weight: .semibold))
                    .foregroundStyle(HelmColor.textPrimary)
                    .id(s.displayTitle)
                    .transition(.blurReplace)
                Text(titleSourceText(s))
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(HelmColor.textTertiary)
            }
            .helmAnimation(.easeInOut(duration: 0.35), value: s.displayTitle)
            Spacer()
            Button("Rename") {
                dismiss()
                onRename()
            }
            .buttonStyle(.borderless)
            .foregroundStyle(HelmColor.lime)
        }
    }

    private func titleSourceText(_ s: Session) -> String {
        switch s.titleSource {
        case "auto": return "Titled automatically"
        case "user": return "Renamed by you"
        default: return "Title on its way"
        }
    }

    private func categoryRow(_ s: Session) -> some View {
        Menu {
            ForEach(categories, id: \.self) { c in
                Button {
                    Haptics.tap()
                    Task { await model.setCategory(c) }
                } label: {
                    if c == s.categoryName { Label(c, systemImage: "checkmark") } else { Text(c) }
                }
            }
        } label: {
            HStack {
                Text("Category").foregroundStyle(HelmColor.textSecondary)
                Spacer()
                CategoryChip(category: s.categoryName)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(HelmColor.textTertiary)
            }
        }
    }

    /// Categories in use plus the standard Mission themes.
    private var categories: [String] {
        let used = Set(store.sessions.map(\.categoryName))
        return used.union(ChatCategory.known).sorted()
    }
}

private struct InfoRow: View {
    let label: String
    let value: String
    let symbol: String
    var mono = false
    var copyable = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(HelmColor.textTertiary)
                .frame(width: 18)
            Text(label)
                .foregroundStyle(HelmColor.textSecondary)
            Spacer(minLength: 12)
            Text(value)
                .font(mono ? HelmFont.mono(.footnote) : .subheadline)
                .foregroundStyle(HelmColor.textPrimary)
                .multilineTextAlignment(.trailing)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .contextMenu {
            if copyable {
                Button {
                    UIPasteboard.general.string = value
                    Haptics.tap()
                } label: { Label("Copy", systemImage: "doc.on.doc") }
            }
        }
    }
}
