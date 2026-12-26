import SwiftUI

/// Moves, copies and deletes picked files one after another. Shared, so the work and
/// its marks on the rows survive leaving the folder.
@MainActor @Observable
final class FileOps {
    static let shared = FileOps()

    enum Kind {
        case move, copy, delete

        var doing: String {
            switch self {
            case .move: return "Moving"
            case .copy: return "Copying"
            case .delete: return "Deleting"
            }
        }

        var did: String {
            switch self {
            case .move: return "Moved"
            case .copy: return "Copied"
            case .delete: return "Deleted"
            }
        }
    }

    enum Phase: Equatable { case waiting, running, done }

    struct Item: Equatable {
        var kind: Kind
        var phase: Phase
    }

    /// Source path -> where it is in its batch.
    private(set) var items: [String: Item] = [:]
    /// Bumped after every batch, so open listings refresh.
    private(set) var finished = 0

    func run(_ kind: Kind, _ entries: [FsEntry], to dir: String? = nil, pc: Bool = false, api: APIClient) {
        let batch = entries.filter { items[$0.path] == nil }
        guard !batch.isEmpty else { return }
        for e in batch { items[e.path] = Item(kind: kind, phase: .waiting) }
        Task { await work(kind, batch, dir: dir, pc: pc, api: api) }
    }

    private func work(_ kind: Kind, _ batch: [FsEntry], dir: String?, pc: Bool, api: APIClient) async {
        let bg = BackgroundTime()
        defer { bg.end() }
        var failures: [String] = []
        var done = 0
        for e in batch {
            items[e.path] = Item(kind: kind, phase: .running)
            do {
                try await one(kind, e, dir: dir, pc: pc, api: api)
                done += 1
                items[e.path] = Item(kind: kind, phase: .done)
            } catch {
                items[e.path] = nil
                failures.append("\(e.name): \(FileErrors.text(error))")
            }
        }
        report(kind, batch, done: done, failures: failures, dir: dir)
        finished += 1
        // Long enough to see the bar fill and the listing catch up.
        try? await Task.sleep(for: .seconds(1))
        withHelmAnimation(HelmMotion.snappy) {
            for e in batch { items[e.path] = nil }
        }
    }

    private func one(_ kind: Kind, _ e: FsEntry, dir: String?, pc: Bool, api: APIClient) async throws {
        switch kind {
        case .delete:
            if pc { try await api.pcDelete(e.path) } else { try await api.fsDelete(e.path) }
        case .move, .copy:
            guard let dir else { return }
            if e.isDir, !e.isLink, dir == e.path || dir.hasPrefix(e.path + "/") {
                throw APIError.transport("a folder can't go inside itself")
            }
            let dst = FsPath.join(dir, e.name)
            if kind == .move {
                _ = try await api.fsMove(e.path, to: dst)
            } else {
                _ = try await api.fsCopy(e.path, to: dst)
            }
        }
    }

    private func report(_ kind: Kind, _ batch: [FsEntry], done: Int, failures: [String], dir: String?) {
        if let first = failures.first {
            HelmToast.error(batch.count == 1 ? first : "\(failures.count) of \(batch.count) failed. \(first)")
            return
        }
        let what = batch.count == 1 ? batch[0].name : "\(done) items"
        let place = dir.map { $0 == "/" ? "/" : ($0 as NSString).lastPathComponent }
        HelmToast.success("\(kind.did) \(what)" + (place.map { " to \($0)" } ?? ""))
    }
}

/// File errors in words that fit files. APIError's own texts for 403 and 409 are about
/// the token and about busy chats.
enum FileErrors {
    static func text(_ error: Error) -> String {
        if let e = error as? APIError, case .http(let code, let message) = e,
           (400..<500).contains(code), code != 401, !message.isEmpty {
            if code == 409 { return "that name is already taken there" }
            return message
        }
        return APIClient.describe(error)
    }
}
