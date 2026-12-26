import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @Bindable var model: ChatModel

    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @FocusState private var focused: Bool
    /// When the last message went out. The button turns into Stop right after,
    /// so a double tap must not stop the run it just started.
    @State private var sentAt = Date.distantPast

    var body: some View {
        VStack(spacing: HelmSpace.sm) {
            commandHints
            if !model.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.attachments) { a in
                            AttachmentChip(attachment: a,
                                           onRetry: { Task { await model.retryUpload(a) } },
                                           onRemove: { model.removeAttachment(a) })
                        }
                    }
                    .padding(.horizontal, 2)
                }
                if model.hasFailedAttachments {
                    Label(failedHint, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .lineLimit(3)
                        .foregroundStyle(HelmColor.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, HelmSpace.xs)
                }
            }
            HStack(alignment: .bottom, spacing: HelmSpace.sm) {
                Menu {
                    Button { showPhotos = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
                    Button { DocumentPicker.pickFiles(attachFiles) } label: { Label("Files", systemImage: "folder") }
                    Divider()
                    Button { startDraft("/") } label: { Label("Slash command", systemImage: "command") }
                    Button { startDraft("!") } label: { Label("Shell command", systemImage: "terminal") }
                } label: {
                    Image(systemName: "plus")
                        .font(HelmFont.headline)
                        .frame(width: 44, height: 44)
                        .background(HelmColor.raised, in: Circle())
                        .overlay(Circle().strokeBorder(HelmColor.line, lineWidth: 1))
                        .foregroundStyle(HelmColor.textPrimary)
                }
                .disabled(model.isExited)
                .accessibilityLabel("Attach")

                TextField(placeholder, text: $model.draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focused)
                    .padding(.horizontal, HelmSpace.lg)
                    .padding(.vertical, HelmSpace.sm)
                    .frame(minHeight: 44)
                    // Half the one-line height: a pill that stays tidy when it grows.
                    .background(HelmColor.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(HelmColor.line, lineWidth: 1))
                    .disabled(model.isExited)
                    .accessibilityIdentifier("composer-field")

                ComposerActionButton(mode: mode) { act() }
            }
        }
        .padding(.horizontal, HelmSpace.md)
        .padding(.top, HelmSpace.sm)
        .padding(.bottom, HelmSpace.sm)
        .background { HelmChrome() }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 4, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            for item in items { Task { await upload(item) } }
        }
    }

    private var failedHint: String {
        var reason = ""
        if let e = model.attachments.first(where: { $0.isFailed })?.error, !e.isEmpty { reason = " (\(e))" }
        return "Upload failed\(reason). Tap the attachment to retry, or remove it to send without it."
    }

    private var placeholder: String {
        model.isExited ? "Session exited" : model.isRunning ? "Queue a follow-up\u{2026}"
            : "Message \(HarnessStyle.of(model.session.harness).shortName)\u{2026}"
    }

    /// `/` completes the harness's slash commands; `!` runs a shell command on the box.
    @ViewBuilder
    private var commandHints: some View {
        let d = model.draft
        if d.hasPrefix("!") {
            Label("Runs in a shell on the box in \(model.session.cwd)", systemImage: "terminal")
                .font(.caption)
                .foregroundStyle(HelmColor.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, HelmSpace.xs)
        } else if d.hasPrefix("/"), !d.contains(" "), !matches.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(matches, id: \.self) { c in
                        Button {
                            model.draft = "/\(c) "
                            Haptics.tap()
                        } label: {
                            Text("/\(c)")
                                .font(HelmFont.mono())
                                .foregroundStyle(HelmColor.textPrimary)
                                .padding(.horizontal, HelmSpace.md)
                                .padding(.vertical, HelmSpace.sm)
                                .background(HelmColor.raised, in: Capsule())
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.pressable)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var matches: [String] {
        let q = model.draft.dropFirst().lowercased()
        let starts = model.commands.filter { $0.lowercased().hasPrefix(q) }
        let contains = q.isEmpty ? [] : model.commands.filter { !$0.lowercased().hasPrefix(q) && $0.lowercased().contains(q) }
        return Array((starts + contains).prefix(40))
    }

    private var mode: ComposerActionButton.Mode {
        if model.isRunning && !model.hasDraft && !model.isExited { return .stop }
        return model.canSend ? .send(queues: model.isRunning) : .disabled
    }

    private func act() {
        switch mode {
        case .stop:
            guard Date().timeIntervalSince(sentAt) > 0.6 else { return }
            Task { await model.interrupt() }
        case .send:
            sentAt = Date()
            Task { await model.send() }
        case .disabled:
            break
        }
    }

    private func startDraft(_ prefix: String) {
        if !model.draft.hasPrefix(prefix) { model.draft = prefix + model.draft }
        focused = true
    }

    /// Picked files are Helm temp copies (DocumentPicker); read each, then drop the copy.
    private func attachFiles(_ urls: [URL]) {
        for url in urls {
            let picked = PickedFile.load(url)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            guard let f = picked else { model.banner = "Couldn't read \(url.lastPathComponent)."; continue }
            Task { await model.upload(data: f.data, filename: f.filename, mimeType: f.mimeType) }
        }
    }

    private func upload(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            model.banner = "Couldn't load that image."
            return
        }
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        if let jpeg = ImageEncoding.jpeg(from: data) {
            await model.upload(data: jpeg, filename: "image-\(stamp).jpg", mimeType: "image/jpeg")
        } else {
            await model.upload(data: data, filename: "file-\(stamp)", mimeType: "application/octet-stream")
        }
    }
}

