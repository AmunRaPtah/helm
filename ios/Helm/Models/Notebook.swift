import CryptoKit
import Foundation

// The Notebook (PROTOCOL.md "Notebook"): notes, sources and answers with citations.

struct NoteBrief: Identifiable, Hashable {
    let id: String
    let name: String
    let book: String?
    let section: String?
    let pinned: Bool
    let preview: String
    let todo: Int
    let done: Int
    let updated: Double
    let deleted: Double?

    init?(json: JSONValue) {
        guard let id = json["id"]?.string else { return nil }
        self.id = id
        name = json["name"]?.string ?? "New note"
        book = json["book"]?.string
        section = json["section"]?.string
        pinned = json["pinned"]?.bool ?? false
        preview = json["preview"]?.string ?? ""
        todo = json["todo"]?.int ?? 0
        done = json["done"]?.int ?? 0
        updated = json["updated"]?.double ?? 0
        deleted = json["deleted"]?.double
    }
}

/// A whole note, as last sent by the box.
struct NoteFull: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let body: String
    let book: String?
    let section: String?
    let pinned: Bool
    let rev: Int
    let updated: Double
    let deleted: Double?

    init?(json: JSONValue) {
        guard let id = json["id"]?.string, let rev = json["rev"]?.int else { return nil }
        self.id = id
        self.rev = rev
        title = json["title"]?.string ?? ""
        body = json["body"]?.string ?? ""
        book = json["book"]?.string
        section = json["section"]?.string
        pinned = json["pinned"]?.bool ?? false
        updated = json["updated"]?.double ?? 0
        deleted = json["deleted"]?.double
    }
}

/// Text written here that the box does not have yet.
struct NoteDraft: Identifiable, Hashable, Codable {
    let id: String
    var title: String
    var body: String
    var book: String?
    var section: String?
    var pinned = false
    /// The version this text was based on; nil until the box has the note.
    var rev: Int?
    var edited = Date()
    /// Marks of the texts sent since the box last confirmed one. When its copy matches a
    /// mark, that save got through and only the reply was lost.
    var sent: [String] = []
    /// What was changed here (pinned, book, section) after a first save whose reply was lost.
    var arranged: Set<String>?

    /// The box cuts titles after this many characters.
    static let maxTitle = 200

    static func mark(_ title: String, _ body: String) -> String {
        let tidy = String(String.UnicodeScalarView(title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .unicodeScalars.prefix(maxTitle))).trimmingCharacters(in: .whitespaces)
        return SHA256.hash(data: Data("\(tidy)\n\(body)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var mark: String { Self.mark(title, body) }

    /// The note id for a saved answer: always the same, so saving twice makes one note.
    static func id(forAnswer id: String) -> String {
        String(mark("answer", id).prefix(12))
    }

    var isBlank: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && NoteFormat.withoutMarkers(body).isEmpty
    }

    var name: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? NoteFormat.withoutMarkers(body).components(separatedBy: "\n").first ?? "" : t
    }

    /// Note ids are 12 hex digits, chosen here so a create that is sent twice makes one note.
    static func newId() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().suffix(12))
    }
}

struct NotebookBook: Identifiable, Hashable {
    let id: String
    let title: String
    let color: String
    let track: String?
    let notes: Int
    let sources: Int
    let summary: NotebookSummary?

    init?(json: JSONValue) {
        guard let id = json["id"]?.string else { return nil }
        self.id = id
        title = json["title"]?.string ?? "Notebook"
        color = json["color"]?.string ?? "lime"
        track = json["track"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        notes = json["notes"]?.int ?? 0
        sources = json["sources"]?.int ?? 0
        summary = json["summary"].flatMap(NotebookSummary.init(json:))
    }

    static let colors = ["lime", "blue", "amber", "violet", "rose", "teal"]
}

struct NotebookSummary: Hashable {
    let text: String
    /// Under 1 when only part of the text fitted.
    let covered: Double
    let model: String
    let created: Double

    init?(json: JSONValue) {
        guard let t = json["text"]?.string, !t.isEmpty else { return nil }
        text = t
        covered = json["covered"]?.double ?? 1
        model = json["model"]?.string ?? ""
        created = json["created"]?.double ?? 0
    }
}

struct NotebookSection: Identifiable, Hashable {
    let id: String
    let title: String

    init?(json: JSONValue) {
        guard let id = json["id"]?.string else { return nil }
        self.id = id
        title = json["title"]?.string ?? "Section"
    }
}

struct NotebookSource: Identifiable, Hashable {
    enum Status: String { case reading, ready, failed }

    let id: String
    let title: String
    let kind: String
    let url: String?
    let status: Status
    let error: String
    let chars: Int
    let created: Double
    let book: String?
    let summary: NotebookSummary?

