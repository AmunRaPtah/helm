import PhotosUI
import SwiftUI

// What the box browser and the PC browser have in common: the listing itself with its
// four states, the selection, and the toolbar parts.

struct FileSelection: Equatable {
    private(set) var isOn = false
    private(set) var paths: Set<String> = []

    mutating func begin(with path: String? = nil) {
        isOn = true
        if let path { paths = [path] } else { paths = [] }
    }

    mutating func end() {
        isOn = false
        paths = []
    }

    mutating func toggle(_ path: String) {
        if paths.contains(path) { paths.remove(path) } else { paths.insert(path) }
    }

    /// Picks everything shown, or nothing if that is already the case.
    mutating func toggleAll(_ entries: [FsEntry]) {
        let all = Set(entries.map(\.path))
        paths = all.isSubset(of: paths) ? [] : paths.union(all)
    }
}

/// Live work, looked up per item so the listing can show it in place.
@MainActor
enum FileActivity {
    static func status(_ e: FsEntry, pc: Bool) -> FileStatus? {
        if let item = FileOps.shared.items[e.path] { return FileStatus(item) }
        guard let t = Transfers.shared.items.first(where: {
            $0.kind == .download && $0.pc == pc && $0.remotePath == e.path
        }) else { return nil }
        return FileStatus(download: t)
    }

    static func uploads(into dir: String, pc: Bool) -> [Transfer] {
        Transfers.shared.items.filter {
            $0.kind == .upload && $0.pc == pc && $0.dir == dir && !$0.settled && $0.state != .cancelled
        }
    }
}

/// Files and folders as a list or a grid, with skeleton, empty and error states.
struct FileCollection<RowMenu: View>: View {
    let entries: [FsEntry]
    let layout: FileLayout
    let loaded: Bool
    let error: String?
    let filter: String
    var summary: String? = nil
    var uploads: [Transfer] = []
    var pc = false
    /// The file being opened for preview.
    var opening: String? = nil
    /// Paths drawn dimmer: hidden files while they are shown.
    var dimmed: Set<String> = []
    /// Adds "To Drop" to the leading swipe.
    var toDrop: ((FsEntry) -> Void)? = nil
    @Binding var selection: FileSelection
    let retry: @MainActor () async -> Void
    let open: (FsEntry) -> Void
    let download: (FsEntry) -> Void
    let delete: (FsEntry) -> Void
    @ViewBuilder let menu: (FsEntry) -> RowMenu

    var body: some View {
        Group {
            switch layout {
            case .list: list
            case .grid: grid
            }
        }
        .helmAnimation(HelmMotion.gentle, value: loaded)
        .helmAnimation(HelmMotion.snappy, value: uploads.map(\.id))
    }

    // MARK: List

