import SwiftUI

/// Browses the Windows PC. With no path it lists the drives (GET /pc/drives),
/// otherwise a folder (GET /pc/fs/list). Download to the phone (Files > Helm,
/// share sheet from Transfers), upload from Files or Photos, new folder,
/// delete to the Recycle Bin, and send to Drop. Every call is slow (~2-5 s).
/// The PC has no endpoint to move or copy, so those are not offered here.
struct PCFileBrowserView: View {
    var path: String? = nil

    @Environment(AppStore.self) private var store
    @State private var transfers = Transfers.shared
    @State private var ops = FileOps.shared
    @AppStorage("helm.pcfiles.showHidden") private var showHidden = false
    @AppStorage("helm.files.layout") private var layout = FileLayout.list

    @State private var listing: PCListing?
    @State private var drives: [PCDrive] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var reloadPending = false
    @State private var offline = false
    @State private var error: String?
    @State private var filter = ""
    @State private var selection = FileSelection()
    @State private var confirm: HelmConfirm?

    @State private var showPhotos = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var sendingPath: String?
    @State private var showTransfers = false
    @State private var jumpPath: String?

    var body: some View {
        screen
            .alert("New folder", isPresented: $showNewFolder) {
                TextField("Name", text: $newFolderName)
                Button("Create") { makeFolder() }
                Button("Cancel", role: .cancel) {}
            }
            .helmConfirm($confirm)
            .photoUploads(isPresented: $showPhotos) { upload($0, owned: true) }
            .navigationDestination(item: $jumpPath) { PCFileBrowserView(path: $0).helmPushed() }
            .sheet(isPresented: $showTransfers) {
                NavigationStack { TransfersView() }
                    .presentationDetents([.medium, .large])
            }
    }

    private var screen: some View {
        content
            .tint(HelmColor.textPrimary)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let path {
                    FilePathBar(crumbs: Crumb.pc(path), layout: $layout) { jumpPath = $0.path }
                }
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
            .task { if !loaded { await load() } }
            .onChange(of: transfers.uploadsFinished) { _, _ in reload() }
            .onChange(of: ops.finished) { _, _ in reload() }
            .toolbar { toolbar }
    }

    @ViewBuilder private var content: some View {
        if offline && listing == nil && drives.isEmpty {
            offlineState
        } else if path == nil {
            drivesList
        } else {
            FileCollection(entries: visible, layout: layout, loaded: listing != nil, error: error, filter: filter,
                           summary: summary, uploads: uploads, pc: true, opening: sendingPath, dimmed: hiddenPaths,
                           toDrop: { e in Task { await sendToDrop([e]) } }, selection: $selection,
                           retry: { await load() }, open: open, download: { download($0) },
                           delete: { askDelete([$0]) }, menu: { menu($0) })
        }
    }

    private var offlineState: some View {
        ScrollView {
            HelmEmptyState(title: "PC offline",
                           message: "The PC isn't reachable through the tunnel. Files come back when it's online.",
                           systemImage: "desktopcomputer.trianglebadge.exclamationmark") {
                Button { Task { await load() } } label: { Label("Try again", systemImage: "arrow.clockwise") }
                    .buttonStyle(HelmSecondaryButtonStyle())
                    .disabled(loading)
                    .accessibilityIdentifier("pcfiles-retry")
            }
            .frame(maxWidth: .infinity)
            .padding(HelmSpace.lg)
        }
        .helmScreen()
    }

    // MARK: Drives

