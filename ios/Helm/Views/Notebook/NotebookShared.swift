import SwiftUI

/// A note to open. New notes get their id here, before the box knows them.
struct NoteTarget: Hashable {
    let id: String
    var isNew = false
    var book: String?
    var section: String?
    var checklist = false

    static func new(book: String? = nil, section: String? = nil, checklist: Bool = false) -> NoteTarget {
        NoteTarget(id: NoteDraft.newId(), isNew: true, book: book, section: section, checklist: checklist)
    }
}

enum NotebookStyle {
    static func tint(_ color: String) -> Color {
        switch color {
        case "blue": return HelmColor.Category.blue
        case "amber": return HelmColor.Category.orange
        case "violet": return HelmColor.Category.violet
        case "rose": return Color(hex: 0xFF9DBB)
        case "teal": return HelmColor.Category.teal
        default: return HelmColor.lime
        }
    }

    static func counts(_ b: NotebookBook) -> String {
        var parts = [MissionStyle.plural(b.notes, "note")]
        if b.sources > 0 { parts.append(MissionStyle.plural(b.sources, "source")) }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// One note in a list, with pin, move and delete.
struct NoteRow: View {
    @Environment(AppStore.self) private var store
    let note: NoteBrief
    /// The notebook's name, where the list mixes notebooks.
    var bookName: String?
    @State private var pending: HelmConfirm?

    private var notebook: NotebookStore { .shared }

    var body: some View {
        NavigationLink(value: MissionRoute.note(NoteTarget(id: note.id))) {
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                HStack(spacing: HelmSpace.sm) {
                    Text(note.name)
                        .font(HelmFont.body.weight(.medium))
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(1)
                    if note.pinned {
                        Image(systemName: "pin.fill")
                            .font(HelmFont.caption)
                            .foregroundStyle(HelmColor.textSecondary)
                            .accessibilityLabel("Pinned")
                    }
                }
                if !note.preview.isEmpty {
                    Text(note.preview)
                        .font(HelmFont.subhead)
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(2)
                }
                HStack(spacing: HelmSpace.sm) {
                    Text(details).lineLimit(1)
                    if note.todo + note.done > 0 {
                        Label("\(note.done) of \(note.todo + note.done)", systemImage: "checklist")
                            .labelStyle(TightLabelStyle())
                            .accessibilityLabel("\(note.done) of \(note.todo + note.done) done")
                    }
                }
                .font(HelmFont.caption)
                .monospacedDigit()
                .foregroundStyle(HelmColor.muted)
            }
            .padding(.vertical, HelmSpace.xs)
        }
        .swipeActions(edge: .leading) {
            pinButton.tint(HelmColor.raised)
        }
        .swipeActions(edge: .trailing) {
            deleteButton
        }
        .contextMenu {
            pinButton
            NoteMoveMenu(id: note.id, book: note.book, section: note.section)
            deleteButton
        }
        .helmConfirm($pending)
        .helmRow()
    }

    private var details: String {
        [bookName, MissionStyle.ago(note.updated)].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    private var pinButton: some View {
        Button {
            Task { await notebook.pin(note.id, !note.pinned, store.api) }
        } label: {
            Label(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash" : "pin")
        }
    }

    private var deleteButton: some View {
        Button(role: .destructive) {
            Task {
                if let ask = await notebook.deleteOrAsk(note.id, store.api) { pending = ask }
            }
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}

/// "Move to": another notebook, a section of this one, or no notebook.
struct NoteMoveMenu: View {
    @Environment(AppStore.self) private var store
    let id: String
    let book: String?
    let section: String?

    var body: some View {
        let notebook = NotebookStore.shared
        Menu {
            Picker("Notebook", selection: Binding(get: { book ?? "" }, set: { b in
                move(b.isEmpty ? nil : b, nil)
            })) {
                Text("Quick notes").tag("")
                ForEach(notebook.home?.books ?? []) { Text($0.title).tag($0.id) }
            }
            if let book, let sections = notebook.details[book]?.sections, !sections.isEmpty {
                Picker("Section", selection: Binding(get: { section ?? "" }, set: { s in
                    move(book, s.isEmpty ? nil : s)
                })) {
                    Text("No section").tag("")
                    ForEach(sections) { Text($0.title).tag($0.id) }
                }
            }
        } label: {
            Label("Move to", systemImage: "folder")
        }
    }

    private func move(_ b: String?, _ s: String?) {
        guard b != book || s != section else { return }
        Task { await NotebookStore.shared.move(id, book: b, section: s, store.api) }
    }
}

/// A summary written on the box, or the button that asks for one.
struct NotebookSummaryCard: View {
    @Environment(AppStore.self) private var store
    let summary: NotebookSummary?
    let make: @MainActor (APIClient) async throws -> Void
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            if let s = summary {
                HStack {
                    Text("Summary").font(HelmFont.subhead.weight(.semibold)).foregroundStyle(HelmColor.muted)
                    Spacer()
                    if !working {
                        Button("Update", action: run)
                            .font(HelmFont.subhead)
                            .foregroundStyle(HelmColor.lime)
                            .frame(minHeight: 44)
                    }
                }
                MarkdownView(text: s.text)
                Text(note(s)).font(HelmFont.caption).foregroundStyle(HelmColor.muted)
            } else if !working {
                Button(action: run) { Label("Summarise", systemImage: "text.badge.star").labelStyle(TightLabelStyle()) }
                    .buttonStyle(HelmSecondaryButtonStyle())
            }
            if working { ThinkingIndicator(label: "Reading and summarising") }
            if let error { HelmErrorCard(message: error, dismiss: { self.error = nil }) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ s: NotebookSummary) -> String {
        let when = "Written \(MissionStyle.ago(s.created))"
        return s.covered < 0.995 ? "\(when) from the first \(max(1, Int(s.covered * 100)))% of the text" : when
    }

    private func run() {
        working = true
        error = nil
        let api = store.api
        Task {
            do { try await make(api) } catch { self.error = APIClient.describe(error) }
            working = false
        }
    }
}

/// Create a notebook, or change its name, colour and linked track.
struct NotebookSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let book: NotebookBook?
    var saved: (NotebookBook) -> Void = { _ in }

    @State private var title: String
    @State private var color: String
    @State private var track: String
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    init(book: NotebookBook? = nil, title: String = "", track: String = "", saved: @escaping (NotebookBook) -> Void = { _ in }) {
        self.book = book
        self.saved = saved
        _title = State(initialValue: book?.title ?? title)
        _color = State(initialValue: book?.color ?? "lime")
        _track = State(initialValue: book?.track ?? track)
    }

    private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $title)
                        .focused($focused)
                        .submitLabel(.done)
                        .accessibilityIdentifier("notebook-title")
                }
                .listRowBackground(HelmColor.surface)
                Section("Colour") {
                    HStack(spacing: 0) {
                        ForEach(NotebookBook.colors, id: \.self) { c in
                            Button {
                                Haptics.selection()
                                color = c
                            } label: {
                                Circle()
                                    .fill(NotebookStyle.tint(c))
                                    .frame(width: 26, height: 26)
                                    .padding(4)
                                    .overlay(Circle().strokeBorder(color == c ? HelmColor.textPrimary : .clear, lineWidth: 2))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(c.capitalized)
                            .accessibilityAddTraits(color == c ? .isSelected : [])
                        }
                    }
                }
                .listRowBackground(HelmColor.surface)
                Section {
                    Picker("R&D track", selection: $track) {
                        Text("None").tag("")
                        ForEach(tracks) { Text($0.name).tag($0.id) }
                    }
                } footer: {
                    Text("A linked notebook also shows on the track's page.")
                }
                .listRowBackground(HelmColor.surface)
                if let error { HelmErrorCard(message: error).missionPlainRow() }
            }
            .helmScreen()
            .navigationTitle(book == nil ? "New notebook" : "Edit notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(book == nil ? "Create" : "Save", action: save).disabled(name.isEmpty || saving)
                }
            }
            .task {
                await MissionStore.shared.ensureFull(store.api)
            }
            .onAppear { if book == nil { focused = true } }
        }
        .presentationDetents([.medium, .large])
    }

    private var tracks: [MissionTrack] {
        (MissionStore.shared.data?.tracks ?? []).sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    private func save() {
        saving = true
        error = nil
        let api = store.api
        Task {
            do {
                let b = try await api.saveBook(book?.id, title: name, color: color, track: track)
                await NotebookStore.shared.loadHome(api)
                if book != nil { await NotebookStore.shared.loadBook(b.id, api) }
                dismiss()
                saved(b)
            } catch { self.error = APIClient.describe(error) }
            saving = false
        }
    }
}
