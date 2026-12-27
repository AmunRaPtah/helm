import SwiftUI
import UniformTypeIdentifiers

/// One notebook: its notes by section, its sources, and questions answered from both.
struct NotebookView: View {
    enum Tab: Hashable { case notes, sources, ask }

    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var notebook = NotebookStore.shared
    @State private var tab = Tab.notes
    @State private var editing = false
    @State private var pending: HelmConfirm?
    @State private var naming: Naming?
    @State private var name = ""
    @State private var pasting = false
    @State private var linking = false
    @State private var link = ""
    @State private var uploading = false
    let bookId: String

    private enum Naming { case new, rename(NotebookSection) }

    private var detail: NotebookDetail? { notebook.details[bookId] }
    private var reading: Bool { detail?.sources.contains { $0.status == .reading } ?? false }

    var body: some View {
        List {
            Section {
                HelmSegmented(options: [.init(value: Tab.notes, label: "Notes"), .init(value: Tab.sources, label: "Sources"),
                                        .init(value: Tab.ask, label: "Ask")], selection: $tab)
                    .missionPlainRow()
            }
            if let e = notebook.detailErrors[bookId] {
                if detail == nil {
                    HelmLoadFailed(message: e, retry: { await load() }).missionPlainRow()
                } else {
                    HelmErrorCard(message: e, retry: { await load() }).missionPlainRow()
                }
            }
            if let d = detail {
                switch tab {
                case .notes: notes(d)
                case .sources: sources(d)
                case .ask: NotebookAnswerRows(detail: d, ask: ask)
                }
            } else if notebook.detailErrors[bookId] == nil {
                MissionLoadingRows()
            }
        }
        .helmScreen()
        .navigationTitle(detail?.book.title ?? "Notebook")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                menu
                if tab != .ask { add }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if tab == .ask, detail != nil { NotebookAskBar(busy: notebook.asking[bookId] != nil, ask: ask) }
        }
        .sheet(isPresented: $editing) { NotebookSheet(book: detail?.book) }
        .sheet(isPresented: $pasting) { NotebookPasteSheet(bookId: bookId) }
        .alert(isRenaming ? "Rename section" : "New section", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }),
               presenting: naming) { what in
            TextField("Name", text: $name)
            Button(isRenaming ? "Rename" : "Create") { saveSection(what) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Add a link", isPresented: $linking) {
            TextField("https://", text: $link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Add", action: addLink)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The box fetches the page or PDF and keeps its text.")
        }
        .helmConfirm($pending)
        .refreshable { await load() }
        .task { await load() }
        .task(id: reading) {
            while reading, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2500))
                if !Task.isCancelled { await load() }
            }
        }
    }

    private var isRenaming: Bool { if case .rename = naming { true } else { false } }

    private func load() async { await notebook.loadBook(bookId, store.api) }

    private func ask(_ q: String) {
        Haptics.tap()
        notebook.ask(q, book: bookId, store.api)
    }

    // MARK: Toolbar

    @ViewBuilder private var add: some View {
        if tab == .notes {
            Menu {
                Button { nav.push(.note(.new(book: bookId))) } label: { Label("Note", systemImage: "square.and.pencil") }
                Button { nav.push(.note(.new(book: bookId, checklist: true))) } label: { Label("Checklist", systemImage: "checklist") }
                Button { name = ""; naming = .new } label: { Label("Section", systemImage: "rectangle.stack.badge.plus") }
            } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add to notebook")
                .accessibilityIdentifier("book-add")
        } else {
            Menu {
                sourceButtons
            } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add a source")
                .accessibilityIdentifier("source-add")
        }
    }

    @ViewBuilder private var sourceButtons: some View {
        Button { link = ""; linking = true } label: { Label("Link", systemImage: "link") }
        Button(action: pickFiles) { Label("File", systemImage: "doc") }
        Button { pasting = true } label: { Label("Paste text", systemImage: "doc.on.clipboard") }
    }

    private var menu: some View {
        Menu {
            Button { editing = true } label: { Label("Edit notebook", systemImage: "pencil") }
            if let t = detail?.book.track, MissionStore.shared.data?.track(t) != nil {
                Button { nav.push(.project(t)) } label: { Label("Open linked track", systemImage: "flask") }
            }
            Button(role: .destructive, action: confirmDelete) { Label("Delete notebook", systemImage: "trash") }
        } label: { Image(systemName: "ellipsis.circle") }
            .disabled(detail == nil)
            .accessibilityLabel("Notebook options")
    }

    private func confirmDelete() {
        guard let b = detail?.book else { return }
        pending = HelmConfirm(title: "Delete \u{201C}\(b.title)\u{201D}?",
                              message: "Its notes move to the trash. Its sources and answers are removed for good.",
                              button: "Delete") {
            let api = store.api
            if await notebook.perform(api, { try await api.deleteBook(b.id) }) {
                notebook.forgetBook(b.id)
                if nav.path.last == .book(b.id) { nav.path.removeLast() }
            }
        }
    }

    // MARK: Notes

    @ViewBuilder private func notes(_ d: NotebookDetail) -> some View {
        if d.notes.isEmpty && d.sections.isEmpty {
            HelmEmptyState(title: "No notes here yet", message: "Write the first one, or add sources and ask about them.",
                           systemImage: "note.text") {
                Button("New note") { nav.push(.note(.new(book: bookId))) }.buttonStyle(HelmPrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .missionPlainRow()
        } else {
            let known = Set(d.sections.map(\.id))
            let loose = d.notes.filter { !known.contains($0.section ?? "") }
            if !loose.isEmpty {
                Section { ForEach(loose) { NoteRow(note: $0) } }
            }
            ForEach(d.sections) { s in
                let rows = d.notes.filter { $0.section == s.id }
                Section {
                    if rows.isEmpty {
                        Text("No notes in this section")
                            .font(HelmFont.subhead).foregroundStyle(HelmColor.muted).frame(minHeight: 44).helmRow()
                    }
                    ForEach(rows) { NoteRow(note: $0) }
                } header: { sectionHeader(s, count: rows.count) }
            }
        }
    }

    private func sectionHeader(_ s: NotebookSection, count: Int) -> some View {
        HStack {
            HelmSectionHeader(title: s.title, trailing: count > 0 ? "\(count)" : nil)
            Menu {
                Button { nav.push(.note(.new(book: bookId, section: s.id))) } label: { Label("New note here", systemImage: "square.and.pencil") }
                Button { name = s.title; naming = .rename(s) } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) {
                    pending = HelmConfirm(title: "Delete the section \u{201C}\(s.title)\u{201D}?",
                                          message: "Its notes stay in the notebook.", button: "Delete") {
                        let api = store.api
                        await notebook.perform(api, book: bookId) { try await api.deleteSection(s.id) }
                    }
                } label: { Label("Delete section", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 32).contentShape(Rectangle())
            }
            .foregroundStyle(HelmColor.textSecondary)
            .accessibilityLabel("Options for \(s.title)")
        }
    }

    private func saveSection(_ naming: Naming) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let api = store.api
        Task {
            await notebook.perform(api, book: bookId) {
                switch naming {
                case .new: try await api.addSection(title, book: bookId)
                case .rename(let s): try await api.renameSection(s.id, title: title)
                }
            }
        }
    }

    // MARK: Sources

    @ViewBuilder private func sources(_ d: NotebookDetail) -> some View {
        if uploading {
            ThinkingIndicator(label: "Uploading").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).missionPlainRow()
        }
        if d.sources.isEmpty {
            HelmEmptyState(title: "No sources yet",
                           message: "Add papers, web pages or text. You can then ask questions and get answers that point to the passage.",
                           systemImage: "doc.on.doc") {
                Menu { sourceButtons } label: { Label("Add a source", systemImage: "plus") }
                    .buttonStyle(HelmPrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .missionPlainRow()
        } else {
            Section {
                ForEach(d.sources) { s in SourceRow(source: s, bookId: bookId) }
            }
        }
        if d.sources.contains(where: { $0.status == .ready }) || !d.notes.isEmpty {
            Section {
                NotebookSummaryCard(summary: d.book.summary) { api in
                    try await api.summarise(book: bookId)
                    await notebook.loadBook(bookId, api)
                }
                .missionPlainRow()
            }
        }
    }

    private func addLink() {
        var url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        if !url.contains("://") { url = "https://" + url }
        let api = store.api
        Task { await notebook.perform(api, book: bookId) { try await api.addSource(book: bookId, url: url) } }
    }

    private func pickFiles() {
        var types: [UTType] = [.pdf, .html, .text]
        if let word = UTType(filenameExtension: "docx") { types.append(word) }
        let api = store.api
        DocumentPicker.pickFiles(types: types) { urls in
            Task {
                uploading = true
                for u in urls {
                    await upload(u, api)
                    try? FileManager.default.removeItem(at: u.deletingLastPathComponent())
                }
                uploading = false
            }
        }
    }

    private func upload(_ u: URL, _ api: APIClient) async {
        let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= 25_000_000 else {
            HelmToast.error("\(u.lastPathComponent) is over 25 MB")
            return
        }
        guard let data = try? await Task.detached(operation: { try Data(contentsOf: u) }).value else {
            HelmToast.error("Couldn't read \(u.lastPathComponent)")
            return
        }
        let mime = UTType(filenameExtension: u.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        await notebook.perform(api, book: bookId) {
            try await api.addSource(book: bookId, file: data, name: u.lastPathComponent, mimeType: mime)
        }
    }
}

private struct SourceRow: View {
    @Environment(AppStore.self) private var store
    let source: NotebookSource
    let bookId: String

    var body: some View {
        Group {
            if source.status == .ready {
                NavigationLink(value: MissionRoute.source(source.id, nil)) { label }
            } else {
                label
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { delete }
        .contextMenu { delete }
        .helmRow()
    }

    private var label: some View {
        HStack(spacing: HelmSpace.md) {
            HelmIconTile(systemImage: source.icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.title).font(HelmFont.body).foregroundStyle(HelmColor.textPrimary).lineLimit(2)
                switch source.status {
                case .reading:
                    Text("Reading\u{2026}").foregroundStyle(HelmColor.textSecondary)
                case .failed:
                    Label(source.error.isEmpty ? "Couldn't read this" : source.error, systemImage: "exclamationmark.triangle")
                        .labelStyle(TightLabelStyle())
                        .foregroundStyle(HelmColor.warning)
                        .lineLimit(3)
                case .ready:
                    Text("\(source.kindLabel) \u{00B7} \(MissionStyle.plural(max(1, source.chars / 6), "word")) or so")
                        .foregroundStyle(HelmColor.textSecondary)
                }
            }
            .font(HelmFont.caption)
            Spacer(minLength: 0)
            if source.status == .reading { ProgressView() }
            if source.status == .failed {
                Button("Retry") {
                    let api = store.api
                    Task { await NotebookStore.shared.perform(api, book: bookId) { try await api.retrySource(source.id) } }
                }
                .font(HelmFont.subhead)
                .foregroundStyle(HelmColor.lime)
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
            }
        }
        .padding(.vertical, HelmSpace.xs)
    }

    private var delete: some View {
        Button(role: .destructive) {
            let api = store.api
            Task { await NotebookStore.shared.perform(api, book: bookId) { try await api.deleteSource(source.id) } }
        } label: { Label("Remove", systemImage: "trash") }
    }
}

/// Text added by hand as a source.
private struct NotebookPasteSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var text = ""
    @State private var saving = false
    let bookId: String

    private var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: HelmSpace.md) {
                TextField("Title", text: $title)
                    .font(HelmFont.headline)
                    .padding(HelmSpace.md)
                    .helmCard()
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .font(HelmFont.body)
                    .padding(HelmSpace.sm)
                    .helmCard()
                    .accessibilityLabel("Text")
            }
            .padding(HelmSpace.lg)
            .helmScreen()
            .navigationTitle("Paste text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add", action: save).disabled(!ready || saving) }
            }
        }
        .interactiveDismissDisabled(ready)
    }

    private func save() {
        saving = true
        let api = store.api
        Task {
            let ok = await NotebookStore.shared.perform(api, book: bookId) {
                try await api.addSource(book: bookId, title: title, text: text)
            }
            saving = false
            if ok { dismiss() }
        }
    }
}

