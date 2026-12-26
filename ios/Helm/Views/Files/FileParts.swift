import SwiftUI

// The pieces every file screen shares: box, PC, phone, Transfers and the Drop queue.

// MARK: - Row

/// What is happening to one file or folder right now.
enum FileStatus: Equatable {
    case waiting
    /// Under way with nothing to measure.
    case working(String)
    case progress(Double, String)
    case done(String)

    init(_ item: FileOps.Item) {
        switch item.phase {
        case .waiting: self = .waiting
        case .running: self = .working(item.kind.doing + "\u{2026}")
        case .done: self = .done(item.kind.did)
        }
    }

    /// Nil when the transfer has nothing left to show on the file itself.
    @MainActor init?(download t: Transfer) {
        switch t.state {
        case .running:
            if let f = t.fraction, t.doneBytes > 0 {
                self = .progress(f, "Downloading \u{00B7} \(Int(f * 100)) %")
            } else {
                self = .working("Downloading\u{2026}")
            }
        case .done:
            if t.settled { return nil }
            self = .done("On this iPhone")
        case .failed, .cancelled:
            return nil
        }
    }

    var text: String {
        switch self {
        case .waiting: return "Waiting"
        case .working(let s), .progress(_, let s), .done(let s): return s
        }
    }

    /// Fill of the bar on the item.
    var bar: Double {
        switch self {
        case .waiting, .working: return 0
        case .progress(let v, _): return v
        case .done: return 1
        }
    }

    var isDone: Bool {
        if case .done = self { return true }
        return false
    }

    var isWorking: Bool {
        if case .working = self { return true }
        return false
    }
}

extension FsEntry {
    var icon: String { isDir ? "folder" : PickedFile.icon(for: name) }

    var detail: String {
        let when = mtime.formatted(.relative(presentation: .named))
        return isDir ? when : "\(sizeText) \u{00B7} \(when)"
    }
}

