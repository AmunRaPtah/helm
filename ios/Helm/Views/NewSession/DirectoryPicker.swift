import SwiftUI

struct DirectoryPicker: View {
    @Binding var selection: String
    var startPath: String = "/root/projects"
    /// Browse the Windows PC (paths like "C:/Users/ennyo") instead of the box.
    var pc: Bool = false
    var prompt = "Use this folder"
    /// Shows Cancel, for when nothing pushed this screen.
    var inSheet = false
    /// Only folders picked for a new chat belong in its recents.
    var remembers = false
    /// Called with the chosen folder, before the picker closes.
    var onChoose: ((String) -> Void)? = nil

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var listing: DirListing?
    @State private var error: String?
    @State private var loading = false
    @State private var filter = ""
    /// Folders visited before this one, oldest first.
    @State private var trail: [String] = []
    @State private var failedPath: String?

    var body: some View {
        List {
            if showsRecents { recentSection }
            folderSection
        }
        .helmScreen()
        .tint(HelmColor.textPrimary)
        .refreshable {
            guard !path.isEmpty else { return }
            await load(path)
        }
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Filter")
        .safeAreaInset(edge: .top, spacing: 0) { pathBar }
        .safeAreaInset(edge: .bottom) { useButton }
        .navigationTitle((path as NSString).lastPathComponent.isEmpty ? "/" : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(!trail.isEmpty)
        .toolbar { navigation }
        .task {
            guard listing == nil else { return }
            let fits = pc ? PCPath.isWindows(selection) : selection.hasPrefix("/")
            await load(fits ? selection : startPath)
        }
    }

    // MARK: Parts

    /// Back returns to the folder shown before; only from the first one does it leave.
    @ToolbarContentBuilder private var navigation: some ToolbarContent {
        if !trail.isEmpty {
            ToolbarItem(placement: .topBarLeading) {
                Button { goBack() } label: {
                    Image(systemName: "chevron.left")
                        .fontWeight(.semibold)
                        .foregroundStyle(HelmColor.textPrimary)
                }
                .disabled(loading)
                .accessibilityLabel("Back")
                .accessibilityIdentifier("picker-back")
            }
        }
        if inSheet {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Cancel") { dismiss() }
                    .foregroundStyle(HelmColor.textPrimary)
                    .accessibilityIdentifier("picker-cancel")
            }
        }
    }

    private var pathBar: some View {
        HStack(spacing: HelmSpace.sm) {
            if pc { HelmTag(text: "PC", systemImage: "desktopcomputer") }
            BreadcrumbBar(crumbs: pc ? Crumb.pc(path) : Crumb.box(path)) { go(to: $0.path) }
            // PC listings take a few seconds over the tunnel.
            if loading && listing != nil { ProgressView().controlSize(.mini) }
        }
        .padding(.horizontal, HelmSpace.lg)
        .background(HelmColor.bg)
        .overlay(alignment: .bottom) { Rectangle().fill(HelmColor.line).frame(height: 1) }
    }

    private var useButton: some View {
        Button { choose(path) } label: {
            Label(prompt, systemImage: "checkmark")
        }
        .buttonStyle(HelmPrimaryButtonStyle())
        .padding(.horizontal, HelmSpace.lg)
        .padding(.bottom, HelmSpace.sm)
        .disabled(path.isEmpty)
        .accessibilityIdentifier("picker-use")
    }

    private var showsRecents: Bool {
        (path == startPath || listing == nil) && !recents.isEmpty && filter.isEmpty
    }

    private var recentSection: some View {
        Section {
            ForEach(recents, id: \.self) { r in
                Button { choose(r) } label: {
                    HelmNavRow(title: (r as NSString).lastPathComponent, subtitle: r,
                               systemImage: "clock.arrow.circlepath", chevron: false)
                }
                .buttonStyle(.pressable)
            }
        } header: {
            HelmSectionHeader(title: "Recent")
        }
        .helmRow()
    }

    private var folderSection: some View {
        Section {
            if let up = upPath {
                Button { go(to: up) } label: {
                    HelmNavRow(title: "..", systemImage: "arrow.turn.left.up", chevron: false)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Folder above")
            }
            states
            ForEach(visible) { e in
                Button { go(to: join(path, e.name)) } label: {
                    HelmNavRow(title: e.name, systemImage: "folder")
                }
                .buttonStyle(.pressable)
            }
        } header: {
            HelmSectionHeader(title: "Folders")
        }
        .helmRow()
    }

    @ViewBuilder private var states: some View {
        if let error {
            if listing == nil {
                HelmLoadFailed(message: error, retry: { await load(path) })
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } else {
                HelmErrorCard(message: error, retry: { await load(failedPath ?? path) })
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        } else if listing == nil {
            ForEach(0..<6, id: \.self) { _ in SkeletonRow() }
        } else if visible.isEmpty {
            HelmEmptyState(title: filter.isEmpty ? "No subfolders" : "No matches",
                           message: filter.isEmpty ? "You can still use this folder."
                                                   : "Nothing here matches \u{201C}\(filter)\u{201D}.",
                           systemImage: "folder")
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
    }

    // MARK: Moving around

    private func go(to p: String) {
        guard !loading else { return }
        Haptics.tap()
        let from = path
        Task {
            if await load(p), !from.isEmpty, from != path { trail.append(from) }
        }
    }

    private func goBack() {
        guard !loading, let last = trail.last else { return }
        Haptics.tap()
        Task {
            await load(last)
            // Dropped even if it failed: a folder that is gone must not trap Back.
            _ = trail.popLast()
        }
    }

    /// Recent folders on the same machine as this picker.
    private var recents: [String] {
        Recents.all.filter { PCPath.isWindows($0) == pc }
    }

    /// The folder above: the server's `parent` when it sends one (PC listings),
    /// else split the path. nil at a root.
    private var upPath: String? {
        if let p = listing?.parent, !p.isEmpty, p != path { return p }
        if pc || PCPath.isWindows(path) { return PCPath.parent(path) }
        return path == "/" || path.isEmpty ? nil : parent(of: path)
    }

    private var visible: [DirEntry] {
        let all = listing?.entries ?? []
        let shown = all.filter { !$0.name.hasPrefix(".") || filter.hasPrefix(".") }
        guard !filter.isEmpty else { return shown }
        return all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    @discardableResult
    private func load(_ p: String) async -> Bool {
        loading = true
        defer { loading = false }
        do {
            let l = try await store.api.dirs(p)
            listing = l
            path = l.path
            error = nil
            failedPath = nil
            filter = ""
            return true
        } catch is CancellationError {
            return false
        } catch {
            failedPath = p
            if listing == nil { path = p }
            if error.isPCOffline {
                self.error = "The PC is offline. Folders can't be listed until it's back."
            } else if pc, (error as? APIError)?.statusCode == 404 {
                self.error = "No such folder on the PC."
            } else {
                self.error = APIClient.describe(error)
            }
            return false
        }
    }

    private func choose(_ p: String) {
        selection = p
        if remembers { Recents.add(p) }
        Haptics.tap()
        onChoose?(p)
        dismiss()
    }

    private func parent(of p: String) -> String {
        let parent = (p as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    private func join(_ base: String, _ name: String) -> String {
        base.hasSuffix("/") ? base + name : base + "/" + name
    }
}