// MARK: - Ask

private struct NotebookAskBar: View {
    let busy: Bool
    let ask: (String) -> Void
    @State private var text = ""

    private var question: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HStack(alignment: .bottom, spacing: HelmSpace.sm) {
            TextField("Ask this notebook", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, HelmSpace.lg)
                .padding(.vertical, HelmSpace.md)
                .frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(HelmColor.surface))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(HelmColor.line, lineWidth: 1))
                .accessibilityIdentifier("notebook-question")
            Button {
                ask(question)
                text = ""
            } label: {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.bold))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .foregroundStyle(HelmColor.onLime)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(HelmColor.lime))
            }
            .buttonStyle(.pressable)
            .disabled(question.isEmpty || busy)
            .opacity(question.isEmpty || busy ? 0.4 : 1)
            .accessibilityLabel("Ask")
            .accessibilityIdentifier("notebook-ask")
        }
        .padding(.horizontal, HelmSpace.lg)
        .padding(.vertical, HelmSpace.sm)
        .background(HelmColor.bg)
    }
}

private struct NotebookAnswerRows: View {
    @State private var notebook = NotebookStore.shared
    let detail: NotebookDetail
    let ask: (String) -> Void

    var body: some View {
        let id = detail.book.id
        if let q = notebook.asking[id] {
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                Text(q).font(HelmFont.headline).foregroundStyle(HelmColor.textPrimary)
                ThinkingIndicator(label: "Looking through your notes and sources")
            }
            .missionCard()
            .missionPlainRow()
        }
        if let e = notebook.askErrors[id] {
            HelmErrorCard(message: "No answer to \u{201C}\(e.question)\u{201D}. \(e.message)", retry: { ask(e.question) },
                          dismiss: { notebook.dismissAskError(id) })
                .missionPlainRow()
        }
        ForEach(detail.answers) { a in
            NotebookAnswerCard(answer: a, bookId: id)
                .missionPlainRow()
                .padding(.bottom, HelmSpace.md)
        }
        if detail.answers.isEmpty && notebook.asking[id] == nil {
            HelmEmptyState(title: "Ask about this notebook",
                           message: "Answers use only your notes and sources, and each point links to where it came from.",
                           systemImage: "text.magnifyingglass")
                .frame(maxWidth: .infinity)
                .missionPlainRow()
        }
        Text("The passages that match a question are sent to an online model to write the answer.")
            .font(HelmFont.caption)
            .foregroundStyle(HelmColor.muted)
            .missionPlainRow()
    }
}

