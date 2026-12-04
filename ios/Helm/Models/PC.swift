import Foundation

// Windows PC controller models (PROTOCOL.md "Windows PC", helmd pc.py).

/// PowerShell's ConvertTo-Json collapses one-element arrays to a bare object;
/// accept either shape.
private func pcArray(_ v: JSONValue?) -> [JSONValue] {
    guard let v else { return [] }
    if let a = v.array { return a }
    if case .object = v { return [v] }
    return []
}

/// GET /pc/status
struct PCStatus {
    var online: Bool
    var host: String
    var home: String?
    var latencyMs: Int?
    var error: String?
    var checked: Date?
    var claude: String?

    init(json j: JSONValue) {
        online = j["online"]?.bool ?? false
        host = j["host"]?.string ?? "pc"
        home = j["home"]?.string
        latencyMs = j["latency_ms"]?.double.map { Int($0.rounded()) }
        error = j["error"]?.string
        checked = j["checked"]?.double.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        claude = j["claude"]?.string
    }

    init(offline message: String) {
        online = false
        host = "pc"
        error = message
    }
}

/// GET /pc/system
struct PCSystem {
    struct Disk: Identifiable, Hashable {
        var mount: String
        var label: String
        var totalGB: Double
        var freeGB: Double
        var usedPct: Double
        var id: String { mount }
    }

    struct GPU: Identifiable, Hashable {
        var name: String
        var util: Double?
        var memUsedMB: Double?
        var memTotalMB: Double?
        var tempC: Double?
        var id: String { name }
    }

    var hostname: String
    var user: String
    var os: String
    var version: String
    var cpu: String
    var cores: Int
    var cpuPct: Double
    var memTotalMB: Double
    var memFreeMB: Double
    var memUsedMB: Double
    var uptime: Int
    var disks: [Disk]
    var gpus: [GPU]
    var batteryPct: Double?
    var onAC: Bool?

    var memPct: Double { memTotalMB > 0 ? memUsedMB / memTotalMB * 100 : 0 }

    init(json j: JSONValue) {
        hostname = j["hostname"]?.string ?? ""
        user = j["user"]?.string ?? ""
        os = j["os"]?.string ?? ""
        version = j["version"]?.string ?? ""
        cpu = j["cpu"]?.string ?? ""
        cores = j["cores"]?.int ?? 0
        cpuPct = j["cpu_pct"]?.double ?? 0
        let total = j["mem_total_mb"]?.double ?? 0
        let free = j["mem_free_mb"]?.double ?? 0
        memTotalMB = total
        memFreeMB = free
        memUsedMB = j["mem_used_mb"]?.double ?? max(0, total - free)
        uptime = j["uptime_seconds"]?.int ?? 0
        disks = pcArray(j["disks"]).compactMap { d in
            guard let m = d["mount"]?.string else { return nil }
            return Disk(mount: m, label: d["label"]?.string ?? "",
                        totalGB: d["total_gb"]?.double ?? 0, freeGB: d["free_gb"]?.double ?? 0,
                        usedPct: d["used_pct"]?.double ?? 0)
        }
        gpus = pcArray(j["gpus"]).compactMap { g in
            guard let n = g["name"]?.string else { return nil }
            return GPU(name: n, util: g["util"]?.double, memUsedMB: g["mem_used_mb"]?.double,
                       memTotalMB: g["mem_total_mb"]?.double, tempC: g["temp_c"]?.double)
        }
        batteryPct = j["battery_pct"]?.double
        onAC = j["on_ac"]?.bool
    }
}

/// GET /pc/procs
struct PCProcess: Identifiable, Hashable {
    var pid: Int
    var name: String
    var cpuSeconds: Double
    var rssMB: Double
    var title: String
    var started: String
    var id: Int { pid }

    init?(json j: JSONValue) {
        guard let p = j["pid"]?.int else { return nil }
        pid = p
        name = j["name"]?.string ?? ""
        cpuSeconds = j["cpu_s"]?.double ?? 0
        rssMB = j["rss_mb"]?.double ?? 0
        title = j["title"]?.string ?? ""
        started = j["started"]?.string ?? ""
    }
}

/// GET /pc/drives
struct PCDrive: Identifiable, Hashable {
    var name: String
    var freeGB: Double
    var usedGB: Double
    var id: String { name }

    init?(json j: JSONValue) {
        guard let n = j["name"]?.string else { return nil }
        name = n
        freeGB = j["free_gb"]?.double ?? 0
        usedGB = j["used_gb"]?.double ?? 0
    }
}

/// GET /pc/fs/list. Paths use forward slashes ("C:/Users/ennyo").
struct PCListing {
    var path: String
    var parent: String?
    var entries: [FsEntry]
    var hidden: Set<String>

    init(json: JSONValue, requested: String) {
        path = json["path"]?.string ?? requested
        parent = json["parent"]?.string
        let base = path
        var hidden = Set<String>()
        entries = pcArray(json["entries"]).compactMap { e in
            guard let n = e["name"]?.string else { return nil }
            let p = FsPath.join(base, n)
            if e["hidden"]?.bool == true { hidden.insert(p) }
            return FsEntry(name: n, path: p, isDir: e["is_dir"]?.bool ?? false,
                           size: Int64(e["size"]?.double ?? 0),
                           mtime: Date(timeIntervalSince1970: e["mtime"]?.double ?? 0),
                           isLink: e["is_link"]?.bool ?? false)
        }
        self.hidden = hidden
    }
}

enum PCPath {
    /// Where /pc/upload and /pc/send land when no dir is given (PROTOCOL.md).
    static let defaultUploadDir = "C:/Users/ennyo/Downloads/Helm"
    static let defaultHome = "C:/Users/ennyo"

    /// "C:/..." or "C:\..." (a Windows drive path).
    static func isWindows(_ p: String) -> Bool {
        let c = Array(p)
        return c.count >= 2 && c[0].isLetter && c[1] == ":"
    }

    static func parent(_ p: String) -> String? {
        var s = p.replacingOccurrences(of: "\\", with: "/")
        while s.hasSuffix("/") && s.count > 3 { s.removeLast() }
        if s.count <= 3 { return nil }   // "C:/" has no parent
        guard let i = s.lastIndex(of: "/") else { return nil }
        let head = String(s[..<i])
        return head.count == 2 ? head + "/" : head
    }
}