    private var list: some View {
        List {
            if let error, loaded {
                HelmErrorCard(message: error, retry: retry)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if !uploads.isEmpty {
                Section {
                    ForEach(uploads) { TransferRow(transfer: $0).helmRow() }
                }
            }
            if !loaded {
                if let error {
                    bare(HelmLoadFailed(message: error, retry: retry))
                } else {
                    ForEach(0..<8, id: \.self) { _ in SkeletonRow().helmRow() }
                }
            } else if entries.isEmpty {
                bare(empty)
            } else {
                rows
            }
        }
        .helmScreen()
    }

    private var rows: some View {
        Section {
            ForEach(entries) { e in
                item(e) {
                    FileRow(entry: e, selecting: selection.isOn, selected: selection.paths.contains(e.path),
                            status: FileActivity.status(e, pc: pc), opening: opening == e.path,
                            dimmed: dimmed.contains(e.path))
                }
                .swipeActions(edge: .trailing) {
                    if !selection.isOn {
                        Button { delete(e) } label: { Label("Delete", systemImage: "trash") }
                            .tint(HelmColor.danger)
                    }
                }
                .swipeActions(edge: .leading) {
                    if !selection.isOn {
                        Button { download(e) } label: { Label("Download", systemImage: "arrow.down.circle") }
                            .tint(HelmColor.raised)
                        if let toDrop {
                            Button { toDrop(e) } label: { Label("To Drop", systemImage: "tray.and.arrow.down") }
                                .tint(HelmColor.fill)
                        }
                    }
                }
                .helmRow()
            }
        } footer: {
            footer
        }
    }

    // MARK: Grid

    private var grid: some View {
        ScrollView {
            VStack(spacing: HelmSpace.section) {
                if let error, loaded { HelmErrorCard(message: error, retry: retry) }
                if !uploads.isEmpty {
                    VStack(spacing: HelmSpace.sm) {
                        ForEach(uploads) { t in
                            TransferRow(transfer: t)
                                .padding(.horizontal, HelmSpace.lg)
                                .padding(.vertical, HelmSpace.xs)
                                .helmCard()
                        }
                    }
                }
                if !loaded, let error {
                    HelmLoadFailed(message: error, retry: retry)
                } else if loaded && entries.isEmpty {
                    empty
                } else {
                    tiles
                    if loaded { footer }
                }
            }
            .padding(HelmSpace.lg)
        }
        .helmScreen()
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: HelmSpace.md, alignment: .top)],
                  spacing: HelmSpace.md) {
            if loaded {
                ForEach(entries) { e in
                    item(e) {
                        FileTile(entry: e, selecting: selection.isOn, selected: selection.paths.contains(e.path),
                                 status: FileActivity.status(e, pc: pc), opening: opening == e.path,
                            dimmed: dimmed.contains(e.path))
                    }
                }
            } else {
                FileGridSkeleton()
            }
        }
    }

    // MARK: Shared

    private func item(_ e: FsEntry, @ViewBuilder label: () -> some View) -> some View {
        let picked = selection.paths.contains(e.path)
        return Button {
            if selection.isOn {
                Haptics.selection()
                withHelmAnimation(HelmMotion.snappy) { selection.toggle(e.path) }
            } else {
                Haptics.tap()
                open(e)
            }
        } label: {
            label()
        }
        .buttonStyle(.pressable)
        .disabled(FileOps.shared.items[e.path] != nil)
        .contextMenu {
            if !selection.isOn {
                menu(e)
                Button {
                    withHelmAnimation(HelmMotion.snappy) { selection.begin(with: e.path) }
                } label: { Label("Select", systemImage: "checkmark.circle") }
                Button(role: .destructive) { delete(e) } label: { Label("Delete", systemImage: "trash") }
            }
        }
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private var empty: some View {
        HelmEmptyState(title: filter.isEmpty ? "Empty folder" : "No matches",
                       message: filter.isEmpty ? "Upload files or photos with the + menu."
                                               : "Nothing here matches \u{201C}\(filter)\u{201D}.",
                       systemImage: filter.isEmpty ? "folder" : "magnifyingglass")
            .frame(maxWidth: .infinity)
    }

    private func bare(_ content: some View) -> some View {
        content
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    @ViewBuilder private var footer: some View {
        if let summary {
            Text(summary)
                .font(HelmFont.caption)
                .monospacedDigit()
                .foregroundStyle(HelmColor.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }
}

extension Array where Element == FsEntry {
    /// "3 folders, 12 files · 4 MB · 2 hidden"
    func summary(hidden: Int) -> String? {
        guard !isEmpty else { return nil }
        let dirs = filter(\.isDir).count
        let files = count - dirs
        var s = "\(dirs) folder\(dirs == 1 ? "" : "s"), \(files) file\(files == 1 ? "" : "s")"
        if files > 0 { s += " \u{00B7} " + ByteText.size(reduce(Int64(0)) { $0 + $1.size }) }
        if hidden > 0 { s += " \u{00B7} \(hidden) hidden" }
        return s
    }
}

// MARK: - Toolbar

/// Opens Transfers, with the number still running.
struct TransfersButton: View {
    let action: () -> Void
    @State private var transfers = Transfers.shared

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: transfers.activeCount > 0 ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down.circle")
                .foregroundStyle(HelmColor.textPrimary)
                .overlay(alignment: .topTrailing) {
                    if transfers.activeCount > 0 {
                        Text("\(transfers.activeCount)")
                            .font(.system(.caption2, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(HelmColor.bg)
                            .padding(.horizontal, HelmSpace.xs)
                            .background(Capsule().fill(HelmColor.textPrimary))
                            .offset(x: HelmSpace.sm, y: -HelmSpace.sm)
                    }
                }
        }
        .accessibilityLabel("Transfers")
        .accessibilityValue(transfers.activeCount > 0 ? "\(transfers.activeCount) running" : "")
        .accessibilityIdentifier("files-transfers")
    }
}

/// "All" and "Done" while selecting.
struct SelectionToolbar: ToolbarContent {
    @Binding var selection: FileSelection
    let entries: [FsEntry]

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("All") {
                Haptics.selection()
                withHelmAnimation(HelmMotion.snappy) { selection.toggleAll(entries) }
            }
            .foregroundStyle(HelmColor.textPrimary)
            .accessibilityIdentifier("files-select-all")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Done") {
                Haptics.tap()
                withHelmAnimation(HelmMotion.snappy) { selection.end() }
            }
            .fontWeight(.semibold)
            .foregroundStyle(HelmColor.textPrimary)
            .accessibilityIdentifier("files-select-done")
        }
    }
}

