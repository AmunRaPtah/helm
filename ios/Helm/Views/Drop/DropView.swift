import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Drop: a chat with your box. Send photos, files and notes from the phone; anything
/// the box sends (`helm-send file`) shows up here to tap, preview and keep.
/// A folder Drop can open from its toolbar menu.
enum DropFolder: Hashable, Identifiable {
    case box, phone
    var id: Self { self }
}

struct DropView: View {
    @Environment(AppStore.self) private var store
    @State private var drop = DropStore.shared
    @State private var draft = ""
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var previewURL: URL?
    @State private var confirmDelete: DropItem?
    @State private var savingToPC: Int?
    @State private var pcResult: String?
    @State private var dropTargeted = false
    @State private var folder: DropFolder?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            thread
            .safeAreaInset(edge: .bottom) { composer }
            .helmTabRoot(HelmTab.drop)
            .safeAreaInset(edge: .top) { errorBanner }
            .background(HelmBackground())
            .navigationTitle("Drop")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // Buttons + navigationDestination, not NavigationLinks inside a Menu:
                    // links in a toolbar Menu pushed unreliably and could leave the
                    // pushed folder without a working Back.
                    Menu {
                        Button { folder = .box } label: {
                            Label("Box folder (\(drop.boxDir))", systemImage: "server.rack")
                        }
                        Button { folder = .phone } label: {
                            Label("On this iPhone", systemImage: "iphone")
                        }
                    } label: {
                        Image(systemName: "folder")
                    }
                    .accessibilityLabel("Drop folders")
                }
            }
            .navigationDestination(item: $folder) { f in
                Group {
                    switch f {
                    case .box: FileBrowserView(path: drop.boxDir)
                    case .phone: PhoneFilesView(url: DropStore.phoneDir)
                    }
                }
                .helmPushed()
            }
            .tint(HelmColor.lime)
            .quickLookPreview($previewURL)
            .alert("Save to PC", isPresented: Binding(get: { pcResult != nil }, set: { if !$0 { pcResult = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(pcResult ?? "")
            }
            .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 50,
                          matching: .any(of: [.images, .videos]))
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                photoItems = []
                Task { await sendPhotos(items) }
            }
            .confirmationDialog("Delete", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                                presenting: confirmDelete) { item in
                Button("Remove from Drop") { Task { await drop.delete(item, everywhere: false) } }
                if item.kind == .file {
                    Button("Delete file on box and phone", role: .destructive) { Task { await drop.delete(item, everywhere: true) } }
                }
            } message: { item in
                Text(item.kind == .file ? "Removing keeps the file in \(drop.boxDir). Deleting moves it to the box trash." : "Remove this note?")
            }
            .onAppear { drop.isVisible = true }
            .onDisappear { drop.isVisible = false }
            .refreshable { await drop.refresh() }
        }
    }

    // MARK: Thread

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: HelmSpace.sm) {
                    if drop.loaded && drop.items.isEmpty && drop.pending.isEmpty {
                        HelmEmptyState(title: "Nothing dropped yet",
                                       message: "Send photos, files or notes to the box with +. On the box, run helm-send <file> to send something here.",
                                       systemImage: "paperplane") { EmptyView() }
                            .padding(.top, 80)
                    }
                    ForEach(Array(drop.items.enumerated()), id: \.element.id) { i, item in
                        if i == 0 || !Calendar.current.isDate(item.date, inSameDayAs: drop.items[i - 1].date) {
                            dayChip(item.date)
                        }
                        bubble(item).id("i\(item.id)")
                    }
                    ForEach(drop.pending) { p in
                        pendingBubble(p).id(p.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, HelmSpace.md)
                .padding(.vertical, HelmSpace.sm)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            // Drag files or photos in from another app (iPad split view, or iPhone drag across apps).
            .dropDestination(for: PhotoFile.self) { files, _ in
                sendFiles(files.map(\.url), owned: true)
                return !files.isEmpty
            } isTargeted: { dropTargeted = $0 }
            .overlay { dropOverlay }
            .animation(HelmMotion.animation(), value: dropTargeted)
            .onChange(of: drop.items.count + drop.pending.count) { _, _ in
                withAnimation(HelmMotion.animation()) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var dropOverlay: some View {
        if dropTargeted {
            RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous)
                .strokeBorder(HelmColor.lime, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .background(HelmColor.lime.opacity(0.06), in: RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous))
                .overlay {
                    Label("Drop to send to the box", systemImage: "arrow.down.doc")
                        .font(.headline)
                        .foregroundStyle(HelmColor.lime)
                }
                .padding(HelmSpace.md)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    @ViewBuilder private var errorBanner: some View {
        if let e = drop.error {
            HStack(spacing: HelmSpace.sm) {
                Label(e, systemImage: "exclamationmark.triangle")
                    .lineLimit(3)
                Spacer(minLength: 0)
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(HelmColor.textSecondary)
            }
            .font(.footnote)
            .foregroundStyle(HelmColor.danger)
            .padding(.horizontal, HelmSpace.md)
            .padding(.vertical, HelmSpace.sm)
            .frame(maxWidth: .infinity)
            .background { HelmChrome() }
            .contentShape(Rectangle())
            .onTapGesture { drop.error = nil }
            .accessibilityHint("Tap to dismiss")
        }
    }

    // MARK: Composer

    private var composer: some View {
        HStack(alignment: .bottom, spacing: HelmSpace.sm) {
            Menu {
                Button { showPhotos = true } label: { Label("Photos & videos", systemImage: "photo.on.rectangle") }
                Button { DocumentPicker.pickFiles { sendFiles($0, owned: true) } } label: { Label("Files", systemImage: "folder") }
                Button { paste() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
            } label: {
                Image(systemName: "plus")
                    .font(.system(.body, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(HelmColor.fill, in: Circle())
                    .foregroundStyle(HelmColor.textSecondary)
            }
            .accessibilityLabel("Attach")

            TextField("Note to the box", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .padding(.horizontal, 14)
                .padding(.vertical, HelmSpace.sm)
                .frame(minHeight: 36)
                .background(HelmColor.surface, in: RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous).strokeBorder(HelmColor.line))

            Button {
                drop.sendNote(draft)
                draft = ""
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(.callout, weight: .bold))
                    .frame(width: 36, height: 36)
                    .background(canSend ? HelmColor.lime : HelmColor.fill, in: Circle())
                    .foregroundStyle(canSend ? HelmColor.onLime : HelmColor.muted)
            }
            .disabled(!canSend)
            .accessibilityLabel("Send note")
        }
        .padding(.horizontal, HelmSpace.md)
        .padding(.vertical, HelmSpace.sm)
        .background { HelmChrome() }
    }

    /// Clipboard into the thread: an image is sent as a file, text lands in the draft.
    private func paste() {
        let pb = UIPasteboard.general
        if pb.hasImages, let image = pb.image, let data = image.jpegData(compressionQuality: 0.92) {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("in-\(UUID().uuidString)", isDirectory: true)
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = f.string(from: Date())
            let url = dir.appendingPathComponent("Pasted-\(stamp).jpg")
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: url)
                sendFiles([url], owned: true)
            } catch {
                drop.error = "Couldn't paste the image: \(error.localizedDescription)"
            }
        } else if pb.hasStrings, let text = pb.string, !text.isEmpty {
            draft += draft.isEmpty ? text : "\n" + text
            focused = true
        } else {
            drop.error = "Nothing to paste"
            Haptics.warning()
        }
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func sendFiles(_ urls: [URL], owned: Bool) {
        guard !urls.isEmpty else { return }
        // A typed draft rides along as the caption of the last file, like Telegram.
        let caption = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        drop.send(urls, owned: owned, caption: caption)
    }

    private func sendPhotos(_ items: [PhotosPickerItem]) async {
        var urls: [URL] = []
        for item in items {
            if let f = try? await item.loadTransferable(type: PhotoFile.self) { urls.append(f.url) }
        }
        if urls.count < items.count { drop.error = "\(items.count - urls.count) item(s) couldn't be loaded from Photos" }
        sendFiles(urls, owned: true)
    }

    // MARK: Bubbles

    private func bubble(_ item: DropItem) -> some View {
        let mine = item.sender == .phone
        return HStack {
            if mine { Spacer(minLength: 48) }
            VStack(alignment: mine ? .trailing : .leading, spacing: HelmSpace.xs) {
                VStack(alignment: .leading, spacing: 6) {
                    if item.kind == .file { fileCard(item) }
                    if !item.text.isEmpty {
                        Text(item.text)
                            .font(HelmFont.body)
                            .foregroundStyle(HelmColor.textPrimary)
                            .textSelection(.enabled)
                    }
                }
                .padding(10)
                .background(mine ? HelmColor.raised : HelmColor.surface,
                            in: RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous)
                    .strokeBorder(HelmColor.line, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: HelmRadius.card))
                .onTapGesture { open(item) }
                .contextMenu { menu(item) }
                Text(footer(item))
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(HelmColor.muted)
            }
            if !mine { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder private func fileCard(_ item: DropItem) -> some View {
        let local = drop.localURL(item)
        if let local, UTType(filenameExtension: local.pathExtension)?.conforms(to: .image) == true {
            DropThumbnail(url: local)
        }
        HStack(spacing: HelmSpace.md) {
            ZStack {
                RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous)
                    .fill(HelmColor.fill)
                    .frame(width: 40, height: 40)
                if drop.downloading.contains(item.id) {
                    ProgressView().controlSize(.small).tint(HelmColor.lime)
                } else {
                    Image(systemName: local != nil ? icon(for: item) : (item.exists ? "arrow.down" : "questionmark"))
                        .font(.system(.callout, weight: .semibold))
                        .foregroundStyle(local != nil ? HelmColor.textSecondary : HelmColor.lime)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.localName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(status(item, local: local))
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(drop.downloadErrors[item.id] != nil ? HelmColor.danger : HelmColor.muted)
                    .lineLimit(2)
            }
        }
    }

    private func status(_ item: DropItem, local: URL?) -> String {
        if let e = drop.downloadErrors[item.id] { return e + " \u{00B7} tap to retry" }
        if !item.exists && local == nil { return "No longer on the box" }
        if drop.downloading.contains(item.id) { return "\(item.sizeText) \u{00B7} downloading\u{2026}" }
        return item.sizeText + (local == nil ? " \u{00B7} tap to download" : "")
    }

    private func icon(for item: DropItem) -> String {
        if item.isDir { return "doc.zipper" }
        guard let t = UTType(filenameExtension: (item.name as NSString).pathExtension) else { return "doc" }
        if t.conforms(to: .image) { return "photo" }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return "film" }
        if t.conforms(to: .audio) { return "waveform" }
        if t.conforms(to: .pdf) { return "doc.richtext" }
        if t.conforms(to: .archive) { return "doc.zipper" }
        if t.conforms(to: .sourceCode) || t.conforms(to: .text) { return "doc.text" }
        return "doc"
    }

    private func open(_ item: DropItem) {
        guard item.kind == .file else { return }
        Haptics.tap()
        if let u = drop.localURL(item) {
            previewURL = u
        } else if item.exists {
            drop.download(item) { previewURL = $0 }
        }
    }

    private func footer(_ item: DropItem) -> String {
        var s = senderPrefix(item) + item.date.formatted(date: .omitted, time: .shortened)
        if savingToPC == item.id { s += " \u{00B7} saving to PC\u{2026}" }
        return s
    }

    private func dayChip(_ date: Date) -> some View {
        let cal = Calendar.current
        let label = cal.isDateInToday(date) ? "Today"
            : cal.isDateInYesterday(date) ? "Yesterday"
            : cal.isDate(date, equalTo: .now, toGranularity: .year)
                ? date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
                : date.formatted(.dateTime.day().month(.abbreviated).year())
        return Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(HelmColor.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, HelmSpace.xs)
            .background(HelmColor.surface.opacity(0.9), in: Capsule())
            .overlay(Capsule().strokeBorder(HelmColor.line, lineWidth: 1))
            .frame(maxWidth: .infinity)
            .padding(.vertical, HelmSpace.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private func senderPrefix(_ item: DropItem) -> String {
        switch item.sender {
        case .phone: return ""
        case .box: return "box \u{00B7} "
        case .pc: return "PC \u{00B7} "
        }
    }

    /// POST /pc/send {drop_id}: the box pushes the Drop file to the PC's Downloads/Helm.
    private func saveToPC(_ item: DropItem) async {
        guard savingToPC == nil else { return }
        savingToPC = item.id
        defer { savingToPC = nil }
        do {
            let p = try await store.api.pcSendDrop(item.id)
            Haptics.send()
            pcResult = "\(item.name) is on the PC at\n\(p)"
        } catch {
            Haptics.warning()
            pcResult = error.isPCOffline ? "The PC is offline. Try again when it's back."
                                         : "Couldn't save \(item.name): \(APIClient.describe(error))"
        }
    }

    @ViewBuilder private func menu(_ item: DropItem) -> some View {
        if item.kind == .file {
            if let u = drop.localURL(item) {
                Button { previewURL = u } label: { Label("Open", systemImage: "eye") }
                ShareLink(item: u) { Label("Share / Save", systemImage: "square.and.arrow.up") }
            } else if item.exists {
                Button { drop.download(item) } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
            if item.exists {
                Button { Task { await saveToPC(item) } } label: {
                    Label(savingToPC == item.id ? "Saving to PC\u{2026}" : "Save to PC", systemImage: "desktopcomputer")
                }
                .disabled(savingToPC != nil)
            }
            if let p = item.path {
                Button { UIPasteboard.general.string = p } label: { Label("Copy box path", systemImage: "doc.on.doc") }
            }
        }
        if !item.text.isEmpty {
            Button { UIPasteboard.general.string = item.text } label: { Label("Copy text", systemImage: "text.quote") }
        }
        Button(role: .destructive) { confirmDelete = item } label: { Label("Delete\u{2026}", systemImage: "trash") }
    }

    private func progressText(_ p: DropStore.Pending) -> String {
        guard p.file != nil, p.size > 0 else { return "Sending\u{2026}" }
        let done = min(p.sent, p.size)
        if done >= p.size { return "Finishing\u{2026}" }
        let pct = Int((Double(done) / Double(p.size) * 100).rounded())
        return "\(ByteCountFormatter.string(fromByteCount: done, countStyle: .file)) of "
            + "\(ByteCountFormatter.string(fromByteCount: p.size, countStyle: .file)) \u{00B7} \(pct)%"
    }

    private func pendingBubble(_ p: DropStore.Pending) -> some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: HelmSpace.xs) {
                VStack(alignment: .leading, spacing: 6) {
                    if p.file != nil {
                        HStack(spacing: HelmSpace.md) {
                            Image(systemName: p.error == nil ? "arrow.up" : "exclamationmark.triangle.fill")
                                .foregroundStyle(p.error == nil ? HelmColor.lime : HelmColor.danger)
                                .frame(width: 40, height: 40)
                                .background(HelmColor.fill, in: RoundedRectangle(cornerRadius: HelmRadius.chip))
                            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                                Text(p.name).font(.subheadline.weight(.medium)).foregroundStyle(HelmColor.textPrimary).lineLimit(1)
                                if p.error == nil && p.size > 0 {
                                    ProgressView(value: min(1, Double(p.sent) / Double(p.size))).tint(HelmColor.lime)
                                }
                            }
                        }
                    }
                    if !p.text.isEmpty {
                        Text(p.text).font(HelmFont.body).foregroundStyle(HelmColor.textPrimary)
                    }
                }
                .padding(10)
                .background(HelmColor.lime.opacity(0.08), in: RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous))
                .opacity(p.error == nil ? 0.7 : 1)
                .contextMenu {
                    if p.error != nil {
                        Button { drop.retry(p) } label: { Label("Retry", systemImage: "arrow.clockwise") }
                    }
                    Button(role: .destructive) { drop.discard(p) } label: { Label("Discard", systemImage: "xmark") }
                }
                .onTapGesture { if p.error != nil { drop.retry(p) } }
                Text(p.error.map { "Failed: \($0) \u{00B7} tap to retry" } ?? progressText(p))
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(p.error == nil ? HelmColor.muted : HelmColor.danger)
                    .lineLimit(2)
            }
        }
    }
}

/// Downscaled preview of an image that's already on the phone.
private struct DropThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: 240, maxHeight: 240)
                    .clipShape(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous))
            }
        }
        .task(id: url) {
            let u = url
            image = await Task.detached {
                UIImage(contentsOfFile: u.path)?.preparingThumbnail(of: CGSize(width: 480, height: 480))
            }.value
        }
    }
}
