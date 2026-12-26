import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Browses a directory on the box. Upload files, folders and photos into it,
/// download any file or whole folder to the phone, preview, rename, delete,
/// and move or copy several at once.
struct FileBrowserView: View {
    let path: String

    @Environment(AppStore.self) private var store
    @State private var transfers = Transfers.shared
    @State private var ops = FileOps.shared
    @AppStorage("helm.files.showHidden") private var showHidden = false
    @AppStorage("helm.files.layout") private var layout = FileLayout.list

    @State private var listing: FsListing?
    @State private var error: String?
    @State private var filter = ""
    @State private var selection = FileSelection()
    @State private var destination: MoveRequest?
    @State private var confirm: HelmConfirm?

    @State private var showPhotos = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renaming: FsEntry?
    @State private var renameText = ""

    @State private var previewURL: URL?
    @State private var previewing: String?
    @State private var showTransfers = false
    @State private var showGoTo = false
    @State private var goToText = ""
    @State private var jumpPath: String?

    var body: some View {
        screen
            .alert("New folder", isPresented: $showNewFolder) {
                TextField("Name", text: $newFolderName)
                Button("Create") { makeFolder() }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                   presenting: renaming) { e in
                TextField("Name", text: $renameText)
                Button("Rename") { rename(e) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Go to folder", isPresented: $showGoTo) {
                TextField("/root/projects", text: $goToText)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Go") { goTo() }
                Button("Cancel", role: .cancel) {}
            }
            .helmConfirm($confirm)
            .photoUploads(isPresented: $showPhotos) { upload($0, owned: true) }
            .navigationDestination(item: $jumpPath) { FileBrowserView(path: $0).helmPushed() }
            .quickLookPreview($previewURL)
            .sheet(isPresented: $showTransfers) {
                NavigationStack { TransfersView() }
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: $destination) { request in
                NavigationStack {
                    DirectoryPicker(selection: .constant(path), startPath: path,
                                    prompt: request.kind == .move ? "Move here" : "Copy here", inSheet: true) { dir in
                        start(request, to: dir)
                    }
                }
            }
    }

    private var screen: some View {
        collection
            .tint(HelmColor.textPrimary)
            .safeAreaInset(edge: .top, spacing: 0) {
                FilePathBar(crumbs: Crumb.box(path), layout: $layout) { jumpPath = $0.path }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !picked.isEmpty {
                    FileActionBar(actions: actions)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle(selection.isOn ? "\(picked.count) selected" : title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(selection.isOn)
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .automatic))
            .refreshable { await load() }
            .task { await load() }
            .onChange(of: transfers.uploadsFinished) { _, _ in Task { await load() } }
            .onChange(of: ops.finished) { _, _ in Task { await load() } }
            .toolbar { toolbar }
    }

    private var collection: some View {
        FileCollection(entries: visible, layout: layout, loaded: listing != nil, error: error, filter: filter,
                       summary: summary, uploads: FileActivity.uploads(into: path, pc: false),
                       opening: previewing, selection: $selection,
                       retry: { await load() }, open: open, download: { download($0) }, delete: { askDelete([$0]) },
                       menu: { menu($0) })
    }

    // MARK: Actions on items

    @ViewBuilder private func menu(_ e: FsEntry) -> some View {
        if e.isDir {
            Button { download(e) } label: { Label("Download folder", systemImage: "arrow.down.circle") }
            Button { download(e, asZip: true) } label: { Label("Download as .zip", systemImage: "doc.zipper") }
        } else {
            Button { Task { await preview(e) } } label: { Label("Preview", systemImage: "eye") }
            Button { download(e) } label: { Label("Download to iPhone", systemImage: "arrow.down.circle") }
        }
        Button { copyPath(e.path) } label: { Label("Copy path", systemImage: "doc.on.doc") }
        Button { renameText = e.name; renaming = e } label: { Label("Rename", systemImage: "pencil") }
        Button { destination = MoveRequest(kind: .move, entries: [e]) } label: {
            Label("Move\u{2026}", systemImage: "folder")
        }
        if APIClient.canCopyFiles {
            Button { destination = MoveRequest(kind: .copy, entries: [e]) } label: {
                Label("Copy\u{2026}", systemImage: "plus.square.on.square")
            }
        }
    }

    private var actions: [FileAction] {
        let copy = FileAction(title: "Copy", systemImage: "plus.square.on.square") {
            destination = MoveRequest(kind: .copy, entries: picked)
        }
        return [
            FileAction(title: "Move", systemImage: "folder") { destination = MoveRequest(kind: .move, entries: picked) },
        ] + (APIClient.canCopyFiles ? [copy] : []) + [
            FileAction(title: "Download", systemImage: "arrow.down.circle") {
                for e in picked { transfers.download(e, api: store.api) }
                endSelection()
            },
            FileAction(title: "Delete", systemImage: "trash", destructive: true) { askDelete(picked) },
        ]
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if selection.isOn {
            SelectionToolbar(selection: $selection, entries: visible)
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                SelectButton(selection: $selection)
                    .disabled(visible.isEmpty)
                TransfersButton { showTransfers = true }
                folderMenu
            }
        }
    }

    private var folderMenu: some View {
        Menu {
            Section("Upload here") {
                UploadMenuItems(showPhotos: $showPhotos) { upload($0, owned: $1) }
            }
            Button { newFolderName = ""; showNewFolder = true } label: {
                Label("New folder", systemImage: "folder.badge.plus")
            }
            Button { downloadThisFolder() } label: { Label("Download this folder", systemImage: "arrow.down.circle") }
            Divider()
            Button { goToText = path; showGoTo = true } label: { Label("Go to\u{2026}", systemImage: "arrow.right.circle") }
            Button { copyPath(path) } label: { Label("Copy path", systemImage: "doc.on.doc") }
            Toggle(isOn: $showHidden) { Label("Show hidden files", systemImage: "eye") }
        } label: {
            Image(systemName: "plus.circle").foregroundStyle(HelmColor.textPrimary)
        }
        .accessibilityLabel("Upload and folder actions")
        .accessibilityIdentifier("files-add")
    }

    // MARK: Data

    private var title: String {
        path == "/" ? "/" : (path as NSString).lastPathComponent
    }

    private var visible: [FsEntry] {
        let all = listing?.entries ?? []
        let shown = showHidden ? all : all.filter { !$0.isHidden }
        guard !filter.isEmpty else { return shown }
        return all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    /// Selected items that still exist, also those the search hides right now.
    private var picked: [FsEntry] {
        guard selection.isOn else { return [] }
        return (listing?.entries ?? []).filter { selection.paths.contains($0.path) }
    }

    private var summary: String? {
        let all = listing?.entries ?? []
        return all.summary(hidden: showHidden ? 0 : all.filter(\.isHidden).count)
    }

    private func load() async {
        do {
            let fresh = try await store.api.fsList(path)
            withHelmAnimation(HelmMotion.gentle) { listing = fresh }
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = FileErrors.text(error)
        }
    }

    private func open(_ e: FsEntry) {
        if e.isDir { jumpPath = e.path } else { Task { await preview(e) } }
    }

    private func goTo() {
        let p = goToText.trimmingCharacters(in: .whitespaces)
        if p.hasPrefix("/") { jumpPath = p } else { HelmToast.error("Enter a full path, starting with /") }
    }

    private func copyPath(_ p: String) {
        UIPasteboard.general.string = p
        HelmToast.success("Path copied")
    }

    private func endSelection() {
        withHelmAnimation(HelmMotion.snappy) { selection.end() }
    }

    private func download(_ e: FsEntry, asZip: Bool = false) {
        Haptics.tap()
        transfers.download(e, api: store.api, asZip: asZip)
    }

    private func downloadThisFolder() {
        guard let listing else { return }
        transfers.download(FsEntry(name: title, path: listing.path, isDir: true, size: 0, mtime: .now, isLink: false),
                           api: store.api)
        // The open folder has no row of its own to show progress on.
        showTransfers = true
    }

    private func start(_ request: MoveRequest, to dir: String) {
        endSelection()
        ops.run(request.kind, request.entries, to: dir, api: store.api)
    }

    private func askDelete(_ entries: [FsEntry]) {
        guard let first = entries.first else { return }
        let what = entries.count == 1 ? "\u{201C}\(first.name)\u{201D}" : "\(entries.count) items"
        let it = entries.count == 1 ? "It goes" : "They go"
        let purged = entries.count == 1 ? "is" : "are"
        confirm = HelmConfirm(title: "Move \(what) to trash?",
                              message: "\(it) to ~/.helm/trash on the box and \(purged) purged after 7 days.",
                              button: "Delete") {
            endSelection()
            ops.run(.delete, entries, api: store.api)
        }
    }

    private func preview(_ e: FsEntry) async {
        guard previewing == nil else { return }
        previewing = e.path
        defer { previewing = nil }
        do {
            let tmp = try await store.api.fsDownload(e.path)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("preview", isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(e.name)
            try FileManager.default.moveItem(at: tmp, to: dest)
            previewURL = dest
        } catch is CancellationError {
        } catch {
            HelmToast.error("\(e.name): \(FileErrors.text(error))")
        }
    }

    private func makeFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        guard !name.contains("/") else { return HelmToast.error("A name can't contain /") }
        Task {
            do {
                _ = try await store.api.fsMkdir(FsPath.join(path, name))
                HelmToast.success("Created \(name)")
                await load()
            } catch {
                HelmToast.error(FileErrors.text(error))
            }
        }
    }

    private func rename(_ e: FsEntry) {
        let name = renameText.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != e.name else { return }
        guard !name.contains("/") else { return HelmToast.error("A name can't contain /") }
        Task {
            do {
                _ = try await store.api.fsMove(e.path, to: FsPath.join(path, name))
                HelmToast.success("Renamed to \(name)")
                await load()
            } catch {
                HelmToast.error(FileErrors.text(error))
            }
        }
    }

    private func upload(_ urls: [URL], owned: Bool) {
        guard !urls.isEmpty else { return }
        transfers.upload(urls, to: path, api: store.api, ownedTemp: owned)
    }
}

/// Files waiting for a destination folder.
private struct MoveRequest: Identifiable {
    let id = UUID()
    let kind: FileOps.Kind
    let entries: [FsEntry]
}

/// A photo or video exported from the library straight to a temp file (videos
/// can be gigabytes, so never via Data). Keeps the original filename.
struct PhotoFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0.file) }
        FileRepresentation(importedContentType: .image) { try copy($0.file) }
        FileRepresentation(importedContentType: .item) { try copy($0.file) }
    }

    private static func copy(_ src: URL) throws -> PhotoFile {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("in-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(src.lastPathComponent)
        try FileManager.default.copyItem(at: src, to: dest)
        return PhotoFile(url: dest)
    }
}
