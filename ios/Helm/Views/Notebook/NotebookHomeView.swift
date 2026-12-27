import SwiftUI

/// The Notebook: quick notes, notebooks and what was written last.
struct NotebookHomeView: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var notebook = NotebookStore.shared
    @State private var query = ""
    @State private var hits: [NotebookHit]?
    @State private var searchError: String?
    @State private var newBook = false

    private var words: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            if !words.isEmpty {
                NotebookHitRows(hits: hits, error: searchError, books: notebook.home?.books ?? [])
            } else if let h = notebook.home {
                if let e = notebook.homeError {
                    HelmErrorCard(message: e, retry: { await notebook.loadHome(store.api) }).missionPlainRow()
                }
                unsaved
                if isEmpty(h) { empty } else { lists(h) }
            } else if let e = notebook.homeError {
                HelmLoadFailed(message: e, retry: { await notebook.loadHome(store.api) }).missionPlainRow()
            } else {
                MissionLoadingRows()
            }
        }
        .helmScreen()
        .navigationTitle("Notebook")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search notes and sources")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { nav.push(.note(.new())) } label: { Label("Note", systemImage: "square.and.pencil") }
                    Button { nav.push(.note(.new(checklist: true))) } label: { Label("Checklist", systemImage: "checklist") }
                    Button { newBook = true } label: { Label("Notebook", systemImage: "book.closed") }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add")
                .accessibilityIdentifier("notebook-add")
            }
        }
        .sheet(isPresented: $newBook) { NotebookSheet { nav.push(.book($0.id)) } }
        .refreshable {
            notebook.flush(store.api, typing: true)
            await notebook.loadHome(store.api)
        }
        .task { await notebook.loadHome(store.api) }
        .task(id: words) {
            hits = nil
            searchError = nil
            guard !words.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
                hits = try await store.api.notebookSearch(words)
            } catch is CancellationError {
            } catch { searchError = APIClient.describe(error) }
        }
    }

    private func isEmpty(_ h: NotebookHome) -> Bool {
        h.books.isEmpty && h.pinned.isEmpty && h.quick.isEmpty && h.recent.isEmpty && h.trash == 0
    }

    private var empty: some View {
        HelmEmptyState(title: "Nothing written yet",
                       message: "Jot a quick note, or make a notebook and add papers and links to ask questions about.",
                       systemImage: "book.closed") {
            VStack(spacing: HelmSpace.sm) {
                Button("New note") { nav.push(.note(.new())) }.buttonStyle(HelmPrimaryButtonStyle())
                Button("New notebook") { newBook = true }.buttonStyle(HelmSecondaryButtonStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .missionPlainRow()
    }

    /// Notes that could not be sent, or that changed in two places.
    @ViewBuilder private var unsaved: some View {
        ForEach(notebook.elsewhere.keys.sorted(), id: \.self) { address in
            let n = notebook.elsewhere[address]?.count ?? 0
            VStack(alignment: .leading, spacing: HelmSpace.sm) {
                Text(n == 1 ? "1 unsent note was written for \(address)" : "\(n) unsent notes were written for \(address)")
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textPrimary)
                Button("Send here instead") { notebook.bringOver(address, store.api) }
                    .buttonStyle(HelmSecondaryButtonStyle())
            }
            .missionCard()
            .missionPlainRow()
        }
        let stuck = notebook.drafts.values
            .filter { notebook.problems[$0.id] != nil || notebook.conflicts[$0.id] != nil }
            .sorted { $0.edited > $1.edited }
        if !stuck.isEmpty {
            Section {
                ForEach(stuck) { d in
                    NavigationLink(value: MissionRoute.note(NoteTarget(id: d.id))) {
                        HelmNavRow(title: d.name.isEmpty ? "New note" : d.name,
                                   subtitle: notebook.conflicts[d.id] != nil ? "Changed on another device too"
                                       : "On this iPhone only for now",
                                   systemImage: "icloud.slash", chevron: false)
                    }
                    .helmRow()
                }
            } header: {
                HelmSectionHeader(title: "Not saved to the box yet", trailing: "\(stuck.count)")
            }
        }
    }

    @ViewBuilder private func lists(_ h: NotebookHome) -> some View {
        let names = Dictionary(h.books.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        notes("Pinned", h.pinned, names)
        Section {
            ForEach(h.books) { b in
                NavigationLink(value: MissionRoute.book(b.id)) { BookLabel(book: b) }
                    .accessibilityIdentifier("notebook-\(b.id)")
                    .helmRow()
            }
            if h.books.isEmpty {
                Button { newBook = true } label: {
                    Label("New notebook", systemImage: "plus").foregroundStyle(HelmColor.lime)
                }
                .frame(minHeight: 44)
                .helmRow()
            }
        } header: {
            HelmSectionHeader(title: "Notebooks", trailing: h.books.isEmpty ? nil : "\(h.books.count)")
        }
        notes("Quick notes", h.quick, [:])
        let shown = Set((h.pinned + h.quick).map(\.id))
        notes("Recent", h.recent.filter { !shown.contains($0.id) }, names)
        if h.trash > 0 {
            Section {
                NavigationLink(value: MissionRoute.notebookTrash) {
                    HelmNavRow(title: "Trash", subtitle: MissionStyle.plural(h.trash, "note"), systemImage: "trash", chevron: false)
                }
                .helmRow()
            }
        }
    }

    @ViewBuilder private func notes(_ title: String, _ rows: [NoteBrief], _ names: [String: String]) -> some View {
        if !rows.isEmpty {
            Section {
                ForEach(rows) { n in NoteRow(note: n, bookName: n.book.flatMap { names[$0] }) }
            } header: {
                HelmSectionHeader(title: title)
            }
        }
    }
}

struct BookLabel: View {
    let book: NotebookBook

    var body: some View {
        HStack(spacing: HelmSpace.md) {
            HelmIconTile(systemImage: "book.closed.fill", tint: NotebookStyle.tint(book.color))
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(HelmFont.body.weight(.medium))
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(2)
                Text(NotebookStyle.counts(book))
                    .font(HelmFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, HelmSpace.xs)
        .accessibilityElement(children: .combine)
    }
}

private struct NotebookHitRows: View {
    let hits: [NotebookHit]?
    let error: String?
    let books: [NotebookBook]

    var body: some View {
        if let error {
            HelmErrorCard(message: error).missionPlainRow()
        } else if let hits {
            if hits.isEmpty {
                MissionEmptyRow(title: "No matches", message: "Nothing in your notes or sources has all of those words.",
                                systemImage: "magnifyingglass")
            } else {
                Section {
                    ForEach(hits) { h in
                        NavigationLink(value: route(h)) {
                            HelmNavRow(title: h.name.isEmpty ? "New note" : h.name, subtitle: subtitle(h),
                                       systemImage: h.kind == "source" ? "doc.text.magnifyingglass" : "note.text", chevron: false)
                        }
                        .helmRow()
                    }
                }
            }
        } else {
            MissionLoadingRows()
        }
    }

    private func route(_ h: NotebookHit) -> MissionRoute {
        h.kind == "source" ? .source(h.target, nil) : .note(NoteTarget(id: h.target))
    }

    private func subtitle(_ h: NotebookHit) -> String {
        let book = books.first { $0.id == h.book }?.title
        return [book, h.snippet].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }
}

/// Deleted notes, kept for a month.
struct NotebookTrashView: View {
    @Environment(AppStore.self) private var store
    @State private var notes: [NoteBrief]?
    @State private var days = 30
    @State private var error: String?
    @State private var pending: HelmConfirm?

    var body: some View {
        List {
            if let error { HelmErrorCard(message: error, retry: { await load() }).missionPlainRow() }
            if let notes {
                if notes.isEmpty {
                    MissionEmptyRow(title: "Trash is empty", message: "Deleted notes stay here for \(days) days.",
                                    systemImage: "trash")
                } else {
                    Section {
                        ForEach(notes) { row($0) }
                    } footer: {
                        Text("Notes are removed for good after \(days) days.")
                            .font(HelmFont.caption).foregroundStyle(HelmColor.muted)
                    }
                }
            } else if error == nil {
                MissionLoadingRows()
            }
        }
        .helmScreen()
        .navigationTitle("Trash")
        .navigationBarTitleDisplayMode(.inline)
        .helmConfirm($pending)
        .refreshable { await load() }
        .task { await load() }
    }

    private func row(_ n: NoteBrief) -> some View {
        HStack(spacing: HelmSpace.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(n.name).font(HelmFont.body).foregroundStyle(HelmColor.textPrimary).lineLimit(1)
                Text("Deleted \(MissionStyle.ago(n.deleted))").font(HelmFont.caption).foregroundStyle(HelmColor.muted)
            }
            Spacer(minLength: 0)
            Button("Restore") {
                Task {
                    let api = store.api
                    if await NotebookStore.shared.perform(api, book: n.book, { _ = try await api.updateNote(n.id, ["restore": .bool(true)]) }) {
                        HelmToast.success("Restored")
                        await load()
                    }
                }
            }
            .font(HelmFont.subhead)
            .foregroundStyle(HelmColor.lime)
            .frame(minHeight: 44)
            .buttonStyle(.borderless)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                pending = HelmConfirm(title: "Delete \u{201C}\(n.name)\u{201D} for good?", message: "This can't be undone.",
                                      button: "Delete") {
                    let api = store.api
                    if await NotebookStore.shared.perform(api, { try await api.deleteNote(n.id, forever: true) }) { await load() }
                }
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(HelmColor.danger)
        }
        .helmRow()
    }

    private func load() async {
        do {
            let t = try await store.api.notebookTrash()
            notes = t.notes
            days = t.days
            error = nil
        } catch is CancellationError {
        } catch { self.error = APIClient.describe(error) }
    }
}

// MARK: - Ways in from the rest of Mission

/// The Notebook card on the Mission home, with a button for a quick note.
struct MissionNotebookSection: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var notebook = NotebookStore.shared

    var body: some View {
        Section {
            HStack(spacing: 0) {
                Button {
                    Haptics.tap()
                    nav.push(.notebook)
                } label: {
                    VStack(alignment: .leading, spacing: HelmSpace.xs) {
                        Label("Notebook", systemImage: "book.closed")
                            .font(HelmFont.subhead)
                            .foregroundStyle(HelmColor.textSecondary)
                        Text(line)
                            .font(HelmFont.body)
                            .foregroundStyle(HelmColor.textPrimary)
                            .lineLimit(1)
                    }
                    .padding(HelmSpace.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("mission-browse-notebook")
                Button {
                    Haptics.tap()
                    nav.push(.note(.new()))
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.body.weight(.medium))
                        .foregroundStyle(HelmColor.lime)
                        .frame(width: 56)
                        .frame(minHeight: 44, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("New quick note")
                .accessibilityIdentifier("mission-quick-note")
            }
            .helmCard()
            .missionPlainRow()
        }
        .task { await notebook.loadHome(store.api) }
    }

    private var line: String {
        guard let h = notebook.home else { return "Notes, sources and answers" }
        if let n = (h.pinned + h.recent).max(by: { $0.updated < $1.updated }) { return n.name }
        return h.books.isEmpty ? "Notes, sources and answers" : MissionStyle.plural(h.books.count, "notebook")
    }
}

/// The notebooks linked to an R&D track.
struct TrackNotebooksCard: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var notebook = NotebookStore.shared
    @State private var adding = false
    let track: MissionTrack

    var body: some View {
        let books = (notebook.home?.books ?? []).filter { $0.track == track.id }
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "Notebook")
            ForEach(books) { b in
                Button {
                    Haptics.tap()
                    nav.push(.book(b.id))
                } label: { BookLabel(book: b).contentShape(Rectangle()) }
                    .buttonStyle(.pressable)
            }
            if books.isEmpty {
                Button { adding = true } label: { Label("Start a notebook for this track", systemImage: "plus") }
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.lime)
                    .frame(minHeight: 44)
            }
        }
        .missionCard()
        .sheet(isPresented: $adding) {
            NotebookSheet(title: track.name, track: track.id) { nav.push(.book($0.id)) }
        }
        .task { await notebook.loadHome(store.api) }
    }
}