    private var drivesList: some View {
        List {
            if let error, !drives.isEmpty {
                HelmErrorCard(message: error, retry: { await load() })
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section { driveRows }
            Section {
                NavigationLink { PCFileBrowserView(path: PCPath.defaultHome).helmPushed() } label: {
                    HelmNavRow(title: "Home folder", systemImage: "house", chevron: false)
                }
                NavigationLink { PCFileBrowserView(path: PCPath.defaultUploadDir).helmPushed() } label: {
                    HelmNavRow(title: "Downloads \u{203A} Helm", systemImage: "arrow.down.circle", chevron: false)
                }
            }
            .helmRow()
        }
        .helmScreen()
    }

    @ViewBuilder private var driveRows: some View {
        if drives.isEmpty {
            if let error {
                HelmLoadFailed(message: error, retry: { await load() })
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } else if loaded {
                HelmEmptyState(title: "No drives", message: "The PC reported no drives.", systemImage: "internaldrive")
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(0..<3, id: \.self) { _ in SkeletonRow().helmRow() }
            }
        }
        ForEach(drives) { d in
            NavigationLink { PCFileBrowserView(path: d.name).helmPushed() } label: { driveRow(d) }
                .helmRow()
        }
    }

    private func driveRow(_ d: PCDrive) -> some View {
        let total = d.freeGB + d.usedGB
        return VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmNavRow(title: d.name,
                       subtitle: total > 0 ? String(format: "%.0f GB free of %.0f GB", d.freeGB, total) : nil,
                       systemImage: "internaldrive", chevron: false)
            if total > 0 {
                HelmBar(value: d.usedGB / total, tint: levelTint(d.usedGB / total * 100))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, HelmSpace.xs)
    }

    // MARK: Actions on items

    @ViewBuilder private func menu(_ e: FsEntry) -> some View {
        Button { download(e) } label: {
            Label(e.isDir ? "Download as .zip" : "Download to iPhone", systemImage: "arrow.down.circle")
        }
        Button { Task { await sendToDrop([e]) } } label: { Label("Send to Drop", systemImage: "tray.and.arrow.down") }
        Button { copyPath(e.path) } label: { Label("Copy path", systemImage: "doc.on.doc") }
    }

    private var actions: [FileAction] {
        [
            FileAction(title: "Download", systemImage: "arrow.down.circle") {
                for e in picked { transfers.downloadFromPC(e, api: store.api) }
                endSelection()
            },
            FileAction(title: "Send to Drop", systemImage: "tray.and.arrow.down") {
                let chosen = picked
                endSelection()
                Task { await sendToDrop(chosen) }
            },
            FileAction(title: "Delete", systemImage: "trash", destructive: true) { askDelete(picked) },
        ]
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if selection.isOn {
            SelectionToolbar(selection: $selection, entries: visible)
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if path != nil {
                    SelectButton(selection: $selection)
                        .disabled(visible.isEmpty)
                }
                TransfersButton { showTransfers = true }
                folderMenu
            }
        }
    }