/// The one primary button: Stop while a run is going and nothing is typed,
/// Send as soon as there is something to send. Icons crossfade and turn.
struct ComposerActionButton: View {
    enum Mode: Equatable {
        case stop, send(queues: Bool), disabled
    }

    let mode: Mode
    var action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isStop = mode == .stop
        let isOn = mode != .disabled
        Button(action: action) {
            ZStack {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .bold))
                    .opacity(isStop ? 0 : 1)
                    .scaleEffect(isStop ? 0.5 : 1)
                    .rotationEffect(.degrees(isStop && !reduceMotion ? 90 : 0))
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .frame(width: 14, height: 14)
                    .opacity(isStop ? 1 : 0)
                    .scaleEffect(isStop ? 1 : 0.5)
                    .rotationEffect(.degrees(isStop || reduceMotion ? 0 : -90))
            }
            .foregroundStyle(isOn ? HelmColor.onLime : HelmColor.muted)
            .frame(width: 44, height: 44)
            .background(isOn ? HelmColor.lime : HelmColor.raised, in: Circle())
            .animation(reduceMotion ? HelmMotion.micro : HelmMotion.morph, value: mode)
        }
        .buttonStyle(.pressable)
        .disabled(!isOn)
        .accessibilityLabel(label)
        .accessibilityIdentifier("composer-action")
    }

    private var label: String {
        switch mode {
        case .stop: return "Stop"
        case .send(let queues): return queues ? "Queue message" : "Send"
        case .disabled: return "Send"
        }
    }
}

enum ImageEncoding {
    /// Re-encode (HEIC etc.) as JPEG, capped at 2048px on the long side.
    static func jpeg(from data: Data, maxSide: CGFloat = 2048) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height, 1))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}

struct AttachmentChip: View {
    let attachment: Attachment
    var onRetry: () -> Void
    var onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if attachment.isFailed {
                Button(action: onRetry) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                        Text(attachment.filename)
                            .lineLimit(1)
                            .frame(maxWidth: 160)
                    }
                    .foregroundStyle(HelmColor.danger)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Retry upload of \(attachment.filename)")
                .accessibilityHint(attachment.error ?? "")
            } else {
                if attachment.isUploading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: PickedFile.icon(for: attachment.filename))
                }
                Text(attachment.filename)
                    .lineLimit(1)
                    .frame(maxWidth: 160)
            }
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(HelmColor.textSecondary)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Remove attachment")
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(attachment.isFailed ? HelmColor.danger.opacity(0.12) : HelmColor.fill, in: Capsule())
        .overlay(Capsule().strokeBorder(attachment.isFailed ? HelmColor.danger.opacity(0.5) : Color.clear, lineWidth: 1))
    }
}
