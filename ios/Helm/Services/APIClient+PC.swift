import Foundation

/// Windows PC controller endpoints (helmd pc.py). See PROTOCOL.md "Windows PC".
/// Every call crosses a reverse ssh tunnel and takes ~2-5 s; an offline PC answers 503.
/// File transfers (pcUpload / pcDownload) live in APIClient.swift next to the
/// streaming helpers they share.
extension APIClient {
    func pcStatus() async throws -> PCStatus {
        // Includes `claude --version` on the PC, which can take a while.
        PCStatus(json: try await pcSlow("GET", "/pc/status", timeout: 45))
    }

    func pcSystem() async throws -> PCSystem {
        PCSystem(json: try await pcSlow("GET", "/pc/system", timeout: 60))
    }

    func pcShell(_ cmd: String, cwd: String? = nil, timeout: Int = 120) async throws -> ShellResult {
        let t = max(1, min(timeout, 900))
        var body: [String: JSONValue] = ["cmd": .string(cmd), "timeout": .number(Double(t))]
        if let cwd, !cwd.isEmpty { body["cwd"] = .string(cwd) }
        return ShellResult(json: try await pcSlow("POST", "/pc/shell", body: .object(body), timeout: Double(t) + 30))
    }

    func pcProcs(sort: String = "cpu", limit: Int = 60, query: String = "") async throws -> [PCProcess] {
        let v = try await pcSlow("GET", "/pc/procs", query: [
            URLQueryItem(name: "sort", value: sort),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "q", value: query),
        ], timeout: 45)
        return list(v, key: "procs").compactMap(PCProcess.init(json:))
    }

    /// Stop-Process -Force. Returns the server's error text when it refused.
    func pcKill(pid: Int) async throws -> String? {
        let v = try await pcSlow("POST", "/pc/procs/\(pid)/kill", timeout: 45)
        if v["ok"]?.bool == false { return v["error"]?.string ?? "Kill failed" }
        return nil
    }

    /// action: restart, shutdown, cancel or sleep.
    func pcPower(_ action: String) async throws -> ShellResult {
        ShellResult(json: try await pcSlow("POST", "/pc/power/\(encode(action))", timeout: 45))
    }

    func pcDrives() async throws -> [PCDrive] {
        list(try await pcSlow("GET", "/pc/drives", timeout: 45), key: "drives").compactMap(PCDrive.init(json:))
    }

    func pcList(_ path: String) async throws -> PCListing {
        let v = try await pcSlow("GET", "/pc/fs/list", query: [
            URLQueryItem(name: "path", value: path),
            URLQueryItem(name: "dirs_only", value: "0"),
        ], timeout: 45)
        return PCListing(json: v, requested: path)
    }

    func pcMkdir(_ path: String) async throws -> String {
        let v = try await pcSlow("POST", "/pc/fs/mkdir", body: .object(["path": .string(path)]), timeout: 45)
        return v["path"]?.string ?? path
    }

    /// Moves to the PC's Recycle Bin.
    func pcDelete(_ path: String) async throws {
        _ = try await pcSlow("POST", "/pc/fs/delete", body: .object(["path": .string(path)]), timeout: 60)
    }

    /// A Drop item onto the PC (dir nil = Downloads/Helm). Returns where it landed.
    func pcSendDrop(_ dropId: Int, dir: String? = nil) async throws -> String {
        var body: [String: JSONValue] = ["drop_id": .number(Double(dropId))]
        if let dir, !dir.isEmpty { body["dir"] = .string(dir) }
        // Pushed over the slow tunnel before the server answers.
        let v = try await pcSlow("POST", "/pc/send", body: .object(body), timeout: 1800)
        guard let p = v["path"]?.string else { throw APIError.decoding("send returned no path") }
        return p
    }

    /// A PC file or folder into the Drop thread (shows up on the phone as from "pc").
    func pcToDrop(_ path: String, caption: String = "") async throws -> DropItem? {
        var body: [String: JSONValue] = ["path": .string(path)]
        if !caption.isEmpty { body["caption"] = .string(caption) }
        let v = try await pcSlow("POST", "/pc/to-drop", body: .object(body), timeout: 1800)
        return DropItem(json: v)
    }

    /// A request with its own timeout and optional JSON body; the PC link is slow.
    private func pcSlow(_ method: String, _ path: String, query: [URLQueryItem] = [],
                        body: JSONValue? = nil, timeout: Double) async throws -> JSONValue {
        var req = try makeRequest(method, path, query: query, auth: true)
        req.timeoutInterval = timeout
        var data: Data?
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            data = try JSONEncoder().encode(body)
        }
        return try await perform(req, body: data)
    }
}

extension Error {
    /// helmd answers 503 when the PC can't be reached through the tunnel.
    var isPCOffline: Bool { (self as? APIError)?.statusCode == 503 }
}
