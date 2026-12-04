import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Browses the Windows PC. With no path it lists the drives (GET /pc/drives),
/// otherwise a folder (GET /pc/fs/list). Download to the phone (Files > Helm,
/// share sheet from Transfers), upload from Files or Photos, new folder,
/// delete to the Recycle Bin, and send to Drop. Every call is slow (~2-5 s).
struct PCFileBrowserView: View {
    var path: String? = nil

    @Environment(AppStore.self) private var store
    @State private var transfers = Transfers.shared
    @AppStorage("helm.pcfiles.showHidden") private var showHidden = false

    @State private var listing: PCListing?
    @State private var drives: [PCDrive] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var offline = false
    @State private var error: String?
    @State private var toast: String?
    @State private var filter = ""

    @State private var importFolders = false
    @State private var showImporter = false
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []

    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var deleting: FsEntry?
    @State private var busyPath: String?
    @State private var showTransfers = false

    var body: some View {
        List {
            if offline {
                HelmEmptyState(title: "PC offline",
                               message: "The PC isn't reachable through the tunnel. Files come back when it's online.",
                               systemImage: "desktopcomputer.trianglebadge.exclamationmark") {
                    Button { Task { await load() } } label: { Label("Try again", systemImage: "arrow.clockwise") }
                        .buttonStyle(HelmSecondaryButtonStyle(tint: HelmColor.lime))
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                if let error {
                    Label {
                        Text(error).font(HelmFont.mono(.caption))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .font(.footnote)
                    .foregroundStyle(HelmColor.red)
                    .listRowBackground(HelmColor.red.opacity(0.08))
                }
                if let toast {
                    Label(toast, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(HelmColor.lime)
                        .helmRow()
                }
                if !loaded {
                    ForEach(0..<8, id: \.self) { _ in SkeletonRow().helmRow() }
                }
                if path == nil {
                    drivesSection
                } else if let listing {
                    if visible.isEmpty {
                        HelmEmptyState(title: filter.isEmpty ? "Empty folder" : "No matches",
                                       message: filter.isEmpty ? "Upload files or photos with the + menu." : "Nothing here matches \u{201C}\(filter)\u{201D}.",
                                       systemImage: filter.isEmpty ? "folder" : "magnifyingglass")
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(visible) { e in
                        row(e).helmRow()
                    }
                    if !listing.entries.isEmpty {
                        Text(summary(listing))
                            .font(HelmFont.mono(.caption2))
                            .foregroundStyle(HelmColor.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            }
        }
        .helmScreen()
        .tint(HelmColor.lime)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .automatic))
        .refreshable { await load() }
        .task { if !loaded { await load() } }
        .onChange(of: transfers.uploadsFinished) { _, _ in
            if path != nil { Task { await load() } }
        }
        .toolbar { toolbar }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: importFolders ? [.folder] : [.item],
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            transfers.uploadToPC(urls, dir: path, api: store.api)
            showTransfers = true
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 50,
                      matching: .any(of: [.images, .videos]))
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await uploadPhotos(items) }
        }
        .alert("New folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { Task { await makeFolder() } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(deleting.map { "Move \u{201C}\($0.name)\u{201D} to the Recycle Bin?" } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let e = deleting { Task { await delete(e) } }
            }
        } message: {
            Text("It goes to the PC's Recycle Bin and can be restored there.")
        }
        .sheet(isPresented: $showTransfers) {
            NavigationStack { TransfersView() }
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: Drives

    @ViewBuilder private var drivesSection: some View {
        if loaded && drives.isEmpty && error == nil {
            HelmEmptyState(title: "No drives", message: "The PC reported no drives.", systemImage: "internaldrive")
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
        ForEach(drives) { d in
            NavigationLink { PCFileBrowserView(path: d.name) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: HelmSpace.md) {
                        Image(systemName: "internaldrive")
                            .font(.system(size: 17))
                            .foregroundStyle(HelmColor.lime.opacity(0.75))
                            .frame(width: 34, height: 34)
                            .background(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).fill(Color.white.opacity(0.04)))
                        Text(d.name)
                            .font(HelmFont.mono(.body, weight: .semibold))
                            .foregroundStyle(HelmColor.textPrimary)
                        Spacer()
                    }
                    let total = d.freeGB + d.usedGB
                    if total > 0 {
                        Meter(label: d.name, value: d.usedGB, limit: total,
                              text: String(format: "%.0f GB free of %.0f GB", d.freeGB, total),
                              tint: levelTint(d.usedGB / total * 100))
                    }
                }
                .padding(.vertical, 4)
            }
            .helmRow()
        }
        NavigationLink { PCFileBrowserView(path: PCPath.defaultHome) } label: {
            Label("Home folder", systemImage: "house")
        }
        .helmRow()
        NavigationLink { PCFileBrowserView(path: PCPath.defaultUploadDir) } label: {
            Label("Downloads \u{203A} Helm", systemImage: "arrow.down.circle")
        }
        .helmRow()
    }

    // MARK: Rows

    @ViewBuilder private func row(_ e: FsEntry) -> some View {
        Group {
            if e.isDir {
                NavigationLink { PCFileBrowserView(path: e.path) } label: { label(e) }
            } else {
                Button { download(e) } label: { label(e) }
                    .foregroundStyle(HelmColor.textPrimary)
            }
        }
        .contextMenu { menu(e) }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deleting = e } label: { Label("Delete", systemImage: "trash") }
                .tint(HelmColor.red)
        }
        .swipeActions(edge: .leading) {
            Button { download(e) } label: { Label("Download", systemImage: "arrow.down.circle") }
                .tint(HelmColor.limeDeep)
            Button { Task { await sendToDrop(e) } } label: { Label("To Drop", systemImage: "tray.and.arrow.down") }
                .tint(HelmColor.amber)
        }
    }

    private func label(_ e: FsEntry) -> some View {
        HStack(spacing: HelmSpace.md) {
            Image(systemName: e.isDir ? "folder.fill" : PickedFile.icon(for: e.name))
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(e.isDir ? HelmColor.lime.opacity(0.75) : HelmColor.textSecondary)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).fill(Color.white.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).strokeBorder(HelmColor.hairline, lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 3) {
                Text(e.name)
                    .font(HelmFont.body)
                    .foregroundStyle(isHidden(e) ? HelmColor.textSecondary : HelmColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(e.isDir ? e.mtime.formatted(.relative(presentation: .named))
                             : "\(e.sizeText) \u{00B7} \(e.mtime.formatted(.relative(presentation: .named)))")
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(HelmColor.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if busyPath == e.path {
                ProgressView().controlSize(.small).tint(HelmColor.lime)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func menu(_ e: FsEntry) -> some View {
        Button { download(e) } label: {
            Label(e.isDir ? "Download as .zip" : "Download to iPhone", systemImage: "arrow.down.circle")
        }
        Button { Task { await sendToDrop(e) } } label: { Label("Send to Drop", systemImage: "tray.and.arrow.down") }
        Button { UIPasteboard.general.string = e.path } label: { Label("Copy path", systemImage: "doc.on.doc") }
        Button(role: .destructive) { deleting = e } label: { Label("Delete", systemImage: "trash") }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Haptics.tap()
                showTransfers = true
            } label: {
                Image(systemName: transfers.activeCount > 0 ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down.circle")
                    .overlay(alignment: .topTrailing) {
                        if transfers.activeCount > 0 {
                            Text("\(transfers.activeCount)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(HelmColor.onLime)
                                .padding(3)
                                .frame(minWidth: 15)
                                .background(Circle().fill(HelmColor.lime))
                                .offset(x: 8, y: -8)
                        }
                    }
            }
            .accessibilityLabel("Transfers")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Section(path == nil ? "Upload to Downloads \u{203A} Helm" : "Upload here") {
                    Button { importFolders = false; showImporter = true } label: {
                        Label("Files", systemImage: "doc.badge.plus")
                    }
                    Button { importFolders = true; showImporter = true } label: {
                        Label("Folder", systemImage: "folder.badge.plus")
                    }
                    Button { showPhotos = true } label: {
                        Label("Photos or videos", systemImage: "photo.on.rectangle")
                    }
                }
                if let path {
                    Button { newFolderName = ""; showNewFolder = true } label: {
                        Label("New folder", systemImage: "folder.badge.plus")
                    }
                    Divider()
                    Button { UIPasteboard.general.string = path } label: { Label("Copy path", systemImage: "doc.on.doc") }
                    Toggle(isOn: $showHidden) { Label("Show hidden files", systemImage: "eye") }
                }
            } label: {
                if loading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "plus.circle")
                }
            }
            .accessibilityLabel("Upload and folder actions")
        }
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

    private var visible: [FsEntry] {
        let all = listing?.entries ?? []
        let shown = showHidden ? all : all.filter { !isHidden($0) }
        guard !filter.isEmpty else { return shown }
        return all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    private func summary(_ l: PCListing) -> String {
        let dirs = l.entries.filter(\.isDir).count
        let files = l.entries.count - dirs
        let bytes = l.entries.reduce(Int64(0)) { $0 + $1.size }
        var s = "\(dirs) folder\(dirs == 1 ? "" : "s"), \(files) file\(files == 1 ? "" : "s")"
        if files > 0 { s += " \u{00B7} " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        let hidden = l.entries.filter { isHidden($0) }.count
        if !showHidden && hidden > 0 { s += " \u{00B7} \(hidden) hidden" }
        return s
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            if let path {
                let l = try await store.api.pcList(path)
                withAnimation(HelmMotion.gentle) { listing = l }
            } else {
                let d = try await store.api.pcDrives()
                withAnimation(HelmMotion.gentle) { drives = d }
            }
            offline = false
            error = nil
            loaded = true
        } catch is CancellationError {
        } catch {
            if error.isPCOffline {
                offline = true
            } else if (error as? APIError)?.statusCode == 404 {
                self.error = "No such folder on the PC."
            } else {
                self.error = APIClient.describe(error)
            }
            loaded = true
        }
    }

    private func download(_ e: FsEntry) {
        transfers.downloadFromPC(e, api: store.api)
        Haptics.tap()
        showTransfers = true
    }

    private func sendToDrop(_ e: FsEntry) async {
        guard busyPath == nil else { return }
        busyPath = e.path
        defer { busyPath = nil }
        do {
            _ = try await store.api.pcToDrop(e.path)
            Haptics.send()
            showToast("\(e.name) is in Drop")
        } catch {
            self.error = error.isPCOffline ? "The PC is offline." : "\(e.name): \(APIClient.describe(error))"
            Haptics.warning()
        }
    }

    private func makeFolder() async {
        guard let path else { return }
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\") else { return }
        do {
            _ = try await store.api.pcMkdir(FsPath.join(path, name))
            await load()
        } catch {
            self.error = APIClient.describe(error)
        }
    }

    private func delete(_ e: FsEntry) async {
        deleting = nil
        busyPath = e.path
        defer { busyPath = nil }
        do {
            try await store.api.pcDelete(e.path)
            Haptics.tap()
            showToast("\(e.name) moved to the Recycle Bin")
            await load()
        } catch {
            self.error = APIClient.describe(error)
            Haptics.warning()
        }
    }

    private func uploadPhotos(_ items: [PhotosPickerItem]) async {
        var urls: [URL] = []
        var failed = 0
        for item in items {
            if let f = try? await item.loadTransferable(type: PhotoFile.self) { urls.append(f.url) } else { failed += 1 }
        }
        if failed > 0 { error = "\(failed) item\(failed == 1 ? "" : "s") couldn't be loaded from Photos" }
        guard !urls.isEmpty else { return }
        transfers.uploadToPC(urls, dir: path, api: store.api, ownedTemp: true)
        showTransfers = true
    }

    private func showToast(_ s: String) {
        withAnimation(HelmMotion.gentle) { toast = s }
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            withAnimation(HelmMotion.gentle) { toast = nil }
        }
    }
}
