import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Sends files, folders and photos from the phone to a chosen folder on the box.
/// Also where "Open in Helm" from another app lands.
struct BoxUploadView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("helm.uploadDir") private var dir = "/root/uploads"
    @State private var inbox = FileInbox.shared
    @State private var transfers = Transfers.shared
    @State private var started: Set<UUID> = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var error: String?
    @State private var pending: HelmConfirm?

    var body: some View {
        List {
            destinationSection
            sendSection
            if let error {
                HelmErrorCard(message: error, dismiss: { self.error = nil }).controlPlainRow()
            }
            let mine = transfers.items.filter { started.contains($0.id) }
            if !mine.isEmpty {
                Section {
                    ForEach(mine) { t in row(t).helmRow() }
                } header: {
                    HelmSectionHeader(title: "Uploads", trailing: "\(mine.count)")
                }
            }
        }
        .helmScreen()
        .navigationTitle("Upload to box")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await sendPhotos(items) }
        }
        .task(id: inbox.pending.count) { drainInbox() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }.accessibilityIdentifier("upload-done")
            }
        }
        .helmConfirm($pending)
    }

    private var destinationSection: some View {
        Section {
            NavigationLink { DirectoryPicker(selection: $dir, startPath: dir) } label: {
                HStack(spacing: HelmSpace.md) {
                    HelmIconTile(systemImage: "folder")
                    Text(dir)
                        .font(HelmFont.mono(.callout))
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .accessibilityIdentifier("upload-destination")
            .helmRow()
        } header: {
            HelmSectionHeader(title: "Destination")
        }
    }

    private var sendSection: some View {
        Section {
            Button { Haptics.tap(); DocumentPicker.pickFiles { send($0, owned: true) } } label: {
                pickerLabel("Choose files", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.pressable)
            .helmRow()
            Button { Haptics.tap(); DocumentPicker.pickFolders { send($0, owned: false) } } label: {
                pickerLabel("Choose a folder", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.pressable)
            .helmRow()
            PhotosPicker(selection: $photoItems, maxSelectionCount: 50, matching: .any(of: [.images, .videos])) {
                pickerLabel("Choose photos or videos", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(.pressable)
            .helmRow()
        } header: {
            HelmSectionHeader(title: "Send")
        } footer: {
            Text("Tip: in any app, Share \u{2192} Helm sends a file straight here. Existing files are never overwritten.")
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
        }
    }

    private func pickerLabel(_ title: String, systemImage: String) -> some View {
        HelmNavRow(title: title, systemImage: systemImage, chevron: false)
            .contentShape(Rectangle())
    }

    private func row(_ t: Transfer) -> some View {
        HStack(spacing: HelmSpace.md) {
            stateIcon(t)
                .frame(width: HelmSpace.xl)
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                Text(t.name)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(1)
                Text(detail(t))
                    .font(isPath(t) ? HelmFont.mono(.caption) : HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(detailTint(t))
                    .lineLimit(2)
                    .truncationMode(.head)
                if t.isRunning, let f = t.fraction {
                    HelmBar(value: f)
                }
            }
            if t.isRunning {
                Button { askCancel(t) } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(HelmColor.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Cancel \(t.name)")
            }
        }
        .frame(minHeight: 44)
        .contextMenu {
            if let p = t.remotePath {
                Button {
                    UIPasteboard.general.string = p
                    HelmToast.success("Path copied")
                } label: { Label("Copy path", systemImage: "doc.on.doc") }
            }
            if t.isRunning {
                Button(role: .destructive) { askCancel(t) } label: { Label("Cancel", systemImage: "xmark") }
            }
        }
    }

    private func isPath(_ t: Transfer) -> Bool {
        if case .done = t.state { return true }
        return false
    }

    private func detail(_ t: Transfer) -> String {
        switch t.state {
        case .running:
            guard let f = t.fraction else { return "Uploading\u{2026}" }
            return "\(Int(f * 100))%" + (t.isFolder ? " \u{00B7} \(t.doneFiles)/\(t.totalFiles) files" : "")
        case .done: return t.remotePath ?? ""
        case .failed(let m): return m
        case .cancelled: return "Cancelled"
        }
    }

    private func askCancel(_ t: Transfer) {
        pending = HelmConfirm(title: "Cancel \(t.name)?", message: "The upload stops where it is.",
                              button: "Cancel upload") { transfers.cancel(t) }
    }

    @ViewBuilder private func stateIcon(_ t: Transfer) -> some View {
        switch t.state {
        case .running: PulseDot()
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(HelmColor.success)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(HelmColor.danger)
        case .cancelled: Image(systemName: "xmark.circle").foregroundStyle(HelmColor.muted)
        }
    }

    private func detailTint(_ t: Transfer) -> Color {
        switch t.state {
        case .failed: return HelmColor.danger
        default: return HelmColor.muted
        }
    }

    private func send(_ urls: [URL], owned: Bool) {
        guard !urls.isEmpty else { return }
        let before = Set(transfers.items.map(\.id))
        transfers.upload(urls, to: dir, api: store.api, ownedTemp: owned)
        started.formUnion(transfers.items.map(\.id).filter { !before.contains($0) })
    }

    private func drainInbox() {
        let urls = inbox.pending
        guard !urls.isEmpty else { return }
        inbox.pending = []
        send(urls, owned: true)
    }

    private func sendPhotos(_ items: [PhotosPickerItem]) async {
        var urls: [URL] = []
        for item in items {
            if let f = try? await item.loadTransferable(type: PhotoFile.self) { urls.append(f.url) }
        }
        error = urls.count < items.count ? "\(items.count - urls.count) of \(items.count) couldn't be loaded from Photos." : nil
        send(urls, owned: true)
    }
}
