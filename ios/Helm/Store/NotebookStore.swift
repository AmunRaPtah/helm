import Foundation
import Observation
import UIKit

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
    private(set) var problems: [String: Problem] = [:]
    /// Notes changed both here and on another device: the other version.
    private(set) var conflicts: [String: NoteFull] = [:]
    /// Questions being answered, by notebook.
    private(set) var asking: [String: String] = [:]
    private(set) var askErrors: [String: FailedQuestion] = [:]
    /// Unsent notes written while the app pointed at another address, by address.
    private(set) var elsewhere: [String: [String: NoteDraft]] = [:]

    struct Problem {
        let message: String
        /// The box answered and said no, rather than being out of reach.
        var refused = false
        /// Sending the same text again can't work.
        var final = false
    }

    struct FailedQuestion {
        let question: String
        let message: String
    }

    enum Removal { case done, unsaved, failed }

    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]
    /// The address all of this belongs to. An answer from any other one is ignored.
    @ObservationIgnored private var server: String
    /// Goes up on every `reset`, so a save from before it can't touch what came after.
    @ObservationIgnored private var era = 0

    private init() {
        server = ServerConfig.load().normalizedURLString
        home = DiskCache.loadNotebook().map(NotebookHome.init(json:))
        elsewhere = DiskCache.loadNoteDrafts()
        drafts = elsewhere.removeValue(forKey: server) ?? [:]
        for n in DiskCache.loadNotes() { notes[n.id] = n }
    }

    /// The app now points at another address. Unsent notes wait for the one they were written for.
    func reset(server new: String) {
        timers.values.forEach { $0.cancel() }
        timers = [:]
        era += 1
        elsewhere[server] = drafts.isEmpty ? nil : drafts
        server = new
        drafts = elsewhere.removeValue(forKey: new) ?? [:]
        saveDrafts()
        home = nil
        homeError = nil
        details = [:]
        detailErrors = [:]
        notes = [:]
        texts = [:]
        sending = []
        problems = [:]
        conflicts = [:]
        asking = [:]
        askErrors = [:]
    }

    /// Sends notes written for another address to this one: often the same box, moved.
    func bringOver(_ from: String, _ api: APIClient) {
        guard isCurrent(api), let theirs = elsewhere.removeValue(forKey: from) else { return }
        for d in theirs.values {
            if drafts[d.id] == nil {
                drafts[d.id] = d
            } else {
                let copy = NoteDraft(id: NoteDraft.newId(), title: d.title, body: d.body)
                drafts[copy.id] = copy
            }
        }
        saveDrafts()
        flush(api, typing: true)
    }

    private func isCurrent(_ api: APIClient) -> Bool { api.config.normalizedURLString == server }

    private func saveDrafts() {
        var all = elsewhere
        if !drafts.isEmpty { all[server] = drafts }
        DiskCache.saveNoteDrafts(all)
    }

    // MARK: Lists

    func loadHome(_ api: APIClient) async {
        do {
            let v = try await api.notebook()
            guard isCurrent(api) else { return }
            home = NotebookHome(json: v)
            homeError = nil
            DiskCache.saveNotebook(v)
        } catch is CancellationError {
        } catch { if isCurrent(api) { homeError = APIClient.describe(error) } }
    }

    func loadBook(_ id: String, _ api: APIClient) async {
        do {
            guard let d = NotebookDetail(json: try await api.book(id)), isCurrent(api) else { return }
            details[id] = d
            detailErrors[id] = nil
        } catch is CancellationError {
        } catch { if isCurrent(api) { detailErrors[id] = APIClient.describe(error) } }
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
        guard isCurrent(api) else { return }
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
        if problems[id]?.final == true { problems[id] = nil }
        // An empty new note is nothing to keep, unless its earlier text may be on the box.
        drafts[id] = t.rev == nil && t.isBlank && t.sent.isEmpty ? nil : t
        saveDrafts()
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

    /// The person asked to try a refused save again.
    func retry(_ id: String, _ api: APIClient) async { await send(id, api) }

    /// Leaving a note: save now, then bring the lists up to date.
    func close(_ id: String, _ api: APIClient) {
        guard drafts[id] != nil || sending.contains(id) else { return }
        timers.removeValue(forKey: id)?.cancel()
        let book = texts[id]?.book
        Task {
            await send(id, api)
            try? await quiet(id)   // a save already under way takes the latest text with it
            await reload(book, api)
        }
    }

    /// Sends everything that is waiting. `typing` includes notes edited in the last second.
    func flush(_ api: APIClient, typing: Bool = false) {
        for id in drafts.keys where (typing || timers[id] == nil) && problems[id]?.final != true {
            timers.removeValue(forKey: id)?.cancel()
            sendSoon(id, api)
        }
    }

    /// Leaving the app: asks iOS for the time to finish the saves.
    func flushInBackground(_ api: APIClient) {
        guard !drafts.isEmpty else { return }
        let app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        func end() {
            app.endBackgroundTask(task)
            task = .invalid
        }
        task = app.beginBackgroundTask(withName: "helm-notes") { MainActor.assumeIsolated { end() } }
        flush(api, typing: true)
        let ids = Array(drafts.keys)
        Task {
            await DiskCache.outboxWritten()
            await Task.yield()   // lets the saves above start
            for id in ids { try? await quiet(id) }
            await DiskCache.outboxWritten()
            end()
        }
    }

    private func send(_ id: String, _ api: APIClient) async {
        guard isCurrent(api), conflicts[id] == nil, !sending.contains(id) else { return }
        let mine = era
        sending.insert(id)
        defer { if mine == era { sending.remove(id) } }
        var replaced = false
        while let d = drafts[id] {
            let before = d.sent, mark = d.mark
            if !before.contains(mark) { setSent(id, Array((before + [mark]).suffix(40))) }
            do {
                var saved: NoteFull
                if let rev = d.rev {
                    saved = try await api.updateNote(id, ["title": .string(d.title), "body": .string(d.body),
                                                          "rev": .number(Double(rev))])
                } else {
                    saved = try await api.createNote(d)
                }
                guard mine == era else { return }
                if saved.deleted != nil { return clash(saved) }
                if d.rev == nil {
                    // The box already had this note, with text that isn't from here.
                    if !(before + [mark]).contains(NoteDraft.mark(saved.title, saved.body)) { return clash(saved) }
                    // An earlier try got through, and the note was pinned or moved here since. Any
                    // other difference was made on another device and stays.
                    var fields: [String: JSONValue] = [:]
                    let arranged = d.arranged ?? []
                    if arranged.contains("pinned"), saved.pinned != d.pinned { fields["pinned"] = .bool(d.pinned) }
                    if arranged.contains("book"), saved.book != d.book || saved.section != d.section {
                        fields["book"] = d.book.map(JSONValue.string) ?? .null
                        fields["section"] = d.section.map(JSONValue.string) ?? .null
                    }
                    if !fields.isEmpty {
                        fields["rev"] = .number(Double(saved.rev))
                        let moved = try? await api.updateNote(id, fields)
                        guard mine == era else { return }
                        if let moved { saved = moved }
                    }
                }
                keep(saved)
                problems[id] = nil
                let landed = d.rev != nil || Self.same(d, saved)
                texts[id]?.rev = saved.rev
                if d.rev == nil {
                    texts[id]?.book = saved.book
                    texts[id]?.section = saved.section
                    texts[id]?.pinned = saved.pinned
                }
                if var now = drafts[id] {
                    if landed, now.title == d.title, now.body == d.body {
                        drafts[id] = nil
                    } else {
                        now.rev = saved.rev
                        drafts[id] = now
                    }
                }
                setSent(id, [])
            } catch is CancellationError {
                return
            } catch {
                guard mine == era else { return }
                let code = (error as? APIError)?.statusCode
                switch code {
                case 409:
                    guard let theirs = try? await api.note(id) else {
                        if mine == era { problems[id] = Problem(message: "Changed on another device", refused: true) }
                        return
                    }
                    guard mine == era else { return }
                    guard theirs.deleted == nil, let now = drafts[id],
                          now.sent.contains(NoteDraft.mark(theirs.title, theirs.body)), theirs.rev != d.rev else {
                        return clash(theirs)
                    }
                    // Our own save, whose reply was lost: carry on from it.
                    keep(theirs)
                    texts[id]?.rev = theirs.rev
                    drafts[id] = Self.same(now, theirs) ? nil : now
                    drafts[id]?.rev = theirs.rev
                    setSent(id, [])
                case 404 where !replaced:
                    // The note, or the notebook it was meant for, is gone from the box. Keep the text.
                    replaced = true
                    if d.rev == nil {
                        drafts[id]?.book = nil
                        drafts[id]?.section = nil
                        texts[id]?.book = nil
                        texts[id]?.section = nil
                    } else {
                        drafts[id]?.rev = nil
                        texts[id]?.rev = nil
                    }
                default:
                    problems[id] = Problem(message: APIClient.describe(error), refused: code != nil,
                                           final: [400, 413, 422].contains(code))
                    return
                }
            }
        }
    }

    /// Kept with the draft and the open text, because typing copies one onto the other.
    private func setSent(_ id: String, _ marks: [String]) {
        texts[id]?.sent = marks
        drafts[id]?.sent = marks
        if marks.isEmpty {
            texts[id]?.arranged = nil
            drafts[id]?.arranged = nil
        }
        saveDrafts()
    }

    private func clash(_ theirs: NoteFull) {
        problems[theirs.id] = nil
        guard drafts[theirs.id] != nil else { return }   // nothing here to disagree with
        conflicts[theirs.id] = theirs
    }

    // MARK: Changed in two places

    func keepMine(_ id: String, _ api: APIClient) async {
        guard let theirs = conflicts[id] else { return }
        do {
            var rev: Int? = theirs.rev
            if theirs.deleted != nil {
                do {
                    guard let back = try await restored(theirs, api) else { return }
                    rev = back.rev
                } catch let e as APIError where e.statusCode == 404 {
                    rev = nil   // gone from the trash too: write it again
                }
            }
            guard isCurrent(api), conflicts[id] != nil else { return }
            drafts[id]?.rev = rev
            texts[id]?.rev = rev
            conflicts[id] = nil
            setSent(id, [])
            sendSoon(id, api)
        } catch { HelmToast.error(APIClient.describe(error)) }
    }

    /// Takes the version on the card out of the trash. If it has changed since, shows the
    /// newer one instead and returns nil, so nobody's text is replaced unseen.
    private func restored(_ theirs: NoteFull, _ api: APIClient) async throws -> NoteFull? {
        do {
            return try await api.updateNote(theirs.id, ["restore": .bool(true), "rev": .number(Double(theirs.rev))])
        } catch let e as APIError where e.statusCode == 409 {
            let now = try await api.note(theirs.id)
            if isCurrent(api) {
                clash(now)
                HelmToast.info("It changed again. Here is the latest version.")
            }
            return nil
        }
    }

    func useOther(_ id: String) {
        guard let theirs = conflicts.removeValue(forKey: id) else { return }
        drop(id)
        keep(theirs)
        texts[id] = Self.text(of: theirs)
    }

    /// Saves this device's text as a second note and shows the other version here.
    func keepBoth(_ id: String, _ api: APIClient) async {
        guard var theirs = conflicts[id] else { return }
        if theirs.deleted != nil {
            do {
                guard let back = try await restored(theirs, api) else { return }
                theirs = back
            } catch { return HelmToast.error(APIClient.describe(error)) }
        }
        guard isCurrent(api), conflicts[id] != nil, let mine = drafts[id] else { return }
        conflicts[id] = theirs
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
            guard isCurrent(api) else { return }
            let from = notes[id]?.book
            // After a restart an unsent note is only in `drafts` until it is opened.
            if var t = texts[id] ?? drafts[id], t.rev == nil {
                local(&t)
                if !t.sent.isEmpty { t.arranged = (t.arranged ?? []).union(fields.keys) }
                texts[id] = t
                if drafts[id] != nil { drafts[id] = t }
                saveDrafts()
                sendSoon(id, api)
                return
            }
            let mine = era
            sending.insert(id)
            let saved: NoteFull
            do {
                defer { if mine == era { sending.remove(id) } }
                saved = try await api.updateNote(id, fields)
            }
            guard mine == era else { return }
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

    /// Moves a note to the trash with its last words. `unsaved` means the box doesn't have
    /// those, so nothing was deleted: ask, then call `discard`.
    func delete(_ id: String, _ api: APIClient) async -> Removal {
        timers.removeValue(forKey: id)?.cancel()
        do {
            try await quiet(id)
            await send(id, api)
            guard isCurrent(api) else { return .failed }
            if drafts[id] != nil { return .unsaved }
            // An empty note that never reached the box has nothing to trash.
            if let t = texts[id], t.rev == nil {
                texts[id] = nil
                return .done
            }
            try await remove(id, api)
            HelmToast.success("Moved to the trash")
            return .done
        } catch is CancellationError {
            return .failed
        } catch {
            HelmToast.error(APIClient.describe(error))
            return .failed
        }
    }

    /// Deletes, or returns the question to put to the person first.
    func deleteOrAsk(_ id: String, _ api: APIClient, then done: @escaping @MainActor () -> Void = {}) async -> HelmConfirm? {
        switch await delete(id, api) {
        case .done: done()
        case .failed: break
        case .unsaved:
            let onBox = (drafts[id]?.rev ?? conflicts[id]?.rev) != nil
            return HelmConfirm(title: "Delete without saving?",
                               message: onBox ? "Your latest changes haven't reached the box and will be lost. The version there goes to the trash."
                                   : "This note hasn't reached the box, so it can't go to the trash. It will be gone for good.",
                               button: "Delete") {
                if await self.discard(id, api) { done() }
            }
        }
        return nil
    }

    /// Deletes a note whose latest text never reached the box. That text is gone for good.
    func discard(_ id: String, _ api: APIClient) async -> Bool {
        do {
            try await quiet(id)
            let neverSaved = (drafts[id] ?? texts[id])?.rev == nil && conflicts[id] == nil
            do {
                try await remove(id, api)
            } catch let e as APIError where e.statusCode == 404 {
                forget(id)
            } catch where neverSaved {
                // Out of reach, and as far as we know the box never had it.
                forget(id)
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            HelmToast.error(APIClient.describe(error))
            return false
        }
    }

    private func remove(_ id: String, _ api: APIClient) async throws {
        let book = texts[id]?.book ?? notes[id]?.book
        try await api.deleteNote(id)
        guard isCurrent(api) else { return }
        forget(id)
        await reload(book, api)
    }

    private func forget(_ id: String) {
        drop(id)
        conflicts[id] = nil
        texts[id] = nil
        notes[id] = nil
        saveNotes()
    }

    /// Waits until no save of this note is under way.
    private func quiet(_ id: String) async throws {
        while sending.contains(id) { try await Task.sleep(for: .milliseconds(60)) }
    }

    private func drop(_ id: String) {
        timers.removeValue(forKey: id)?.cancel()
        drafts[id] = nil
        problems[id] = nil
        saveDrafts()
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

    /// The box tidies titles, so spaces there don't count as a difference.
    private static func same(_ d: NoteDraft, _ n: NoteFull) -> Bool {
        d.mark == NoteDraft.mark(n.title, n.body)
    }

    // MARK: Questions

    /// Keeps going when the screen closes; the answer is stored on the box.
    func ask(_ question: String, book: String, _ api: APIClient) {
        guard asking[book] == nil else { return }
        asking[book] = question
        askErrors[book] = nil
        let had = Set(details[book]?.answers.map(\.id) ?? [])
        Task {
            var failure: String?
            do { try await api.ask(question, book: book) } catch { failure = APIClient.describe(error) }
            // Also after a failure: the answer may be there and only the reply lost.
            await loadBook(book, api)
            guard isCurrent(api) else { return }
            if let failure, details[book]?.answers.contains(where: { $0.question == question && !had.contains($0.id) }) != true {
                askErrors[book] = FailedQuestion(question: question, message: failure)
            }
            asking[book] = nil
        }
    }

    func dismissAskError(_ book: String) { askErrors[book] = nil }
}