/// The one file row. In selection mode it slides right to make room for the check.
struct FileRow: View {
    let entry: FsEntry
    var selecting = false
    var selected = false
    var status: FileStatus? = nil
    var opening = false
    var dimmed = false
    /// Off inside a NavigationLink row, which draws its own arrow.
    var chevron = true

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            if selecting {
                SelectMark(isOn: selected)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            HelmIconTile(systemImage: entry.icon)
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                HStack(spacing: HelmSpace.xs) {
                    Text(entry.name)
                        .font(HelmFont.body)
                        .foregroundStyle(dimmed ? HelmColor.textSecondary : HelmColor.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if entry.isLink { LinkMark() }
                }
                if let status {
                    StatusLine(status: status)
                    HelmBar(value: status.bar, tint: status.isDone ? HelmColor.success : HelmColor.lime)
                } else {
                    Text(entry.detail)
                        .font(HelmFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(HelmColor.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if opening {
                ProgressView().controlSize(.small).tint(HelmColor.textSecondary)
            } else if chevron && entry.isDir && !selecting {
                Image(systemName: "chevron.right")
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(HelmColor.muted)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .helmAnimation(HelmMotion.snappy, value: selecting)
        .helmAnimation(HelmMotion.snappy, value: status)
    }
}

/// The same item in the grid.
struct FileTile: View {
    let entry: FsEntry
    var selecting = false
    var selected = false
    var status: FileStatus? = nil
    var opening = false
    var dimmed = false

    var body: some View {
        VStack(spacing: HelmSpace.sm) {
            Image(systemName: entry.icon)
                .font(.system(.title, weight: .regular))
                .foregroundStyle(HelmColor.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay {
                    if opening { ProgressView().tint(HelmColor.textPrimary) }
                }
                .accessibilityHidden(true)
            HStack(spacing: HelmSpace.xxs) {
                Text(entry.name)
                    .font(HelmFont.subhead)
                    .foregroundStyle(dimmed ? HelmColor.textSecondary : HelmColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if entry.isLink { LinkMark() }
            }
            if let status {
                StatusLine(status: status)
                HelmBar(value: status.bar, tint: status.isDone ? HelmColor.success : HelmColor.lime)
            } else {
                Text(entry.isDir ? "Folder" : entry.sizeText)
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.muted)
                    .lineLimit(1)
            }
        }
        .padding(HelmSpace.md)
        .frame(maxWidth: .infinity)
        .helmCard(fill: selected ? HelmColor.raised : HelmColor.surface)
        .overlay(alignment: .topTrailing) {
            if selecting {
                SelectMark(isOn: selected)
                    .padding(HelmSpace.sm)
                    .transition(HelmMotion.pop)
            }
        }
        .contentShape(Rectangle())
        .helmAnimation(HelmMotion.snappy, value: selecting)
        .helmAnimation(HelmMotion.snappy, value: selected)
        .helmAnimation(HelmMotion.snappy, value: status)
    }
}

private struct StatusLine: View {
    let status: FileStatus

    var body: some View {
        HStack(spacing: HelmSpace.xs) {
            if status.isWorking { PulseDot() }
            if status.isDone { Image(systemName: "checkmark").imageScale(.small) }
            Text(status.text).monospacedDigit().lineLimit(1)
        }
        .font(HelmFont.caption)
        .foregroundStyle(status.isDone ? HelmColor.success : HelmColor.textSecondary)
    }
}

private struct LinkMark: View {
    var body: some View {
        Image(systemName: "arrow.turn.up.right")
            .font(.system(.caption2))
            .foregroundStyle(HelmColor.muted)
            .accessibilityLabel("Link")
    }
}

/// Selection circle. Lime while selected.
struct SelectMark: View {
    let isOn: Bool

    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
            .font(.system(.title3))
            .foregroundStyle(isOn ? HelmColor.lime : HelmColor.muted)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

/// Placeholder tiles for the grid's first load.
struct FileGridSkeleton: View {
    var body: some View {
        ForEach(0..<9, id: \.self) { _ in
            VStack(spacing: HelmSpace.sm) {
                SkeletonBlock(width: 44, height: 44, radius: HelmRadius.chip)
                SkeletonBlock(width: 64, height: 12, radius: HelmRadius.tail)
            }
            .padding(HelmSpace.md)
            .frame(maxWidth: .infinity)
            .helmCard()
        }
    }
}

// MARK: - Path bar

struct Crumb: Identifiable, Hashable {
    let title: String
    let path: String
    var id: String { path }

    static func box(_ path: String) -> [Crumb] {
        var out = [Crumb(title: "/", path: "/")]
        for part in path.split(separator: "/") {
            out.append(Crumb(title: String(part), path: FsPath.join(out[out.count - 1].path, String(part))))
        }
        return out
    }

    /// "C:/Users/me" -> C:, Users, me
    static func pc(_ path: String) -> [Crumb] {
        var out: [Crumb] = []
        for part in path.replacingOccurrences(of: "\\", with: "/").split(separator: "/") {
            let next = out.last.map { FsPath.join($0.path, String(part)) } ?? String(part) + "/"
            out.append(Crumb(title: String(part), path: next))
        }
        return out
    }
}

/// Where you are, one tap per folder above. Opens scrolled to the current folder.
struct BreadcrumbBar: View {
    let crumbs: [Crumb]
    let open: (Crumb) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(crumbs) { c in
                        crumb(c, isLast: c.id == crumbs.last?.id)
                            .id(c.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onAppear {
                if let last = crumbs.last { proxy.scrollTo(last.id, anchor: .trailing) }
            }
            .onChange(of: crumbs) { _, now in
                guard let last = now.last else { return }
                withHelmAnimation(HelmMotion.snappy) { proxy.scrollTo(last.id, anchor: .trailing) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files-breadcrumbs")
    }

    @ViewBuilder private func crumb(_ c: Crumb, isLast: Bool) -> some View {
        if isLast {
            text(c)
                .foregroundStyle(HelmColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
        } else {
            Button {
                Haptics.tap()
                open(c)
            } label: {
                HStack(spacing: 0) {
                    text(c)
                        .foregroundStyle(HelmColor.textSecondary)
                    Image(systemName: "chevron.right")
                        .font(.system(.caption2, weight: .semibold))
                        .foregroundStyle(HelmColor.muted)
                        .accessibilityHidden(true)
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(c.path == "/" ? "Top of the box" : c.title)
        }
    }

    private func text(_ c: Crumb) -> some View {
        Text(c.title)
            .font(HelmFont.subhead)
            .lineLimit(1)
            .padding(.horizontal, HelmSpace.sm)
            .frame(minWidth: 32, minHeight: 44)
            .contentShape(Rectangle())
    }
}

enum FileLayout: String { case list, grid }

/// Path on the left, list or grid on the right. Sits under the navigation bar.
struct FilePathBar: View {
    let crumbs: [Crumb]
    @Binding var layout: FileLayout
    let open: (Crumb) -> Void

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            BreadcrumbBar(crumbs: crumbs, open: open)
            HelmSegmented(options: [.init(value: FileLayout.list, label: "List", systemImage: "list.bullet"),
                                    .init(value: FileLayout.grid, label: "Grid", systemImage: "square.grid.2x2")],
                          selection: $layout)
                .fixedSize()
                .accessibilityIdentifier("files-layout")
        }
        .padding(.leading, HelmSpace.sm)
        .padding(.trailing, HelmSpace.lg)
        .padding(.vertical, HelmSpace.xs)
        .background(HelmColor.bg)
        .overlay(alignment: .bottom) { Rectangle().fill(HelmColor.line).frame(height: 1) }
    }
}

// MARK: - Selection bar

struct FileAction: Identifiable {
    let title: String
    let systemImage: String
    var destructive = false
    let run: () -> Void
    var id: String { title }
}

/// Bottom bar for the selected files. Give it to `.safeAreaInset(edge: .bottom)`.
struct FileActionBar: View {
    let actions: [FileAction]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(actions) { a in
                Button {
                    Haptics.tap()
                    a.run()
                } label: {
                    VStack(spacing: HelmSpace.xs) {
                        Image(systemName: a.systemImage).font(.system(.body, weight: .medium))
                        Text(a.title)
                            .font(HelmFont.caption)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(a.destructive ? HelmColor.danger : HelmColor.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityIdentifier("files-action-\(a.title.lowercased())")
            }
        }
        .padding(.horizontal, HelmSpace.sm)
        .padding(.vertical, HelmSpace.xs)
        .background { HelmChrome() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files-action-bar")
    }
}

/// Icon-only button with a full size target, for the end of a row.
struct RowIconButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(HelmColor.textSecondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(label)
    }
}

// MARK: - Transfer row

enum ProgressLook { case running, done, failed, stopped }

/// Name, bar, one line of detail and the buttons that fit the state. The one row for
/// anything on its way: Transfers, uploads into an open folder, the Drop queue.
struct ProgressRow<Actions: View>: View {
    let name: String
    let systemImage: String
    let detail: String
    let look: ProgressLook
    /// Nil while there is nothing to measure.
    var value: Double? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            HelmIconTile(systemImage: look == .done ? "checkmark" : (look == .failed ? "exclamationmark" : systemImage),
                         tint: tint)
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                Text(name)
                    .font(HelmFont.body)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if look == .running || look == .done {
                    HelmBar(value: look == .done ? 1 : value ?? 0,
                            tint: look == .done ? HelmColor.success : HelmColor.lime)
                }
                HStack(spacing: HelmSpace.xs) {
                    if look == .running && value == nil { PulseDot() }
                    Text(detail)
                        .font(HelmFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(look == .failed ? HelmColor.danger : HelmColor.muted)
                        .lineLimit(look == .failed ? 3 : 1)
                        .truncationMode(.middle)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            actions
        }
        .frame(minHeight: 52)
        .helmAnimation(HelmMotion.snappy, value: look)
    }

    private var tint: Color {
        switch look {
        case .running, .stopped: return HelmColor.textSecondary
        case .done: return HelmColor.success
        case .failed: return HelmColor.danger
        }
    }
}

enum ByteText {
    static func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    static func progress(done: Int64, total: Int64, speed: Double?) -> String {
        var s = total > 0 ? "\(size(done)) of \(size(total))" : size(done)
        if let speed, speed >= 1 { s += " \u{00B7} \(size(Int64(speed)))/s" }
        return s
    }
}

/// One upload or download. `onPreview` adds the eye on finished downloads.
struct TransferRow: View {
    let transfer: Transfer
    var onPreview: ((URL) -> Void)? = nil

    var body: some View {
        ProgressRow(name: transfer.name, systemImage: icon, detail: detail, look: look, value: value) {
            if transfer.isRunning {
                RowIconButton(systemImage: "xmark", label: "Cancel \(transfer.name)") {
                    Haptics.warning()
                    Transfers.shared.cancel(transfer)
                }
            } else if let url = transfer.localURL, !transfer.isFolder, let onPreview {
                RowIconButton(systemImage: "eye", label: "Preview \(transfer.name)") {
                    Haptics.tap()
                    onPreview(url)
                }
            } else if look != .done {
                RowIconButton(systemImage: "xmark", label: "Remove \(transfer.name)") {
                    Haptics.tap()
                    withHelmAnimation(HelmMotion.snappy) { Transfers.shared.remove(transfer) }
                }
            }
        }
    }

    private var look: ProgressLook {
        switch transfer.state {
        case .running: return .running
        case .done: return .done
        case .failed: return .failed
        case .cancelled: return .stopped
        }
    }

    private var icon: String { transfer.isFolder ? "folder" : PickedFile.icon(for: transfer.name) }

    /// Single downloads only report bytes at the end.
    private var value: Double? { transfer.doneBytes > 0 ? transfer.fraction : nil }

    private var detail: String {
        let t = transfer
        switch t.state {
        case .running:
            if t.doneBytes == 0 {
                if t.isFolder, t.totalFiles > 0 { return "0 of \(t.totalFiles) files" }
                if t.current.hasSuffix("\u{2026}") { return t.current }
                return t.kind == .upload ? "Starting" : "Downloading"
            }
            var s = ByteText.progress(done: t.doneBytes, total: t.totalBytes, speed: t.speed)
            if t.isFolder, t.totalFiles > 0 { s += " \u{00B7} \(t.doneFiles) of \(t.totalFiles) files" }
            return s
        case .done:
            return (t.isFolder ? "\(t.totalFiles) files, " : "") + ByteText.size(t.totalBytes) + " \u{00B7} " + place
        case .failed(let message):
            return message
        case .cancelled:
            return "Cancelled"
        }
    }

    private var place: String {
        if transfer.kind == .download { return "On My iPhone \u{203A} Helm" }
        return (transfer.pc ? "PC \u{203A} " : "") + (transfer.dir ?? transfer.remotePath ?? "")
    }
}
