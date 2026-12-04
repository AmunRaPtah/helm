import Foundation

struct DirEntry: Identifiable, Hashable {
    var name: String
    var isDir: Bool
    var id: String { name }
}

struct DirListing {
    var path: String
    /// The folder above (PC listings and newer servers); nil at a root or when absent.
    var parent: String?
    /// "pc" when the listing came from the Windows PC.
    var host: String?
    var entries: [DirEntry]

    init(json: JSONValue, requested: String) {
        path = json["path"]?.string ?? requested
        parent = json["parent"]?.string
        host = json["host"]?.string
        entries = (json["entries"]?.array ?? []).compactMap { e in
            if case .string(let n) = e { return DirEntry(name: n, isDir: true) }
            guard let n = e["name"]?.string, e["hidden"]?.bool != true else { return nil }
            return DirEntry(name: n, isDir: e["is_dir"]?.bool ?? true)
        }
        .filter { $0.isDir }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