struct SelectButton: View {
    @Binding var selection: FileSelection

    var body: some View {
        Button {
            Haptics.tap()
            withHelmAnimation(HelmMotion.snappy) { selection.begin() }
        } label: {
            Image(systemName: "checkmark.circle").foregroundStyle(HelmColor.textPrimary)
        }
        .accessibilityLabel("Select files")
        .accessibilityIdentifier("files-select")
    }
}

/// Files, folder, photos: the upload entries of a folder's + menu.
struct UploadMenuItems: View {
    @Binding var showPhotos: Bool
    /// The flag says whether the files are Helm's own temporary copies.
    let upload: ([URL], Bool) -> Void

    var body: some View {
        Button { DocumentPicker.pickFiles { upload($0, true) } } label: {
            Label("Files", systemImage: "doc.badge.plus")
        }
        Button { DocumentPicker.pickFolders { upload($0, false) } } label: {
            Label("Folder", systemImage: "folder.badge.plus")
        }
        Button { showPhotos = true } label: {
            Label("Photos or videos", systemImage: "photo.on.rectangle")
        }
    }
}

extension View {
    /// Photo picker that hands over the picked items as temporary files.
    func photoUploads(isPresented: Binding<Bool>, upload: @escaping ([URL]) -> Void) -> some View {
        modifier(PhotoUploads(isPresented: isPresented, upload: upload))
    }
}

private struct PhotoUploads: ViewModifier {
    @Binding var isPresented: Bool
    let upload: ([URL]) -> Void
    @State private var items: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $isPresented, selection: $items, maxSelectionCount: 50,
                          matching: .any(of: [.images, .videos]))
            .onChange(of: items) { _, picked in
                guard !picked.isEmpty else { return }
                items = []
                Task { await export(picked) }
            }
    }

    @MainActor private func export(_ picked: [PhotosPickerItem]) async {
        var urls: [URL] = []
        var failed = 0
        for item in picked {
            if let f = try? await item.loadTransferable(type: PhotoFile.self) { urls.append(f.url) } else { failed += 1 }
        }
        if failed > 0 { HelmToast.error("\(failed) item\(failed == 1 ? "" : "s") couldn't be loaded from Photos") }
        if !urls.isEmpty { upload(urls) }
    }
}