private struct NotebookAnswerCard: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    let answer: NotebookAnswer
    let bookId: String

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            HStack(alignment: .top) {
                Text(answer.question).font(HelmFont.headline).foregroundStyle(HelmColor.textPrimary)
                Spacer(minLength: 0)
                Menu {
                    Button { MissionNav.copy(answer.answer) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Button(action: saveAsNote) { Label("Save as a note", systemImage: "square.and.pencil") }
                    Button(role: .destructive, action: remove) { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 32).contentShape(Rectangle())
                }
                .foregroundStyle(HelmColor.textSecondary)
                .accessibilityLabel("Answer options")
            }
            if !answer.grounded {
                Label("Not found in this notebook", systemImage: "questionmark.circle")
                    .labelStyle(TightLabelStyle())
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.warning)
            }
            MarkdownView(text: answer.linked)
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == "helm-cite" else { return .systemAction }
                    let n = Int(url.absoluteString.dropFirst("helm-cite:".count))
                    if let c = answer.citations.first(where: { $0.n == n }) { open(c) }
                    return .handled
                })
            if !answer.citations.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(answer.citations) { c in
                        Button { open(c) } label: { citation(c) }.buttonStyle(.borderless)
                    }
                }
            }
            Text(MissionStyle.ago(answer.created)).font(HelmFont.caption).foregroundStyle(HelmColor.muted)
        }
        .missionCard()
    }

    private func citation(_ c: NotebookCitation) -> some View {
        HStack(alignment: .top, spacing: HelmSpace.sm) {
            Text("\(c.n)")
                .font(HelmFont.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(HelmColor.lime)
                .frame(minWidth: 18, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.page.map { "\(c.name), page \($0)" } ?? c.name)
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(1)
                Text(c.quote).font(HelmFont.caption).foregroundStyle(HelmColor.textSecondary).lineLimit(2)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.vertical, HelmSpace.sm)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func open(_ c: NotebookCitation) {
        Haptics.tap()
        nav.push(c.kind == "source" ? .source(c.target, c.seq) : .note(NoteTarget(id: c.target)))
    }

    private func saveAsNote() {
        let sources = answer.citations.map { c in "\(c.n). \(c.name)" + (c.page.map { ", page \($0)" } ?? "") }
        let body = answer.answer + (sources.isEmpty ? "" : "\n\n## Sources\n" + sources.joined(separator: "\n"))
        let draft = NoteDraft(id: NoteDraft.id(forAnswer: answer.id), title: answer.question, body: body, book: bookId)
        let api = store.api
        Task {
            if await NotebookStore.shared.perform(api, book: bookId, {
                // Saved before and since deleted: bring that note back.
                if try await api.createNote(draft).deleted != nil {
                    _ = try await api.updateNote(draft.id, ["restore": .bool(true)])
                }
            }) {
                HelmToast.success("Saved to Notes")
            }
        }
    }

    private func remove() {
        let api = store.api
        Task { await NotebookStore.shared.perform(api, book: bookId) { try await api.deleteAnswer(answer.id) } }
    }
}

// MARK: - Source

/// The text of one source, opened at the passage an answer quoted.
struct NotebookSourceView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var source: NotebookSource?
    @State private var parts: [NotebookPart] = []
    @State private var error: String?
    let sourceId: String
    let seq: Int?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: HelmSpace.md) {
                    if let error { HelmErrorCard(message: error, retry: { await load(proxy) }) }
                    if let s = source {
                        header(s)
                        ForEach(parts) { p in passage(p).id(anchor(p.seq)) }
                    } else if error == nil {
                        VStack { ForEach(0..<6, id: \.self) { _ in SkeletonRow() } }
                    }
                }
                .padding(.horizontal, HelmSpace.lg)
                .padding(.bottom, HelmSpace.xxl)
            }
            .task { await load(proxy) }
        }
        .helmScreen()
        .navigationTitle(source?.title ?? "Source")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let link = source?.url, let url = URL(string: link), url.scheme?.hasPrefix("http") == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { openURL(url) } label: { Image(systemName: "safari") }.accessibilityLabel("Open original")
                }
            }
        }
    }

    /// A bare number would clash with the loading rows, whose ids are numbers too.
    private func anchor(_ seq: Int) -> String { "passage-\(seq)" }

    private func header(_ s: NotebookSource) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            Text(s.title).font(HelmFont.headline).foregroundStyle(HelmColor.textPrimary)
            HelmTag(text: s.kindLabel, systemImage: s.icon)
            // A source that couldn't be read again stays ready with its earlier text, and says so here.
            if s.status != .reading, !s.error.isEmpty { HelmErrorCard(message: s.error) }
            if s.status == .ready {
                NotebookSummaryCard(summary: s.summary) { api in
                    try await api.summarise(source: sourceId)
                    source = try await api.source(sourceId).0
                }
            }
        }
        .missionCard()
    }

    private func passage(_ p: NotebookPart) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.xs) {
            if let page = p.page {
                Text("Page \(page)").font(HelmFont.caption).foregroundStyle(HelmColor.muted)
            }
            Text(p.text)
                .font(HelmFont.body)
                .foregroundStyle(HelmColor.prose)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(p.seq == seq ? HelmSpace.md : 0)
        .background {
            if p.seq == seq {
                RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous)
                    .fill(HelmColor.raised)
                    .overlay(RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous).strokeBorder(HelmColor.lime, lineWidth: 1))
            }
        }
    }

    private func load(_ proxy: ScrollViewProxy) async {
        guard source == nil else { return }
        do {
            let (s, p) = try await store.api.source(sourceId)
            source = s
            parts = p
            error = nil
            guard let seq else { return }
            // Lazy rows are measured as they appear, so aim twice.
            for wait in [80, 250] {
                try await Task.sleep(for: .milliseconds(wait))
                proxy.scrollTo(anchor(seq), anchor: .center)
            }
        } catch is CancellationError {
        } catch { self.error = APIClient.describe(error) }
    }
}