    private var folderMenu: some View {
        Menu {
            Section(path == nil ? "Upload to Downloads \u{203A} Helm" : "Upload here") {
                UploadMenuItems(showPhotos: $showPhotos) { upload($0, owned: $1) }
            }
            if let path {
                Button { newFolderName = ""; showNewFolder = true } label: {
                    Label("New folder", systemImage: "folder.badge.plus")
                }
                Divider()
                Button { copyPath(path) } label: { Label("Copy path", systemImage: "doc.on.doc") }
                Toggle(isOn: $showHidden) { Label("Show hidden files", systemImage: "eye") }
            }
        } label: {
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "plus.circle").foregroundStyle(HelmColor.textPrimary)
            }
        }
        .accessibilityLabel("Upload and folder actions")
        .accessibilityIdentifier("files-add")
    }

    // MARK: Data

    private var title: String {
        guard let path else { return "PC" }
        if let p = listing?.path, p.count <= 3 { return p }
        if path.count <= 3 { return path }
        let last = (path.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }

    private func isHidden(_ e: FsEntry) -> Bool {
        e.name.hasPrefix(".") || (listing?.hidden.contains(e.path) ?? false)
    }

    private var hiddenPaths: Set<String> {
        Set((listing?.entries ?? []).filter { isHidden($0) }.map(\.path))
    }

    private var visible: [FsEntry] {
        let all = listing?.entries ?? []
        let shown = showHidden ? all : all.filter { !isHidden($0) }
        guard !filter.isEmpty else { return shown }
        return all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    private var picked: [FsEntry] {
        guard selection.isOn else { return [] }
        return (listing?.entries ?? []).filter { selection.paths.contains($0.path) }
    }

    private var uploads: [Transfer] {
        guard let path else { return [] }
        return FileActivity.uploads(into: path, pc: true)
    }

    private var summary: String? {
        (listing?.entries ?? []).summary(hidden: showHidden ? 0 : hiddenPaths.count)
    }

    private func reload() {
        if path != nil { Task { await load() } }
    }

    private func load() async {
        // Asked again mid-load (an upload finished, say): run once more after.
        if loading { reloadPending = true; return }
        loading = true
        defer {
            loading = false
            if reloadPending { reloadPending = false; Task { await load() } }
        }
        do {
            if let path {
                let l = try await store.api.pcList(path)
                withHelmAnimation(HelmMotion.gentle) { listing = l }
            } else {
                let d = try await store.api.pcDrives()
                withHelmAnimation(HelmMotion.gentle) { drives = d }
            }
            offline = false
            error = nil
            loaded = true
        } catch is CancellationError {
        } catch {
            offline = error.isPCOffline
            self.error = message(error)
            loaded = true
        }
    }

    private func message(_ error: Error) -> String {
        if error.isPCOffline { return "The PC is offline." }
        if (error as? APIError)?.statusCode == 404 { return "No such folder on the PC." }
        return APIClient.describe(error)
    }

    private func open(_ e: FsEntry) {
        if e.isDir { jumpPath = e.path } else { download(e) }
    }

    private func copyPath(_ p: String) {
        UIPasteboard.general.string = p
        HelmToast.success("Path copied")
    }

    private func endSelection() {
        withHelmAnimation(HelmMotion.snappy) { selection.end() }
    }

    private func download(_ e: FsEntry) {
        transfers.downloadFromPC(e, api: store.api)
        Haptics.tap()
    }

    private func sendToDrop(_ entries: [FsEntry]) async {
        guard sendingPath == nil else { return HelmToast.info("Still sending the last one to Drop") }
        defer { sendingPath = nil }
        var sent = 0
        for e in entries {
            sendingPath = e.path
            do {
                _ = try await store.api.pcToDrop(e.path)
                sent += 1
            } catch {
                HelmToast.error(error.isPCOffline ? "The PC is offline." : "\(e.name): \(APIClient.describe(error))")
                return
            }
        }
        guard let first = entries.first else { return }
        HelmToast.success(sent == 1 ? "\(first.name) is in Drop" : "\(sent) items are in Drop")
    }

    private func askDelete(_ entries: [FsEntry]) {
        guard let first = entries.first else { return }
        let one = entries.count == 1
        let what = one ? "\u{201C}\(first.name)\u{201D}" : "\(entries.count) items"
        confirm = HelmConfirm(title: "Move \(what) to the Recycle Bin?",
                              message: one ? "It goes to the PC's Recycle Bin and can be restored there."
                                           : "They go to the PC's Recycle Bin and can be restored there.",
                              button: "Delete") {
            endSelection()
            ops.run(.delete, entries, pc: true, api: store.api)
        }
    }

    private func makeFolder() {
        guard let path else { return }
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        guard !name.contains("/"), !name.contains("\\") else {
            return HelmToast.error("A name can't contain / or \\")
        }
        Task {
            do {
                _ = try await store.api.pcMkdir(FsPath.join(path, name))
                HelmToast.success("Created \(name)")
                await load()
            } catch {
                HelmToast.error(message(error))
            }
        }
    }

    private func upload(_ urls: [URL], owned: Bool) {
        guard !urls.isEmpty else { return }
        transfers.uploadToPC(urls, dir: path, api: store.api, ownedTemp: owned)
        // The drive list has no folder to show the progress in.
        if path == nil { showTransfers = true }
    }
}
