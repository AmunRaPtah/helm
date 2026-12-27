import Foundation
import Observation

/// The Notebook's data. What is typed is on this device at once and reaches the box a
/// moment later; nothing is dropped until the box has confirmed it.
@MainActor @Observable
final class NotebookStore {
    static let shared = NotebookStore()

    private(set) var home: NotebookHome?
    private(set) var homeError: String?
    private(set) var details: [String: NotebookDetail] = [:]
    private(set) var detailErrors: [String: String] = [:]
    /// Notes as the box last sent them.
    private(set) var notes: [String: NoteFull] = [:]
    /// The text an open note shows. Its `rev` is the version the text is based on.
    private(set) var texts: [String: NoteDraft] = [:]
    /// Text the box does not have yet.
    private(set) var drafts: [String: NoteDraft] = [:]
    private(set) var sending: Set<String> = []
    private(set) var problems: [String: String] = [:]
    /// Notes changed both here and on another device: the other version.
    private(set) var conflicts: [String: NoteFull] = [:]
    /// Questions being answered, by notebook.
    private(set) var asking: [String: String] = [:]
    private(set) var askErrors: [String: String] = [:]

    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]

    private init() {
        home = DiskCache.loadNotebook().map(NotebookHome.init(json:))
        drafts = DiskCache.loadNoteDrafts()
        for n in DiskCache.loadNotes() { notes[n.id] = n }
    }

    // MARK: Lists

    func loadHome(_ api: APIClient) async {
        do {
            let v = try await api.notebook()
            home = NotebookHome(json: v)
            homeError = nil
            DiskCache.saveNotebook(v)
        } catch is CancellationError {
        } catch { homeError = APIClient.describe(error) }
    }

    func loadBook(_ id: String, _ api: APIClient) async {
        do {
            guard let d = NotebookDetail(json: try await api.book(id)) else { return }
            details[id] = d
            detailErrors[id] = nil
        } catch is CancellationError {
        } catch { detailErrors[id] = APIClient.describe(error) }
    }

    private func reload(_ book: String?, _ api: APIClient) async {
        await loadHome(api)
        if let book, details[book] != nil { await loadBook(book, api) }
    }

    /// Runs a change, then reloads what it touched. Failures show as a toast.
    @discardableResult
    func perform(_ api: APIClient, book: String? = nil, _ work: () async throws -> Void) async -> Bool {
        do {
            try await work()
            await reload(book, api)
            return true
        } catch is CancellationError {
            return false
        } catch {
            HelmToast.error(APIClient.describe(error))
            return false
        }
    }

    func forgetBook(_ id: String) { details[id] = nil }

    // MARK: One note

    /// Shows a note from what is on the device. Call `refresh` next.
    func open(_ t: NoteTarget) {
        if let d = drafts[t.id] {
            texts[t.id] = d
        } else if let n = notes[t.id] {
            texts[t.id] = Self.text(of: n)
        } else if t.isNew, texts[t.id] == nil {
            texts[t.id] = NoteDraft(id: t.id, title: "", body: t.checklist ? "- [ ] " : "", book: t.book, section: t.section)
        }
    }

    func refresh(_ id: String, _ api: APIClient) async throws {
        let n = try await api.note(id)
        // A save that finished meanwhile is newer than this answer.
        if let have = notes[id], have.rev > n.rev { return }
        keep(n)
        if drafts[id] == nil, texts[id]?.rev != n.rev { texts[id] = Self.text(of: n) }
    }

    func edit(_ id: String, title: String? = nil, body: String? = nil, _ api: APIClient) {
        guard var t = texts[id] else { return }
        if let title { t.title = title }
        if let body { t.body = body }
        t.edited = Date()
        texts[id] = t
        // An empty new note is nothing to keep.
        drafts[id] = t.rev == nil && t.isBlank ? nil : t
        DiskCache.saveNoteDrafts(drafts)
        timers[id]?.cancel()
        timers[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.timers[id] = nil
            self.sendSoon(id, api)
        }
    }

    /// On its own task, so leaving the screen can't stop a save half way.
    func sendSoon(_ id: String, _ api: APIClient) {
        Task { await send(id, api) }
    }

    /// Leaving a note: save now, then bring the lists up to date.
    func close(_ id: String, _ api: APIClient) {
        guard drafts[id] != nil || sending.contains(id) else { return }
        timers.removeValue(forKey: id)?.cancel()
        let book = texts[id]?.book
        Task {
            await send(id, api)
            await reload(book, api)
        }
    }

    /// Sends everything that is waiting. `typing` includes notes edited in the last second.
    func flush(_ api: APIClient, typing: Bool = false) {
        for id in drafts.keys where typing || timers[id] == nil {
            timers.removeValue(forKey: id)?.cancel()
            sendSoon(id, api)
        }
    }

    private func send(_ id: String, _ api: APIClient) async {
        guard conflicts[id] == nil, !sending.contains(id) else { return }
        sending.insert(id)
        defer { sending.remove(id) }
        var replaced = false
        while let d = drafts[id] {
            do {
                let saved: NoteFull
                if let rev = d.rev {
                    saved = try await api.updateNote(id, ["title": .string(d.title), "body": .string(d.body),
                                                          "rev": .number(Double(rev))])
                } else {
                    saved = try await api.createNote(d)
                    // An earlier try got through and the note has changed since.
                    if saved.rev > 1, !Self.same(d, saved) { return clash(saved) }
                }
                keep(saved)
                problems[id] = nil
                let landed = d.rev != nil || Self.same(d, saved)
                texts[id]?.rev = saved.rev
                if d.rev == nil {
                    texts[id]?.book = saved.book
                    texts[id]?.section = saved.section
                }
                if var now = drafts[id] {
                    if landed, now.title == d.title, now.body == d.body {
                        drafts[id] = nil
                    } else {
                        now.rev = saved.rev
                        drafts[id] = now
                    }
                }
                DiskCache.saveNoteDrafts(drafts)
            } catch is CancellationError {
                return
            } catch {
                switch (error as? APIError)?.statusCode {
                case 409:
                    guard let theirs = try? await api.note(id) else {
                        problems[id] = "Changed on another device"
                        return
                    }
                    if theirs.deleted == nil, let now = drafts[id], Self.same(now, theirs) {
                        drafts[id] = nil
                        texts[id]?.rev = theirs.rev
                        keep(theirs)
                        DiskCache.saveNoteDrafts(drafts)
                        return
                    }
                    return clash(theirs)
                case 404 where !replaced:
                    // The note, or the notebook it was meant for, is gone from the box. Keep the text.
                    replaced = true
                    if d.rev == nil {
                        drafts[id]?.book = nil
                        drafts[id]?.section = nil
                    } else {
                        drafts[id]?.rev = nil
                    }
                default:
                    problems[id] = APIClient.describe(error)
                    return
                }
            }
        }
    }

    private func clash(_ theirs: NoteFull) {
        problems[theirs.id] = nil
        conflicts[theirs.id] = theirs
    }

    // MARK: Changed in two places

    func keepMine(_ id: String, _ api: APIClient) async {
        guard let theirs = conflicts[id] else { return }
        do {
            let rev = theirs.deleted == nil ? theirs.rev : try await api.updateNote(id, ["restore": .bool(true)]).rev
            drafts[id]?.rev = rev
            texts[id]?.rev = rev
            conflicts[id] = nil
            sendSoon(id, api)
        } catch { HelmToast.error(APIClient.describe(error)) }
    }

    func useOther(_ id: String) {
        guard let theirs = conflicts.removeValue(forKey: id) else { return }
        drop(id)
        keep(theirs)
        texts[id] = Self.text(of: theirs)
    }

    /// Saves this device's text as a second note and shows the other version here.
    func keepBoth(_ id: String, _ api: APIClient) {
        guard let theirs = conflicts[id], let mine = drafts[id] else { return }
        let copy = NoteDraft(id: NoteDraft.newId(), title: "\(mine.name) (this iPhone)", body: mine.body,
                             book: theirs.book, section: theirs.section)
        drafts[copy.id] = copy
        useOther(id)
        sendSoon(copy.id, api)
        HelmToast.success("Your version is saved as a second note")
    }

    // MARK: Pin, move, delete

    func pin(_ id: String, _ on: Bool, _ api: APIClient) async {
        await change(id, ["pinned": .bool(on)], api) { $0.pinned = on }
    }

    func move(_ id: String, book: String?, section: String?, _ api: APIClient) async {
        await change(id, ["book": book.map(JSONValue.string) ?? .null,
                          "section": section.map(JSONValue.string) ?? .null], api) {
            $0.book = book
            $0.section = section
        }
    }

    private func change(_ id: String, _ fields: [String: JSONValue], _ api: APIClient,
                        _ local: (inout NoteDraft) -> Void) async {
        do {
            try await quiet(id)
            let from = notes[id]?.book
            if var t = texts[id], t.rev == nil {
                local(&t)
                texts[id] = t
                if drafts[id] != nil { drafts[id] = t }
                DiskCache.saveNoteDrafts(drafts)
                sendSoon(id, api)
                return
            }
            sending.insert(id)
            let saved: NoteFull
            do {
                defer { sending.remove(id) }
                saved = try await api.updateNote(id, fields)
            }
            keep(saved)
            // Only when nobody else changed the text in between.
            if texts[id]?.rev == saved.rev - 1 { texts[id]?.rev = saved.rev }
            if drafts[id]?.rev == saved.rev - 1 { drafts[id]?.rev = saved.rev }
            texts[id]?.book = saved.book
            texts[id]?.section = saved.section
            texts[id]?.pinned = saved.pinned
            if drafts[id] != nil { sendSoon(id, api) }
            await reload(saved.book, api)
            if from != saved.book { await reload(from, api) }
        } catch is CancellationError {
        } catch { HelmToast.error(APIClient.describe(error)) }
    }

    /// Moves a note to the trash, last words included. False when that failed.
    func delete(_ id: String, _ api: APIClient) async -> Bool {
        timers.removeValue(forKey: id)?.cancel()
        do {
            try await quiet(id)
            let book = texts[id]?.book ?? notes[id]?.book
            if let d = drafts[id], d.rev != nil { await send(id, api) }
            // A note that never reached the box only exists here.
            if let t = texts[id] ?? drafts[id], t.rev == nil {} else {
                try await api.deleteNote(id)
            }
            drop(id)
            conflicts[id] = nil
            texts[id] = nil
            notes[id] = nil
            saveNotes()
            await reload(book, api)
            return true
        } catch is CancellationError {
            return false
        } catch {
            HelmToast.error(APIClient.describe(error))
            return false
        }
    }

    /// Waits until no save of this note is under way.
    private func quiet(_ id: String) async throws {
        while sending.contains(id) { try await Task.sleep(for: .milliseconds(60)) }
    }

    private func drop(_ id: String) {
        timers.removeValue(forKey: id)?.cancel()
        drafts[id] = nil
        problems[id] = nil
        DiskCache.saveNoteDrafts(drafts)
    }

    private func keep(_ n: NoteFull) {
        notes[n.id] = n
        saveNotes()
    }

    private func saveNotes() {
        DiskCache.saveNotes(Array(notes.values.sorted { $0.updated > $1.updated }.prefix(60)))
    }

    private static func text(of n: NoteFull) -> NoteDraft {
        NoteDraft(id: n.id, title: n.title, body: n.body, book: n.book, section: n.section, pinned: n.pinned, rev: n.rev)
    }

    /// The box tidies spaces in titles, so those don't count as a difference.
    private static func same(_ d: NoteDraft, _ n: NoteFull) -> Bool {
        func tidy(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return d.body == n.body && tidy(d.title) == tidy(n.title)
    }

    // MARK: Questions

    /// Keeps going when the screen closes; the answer is stored on the box.
    func ask(_ question: String, book: String, _ api: APIClient) {
        guard asking[book] == nil else { return }
        asking[book] = question
        askErrors[book] = nil
        Task {
            do {
                try await api.ask(question, book: book)
                await loadBook(book, api)
            } catch { askErrors[book] = APIClient.describe(error) }
            asking[book] = nil
        }
    }
}
