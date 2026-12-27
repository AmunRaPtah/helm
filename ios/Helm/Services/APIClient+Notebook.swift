import Foundation

/// Notebook endpoints (helmd notebook.py). See PROTOCOL.md "Notebook".
extension APIClient {
    func notebook() async throws -> JSONValue { try await request("GET", "/notebook") }

    func notebookSearch(_ q: String, book: String? = nil) async throws -> [NotebookHit] {
        var query = [URLQueryItem(name: "q", value: q)]
        if let book { query.append(URLQueryItem(name: "book", value: book)) }
        let v = try await request("GET", "/notebook/search", query: query)
        return v["hits"]?.array?.compactMap(NotebookHit.init(json:)) ?? []
    }

    func notebookTrash() async throws -> (notes: [NoteBrief], days: Int) {
        let v = try await request("GET", "/notebook/trash")
        return (v["notes"]?.array?.compactMap(NoteBrief.init(json:)) ?? [], v["days"]?.int ?? 30)
    }

    // MARK: Notebooks and sections

    func book(_ id: String) async throws -> JSONValue { try await request("GET", "/notebook/books/\(encode(id))") }

    /// Creates a notebook, or changes one when `id` is given. An empty track unlinks it.
    func saveBook(_ id: String?, title: String, color: String, track: String) async throws -> NotebookBook {
        let body: JSONValue = .object(["title": .string(title), "color": .string(color), "track": .string(track)])
        let v = if let id {
            try await request("PATCH", "/notebook/books/\(encode(id))", body: body)
        } else {
            try await request("POST", "/notebook/books", body: body)
        }
        return try decoded(v, NotebookBook.init(json:))
    }

    func deleteBook(_ id: String) async throws { _ = try await request("DELETE", "/notebook/books/\(encode(id))") }

    func addSection(_ title: String, book: String) async throws {
        _ = try await request("POST", "/notebook/books/\(encode(book))/sections", body: .object(["title": .string(title)]))
    }

    func renameSection(_ id: String, title: String) async throws {
        _ = try await request("PATCH", "/notebook/sections/\(encode(id))", body: .object(["title": .string(title)]))
    }

    func deleteSection(_ id: String) async throws { _ = try await request("DELETE", "/notebook/sections/\(encode(id))") }

    // MARK: Notes

    func note(_ id: String) async throws -> NoteFull {
        try decoded(await request("GET", "/notebook/notes/\(encode(id))"), NoteFull.init(json:))
    }

    func createNote(_ d: NoteDraft) async throws -> NoteFull {
        var body: [String: JSONValue] = ["id": .string(d.id), "title": .string(d.title), "body": .string(d.body),
                                         "pinned": .bool(d.pinned)]
        if let b = d.book { body["book"] = .string(b) }
        if let s = d.section { body["section"] = .string(s) }
        return try decoded(await request("POST", "/notebook/notes", body: .object(body)), NoteFull.init(json:))
    }

    /// Changes only the given fields. With `rev`, the box refuses (409) if the note moved on.
    func updateNote(_ id: String, _ fields: [String: JSONValue]) async throws -> NoteFull {
        try decoded(await request("PATCH", "/notebook/notes/\(encode(id))", body: .object(fields)), NoteFull.init(json:))
    }

    func deleteNote(_ id: String, forever: Bool = false) async throws {
        _ = try await request("DELETE", "/notebook/notes/\(encode(id))",
                              query: forever ? [URLQueryItem(name: "forever", value: "true")] : [])
    }

    // MARK: Sources, summaries, questions

    func addSource(book: String, url: String) async throws {
        _ = try await request("POST", "/notebook/books/\(encode(book))/sources", body: .object(["url": .string(url)]))
    }

    func addSource(book: String, title: String, text: String) async throws {
        _ = try await request("POST", "/notebook/books/\(encode(book))/sources",
                              body: .object(["title": .string(title), "text": .string(text)]))
    }

    func addSource(book: String, file: Data, name: String, mimeType: String) async throws {
        _ = try await multipart("/notebook/books/\(encode(book))/files", fields: [:], data: file,
                                filename: name, mimeType: mimeType)
    }

    func source(_ id: String) async throws -> (NotebookSource, [NotebookPart]) {
        let v = try await request("GET", "/notebook/sources/\(encode(id))")
        return (try decoded(v, NotebookSource.init(json:)), v["parts"]?.array?.compactMap(NotebookPart.init(json:)) ?? [])
    }

    func retrySource(_ id: String) async throws { _ = try await request("POST", "/notebook/sources/\(encode(id))/retry") }
    func deleteSource(_ id: String) async throws { _ = try await request("DELETE", "/notebook/sources/\(encode(id))") }

    func summarise(book id: String) async throws { _ = try await model("/notebook/books/\(encode(id))/summary") }
    func summarise(source id: String) async throws { _ = try await model("/notebook/sources/\(encode(id))/summary") }

    func ask(_ question: String, book: String) async throws {
        _ = try await model("/notebook/books/\(encode(book))/ask", .object(["question": .string(question)]))
    }

    func deleteAnswer(_ id: String) async throws { _ = try await request("DELETE", "/notebook/answers/\(encode(id))") }

    // MARK: Helpers

    /// A call that waits for a language model.
    private func model(_ path: String, _ body: JSONValue? = nil) async throws -> JSONValue {
        var req = try makeRequest("POST", path, query: [], auth: true)
        req.timeoutInterval = 200
        var data: Data?
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            data = try JSONEncoder().encode(body)
        }
        return try await perform(req, body: data)
    }

    private func decoded<T>(_ v: JSONValue, _ make: (JSONValue) -> T?) throws -> T {
        guard let x = make(v) else { throw APIError.decoding("a note or notebook is missing its id") }
        return x
    }
}