    init?(json: JSONValue) {
        guard let id = json["id"]?.string else { return nil }
        self.id = id
        title = json["title"]?.string ?? "Source"
        kind = json["kind"]?.string ?? "text"
        url = json["url"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        status = Status(rawValue: json["status"]?.string ?? "") ?? .ready
        error = json["error"]?.string ?? ""
        chars = json["chars"]?.int ?? 0
        created = json["created"]?.double ?? 0
        book = json["book"]?.string
        summary = json["summary"].flatMap(NotebookSummary.init(json:))
    }

    var icon: String {
        switch kind {
        case "link", "page": return "globe"
        case "pdf": return "doc.richtext"
        case "docx": return "doc.text"
        default: return "text.alignleft"
        }
    }

    var kindLabel: String {
        switch kind {
        case "link": return "Link"
        case "page": return "Web page"
        case "pdf": return "PDF"
        case "docx": return "Word"
        default: return "Text"
        }
    }
}

struct NotebookPart: Identifiable, Hashable {
    let seq: Int
    let page: Int?
    let text: String
    /// Not the bare number, which would clash with other rows in the same list.
    var id: String { Self.anchor(seq) }
    static func anchor(_ seq: Int) -> String { "passage-\(seq)" }

    init?(json: JSONValue) {
        guard let seq = json["seq"]?.int else { return nil }
        self.seq = seq
        page = json["page"]?.int
        text = json["text"]?.string ?? ""
    }
}

struct NotebookCitation: Identifiable, Hashable {
    let n: Int
    let kind: String
    let target: String
    let seq: Int
    let page: Int?
    let name: String
    let quote: String
    var id: Int { n }

    init?(json: JSONValue) {
        guard let n = json["n"]?.int, let t = json["id"]?.string else { return nil }
        self.n = n
        target = t
        kind = json["kind"]?.string ?? "note"
        seq = json["seq"]?.int ?? 0
        page = json["page"]?.int
        name = json["name"]?.string ?? ""
        quote = json["quote"]?.string ?? ""
    }
}

struct NotebookAnswer: Identifiable, Hashable {
    let id: String
    let question: String
    let answer: String
    /// False when the notebook did not hold the answer.
    let grounded: Bool
    let citations: [NotebookCitation]
    let created: Double

    init?(json: JSONValue) {
        guard let id = json["id"]?.string else { return nil }
        self.id = id
        question = json["question"]?.string ?? ""
        answer = json["answer"]?.string ?? ""
        grounded = json["grounded"]?.bool ?? false
        citations = json["citations"]?.array?.compactMap(NotebookCitation.init(json:)) ?? []
        created = json["created"]?.double ?? 0
    }

    /// The answer with each [n] turned into a link the screen can open.
    var linked: String {
        var out = answer
        for c in citations {
            out = out.replacingOccurrences(of: "[\(c.n)]", with: "[\\[\(c.n)\\]](helm-cite:\(c.n))")
        }
        return out
    }
}

struct NotebookHit: Identifiable, Hashable {
    let kind: String
    let target: String
    let book: String?
    let name: String
    let snippet: String
    let page: Int?
    var id: String { kind + target }

    init?(json: JSONValue) {
        guard let t = json["id"]?.string else { return nil }
        target = t
        kind = json["kind"]?.string ?? "note"
        book = json["book"]?.string
        name = json["name"]?.string ?? ""
        snippet = json["snippet"]?.string ?? ""
        page = json["page"]?.int
    }
}

struct NotebookHome {
    let books: [NotebookBook]
    let pinned: [NoteBrief]
    let quick: [NoteBrief]
    let recent: [NoteBrief]
    let trash: Int

    init(json: JSONValue) {
        func notes(_ k: String) -> [NoteBrief] { json[k]?.array?.compactMap(NoteBrief.init(json:)) ?? [] }
        books = json["books"]?.array?.compactMap(NotebookBook.init(json:)) ?? []
        pinned = notes("pinned")
        quick = notes("quick")
        recent = notes("recent")
        trash = json["trash"]?.int ?? 0
    }
}

struct NotebookDetail {
    let book: NotebookBook
    let sections: [NotebookSection]
    let notes: [NoteBrief]
    let sources: [NotebookSource]
    let answers: [NotebookAnswer]

    init?(json: JSONValue) {
        guard let b = json["book"].flatMap(NotebookBook.init(json:)) else { return nil }
        book = b
        sections = json["sections"]?.array?.compactMap(NotebookSection.init(json:)) ?? []
        notes = json["notes"]?.array?.compactMap(NoteBrief.init(json:)) ?? []
        sources = json["sources"]?.array?.compactMap(NotebookSource.init(json:)) ?? []
        answers = json["answers"]?.array?.compactMap(NotebookAnswer.init(json:)) ?? []
    }
}
