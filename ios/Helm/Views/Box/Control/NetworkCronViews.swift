import SwiftUI

/// WireGuard peers, interfaces and listening ports.
struct NetworkView: View {
    @Environment(AppStore.self) private var store
    @State private var net: BoxNetwork?
    @State private var error: String?
    @State private var publicOnly = false

    var body: some View {
        List {
            if let net {
                if let error {
                    HelmErrorCard(message: error, retry: { await load() }).controlPlainRow()
                }
                peerSection(net)
                interfaceSection(net)
                portSection(net)
            } else if let error {
                HelmLoadFailed(title: "Couldn't load the network", message: error) { await load() }
                    .controlPlainRow()
            } else {
                ControlSkeletonRows()
            }
        }
        .helmScreen()
        .navigationTitle("Network")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    private func peerSection(_ net: BoxNetwork) -> some View {
        Section {
            if net.peers.isEmpty { emptyLine("No WireGuard peers") }
            ForEach(net.peers) { p in peerRow(p).helmRow() }
        } header: {
            HelmSectionHeader(title: "WireGuard", trailing: "\(net.peers.filter(\.online).count)/\(net.peers.count) online")
        }
    }

    private func peerRow(_ p: WGPeer) -> some View {
        HStack(spacing: HelmSpace.md) {
            PulseDot(color: p.online ? HelmColor.lime : HelmColor.muted, size: 7, isActive: p.online)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(p.allowed.components(separatedBy: ",").first ?? p.allowed)
                    .font(HelmFont.body).foregroundStyle(HelmColor.textPrimary).lineLimit(1)
                Text("\(p.iface) · \(p.key)… · \(p.endpoint.isEmpty ? "no endpoint" : p.endpoint)")
                    .font(HelmFont.caption).foregroundStyle(HelmColor.muted).lineLimit(1)
            }
            Spacer(minLength: HelmSpace.xs)
            VStack(alignment: .trailing, spacing: HelmSpace.xxs) {
                Text(p.handshakeAgo.map { "\(Fmt.duration($0)) ago" } ?? "never")
                    .font(HelmFont.caption)
                    .foregroundStyle(p.online ? HelmColor.textSecondary : HelmColor.muted)
                Text("↓\(Fmt.bytes(p.rx)) ↑\(Fmt.bytes(p.tx))")
                    .font(HelmFont.caption).foregroundStyle(HelmColor.muted)
            }
            .lineLimit(1)
        }
        .monospacedDigit()
        .frame(minHeight: 44)
    }

    private func interfaceSection(_ net: BoxNetwork) -> some View {
        Section {
            if net.interfaces.isEmpty { emptyLine("No interfaces") }
            ForEach(net.interfaces) { i in ControlFactRow(label: i.name, value: i.addr) }
        } header: { HelmSectionHeader(title: "Interfaces", trailing: "\(net.interfaces.count)") }
    }

    private func portSection(_ net: BoxNetwork) -> some View {
        let ports = net.ports.filter { !publicOnly || $0.isPublic }
        return Section {
            Toggle("Public only (0.0.0.0 / ::)", isOn: $publicOnly)
                .font(HelmFont.subhead).tint(HelmColor.lime)
                .accessibilityIdentifier("network-public-only")
                .helmRow()
            if ports.isEmpty { emptyLine(publicOnly ? "Nothing listens publicly" : "Nothing is listening") }
            ForEach(ports) { p in portRow(p).helmRow() }
        } header: {
            HelmSectionHeader(title: "Listening", trailing: "\(net.ports.filter(\.isPublic).count) public")
        }
    }

    private func portRow(_ p: ListeningPort) -> some View {
        HStack(spacing: HelmSpace.md) {
            Text(":\(String(p.port))")
                .font(HelmFont.headline)
                .foregroundStyle(p.isPublic ? HelmColor.warning : HelmColor.textPrimary)
                .frame(minWidth: 64, alignment: .leading)
            Text(p.proc.isEmpty ? "unknown" : p.proc)
                .font(HelmFont.subhead).foregroundStyle(HelmColor.textSecondary)
            Spacer(minLength: HelmSpace.xs)
            Text(p.addr).font(HelmFont.caption).foregroundStyle(HelmColor.muted)
        }
        .monospacedDigit()
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func emptyLine(_ text: String) -> some View {
        Text(text).font(HelmFont.subhead).foregroundStyle(HelmColor.muted).helmRow()
    }

    private func load() async {
        guard store.config.isConfigured else { return }
        do { net = try await store.api.boxNetwork(); error = nil }
        catch is CancellationError {}
        catch { self.error = APIClient.describe(error) }
    }
}

/// Read-only view of root's crontab, with plain-language schedules.
struct CronView: View {
    @Environment(AppStore.self) private var store
    @State private var jobs: [CronJob]?
    @State private var error: String?
    @State private var showDisabled = false
    @State private var query = ""

    private var shown: [CronJob] {
        (jobs ?? []).filter { (showDisabled || $0.enabled) &&
            (query.isEmpty || $0.command.localizedCaseInsensitiveContains(query)) }
    }

    var body: some View {
        List {
            if jobs != nil {
                if let error {
                    HelmErrorCard(message: error, retry: { await load() }).controlPlainRow()
                }
                Section {
                    Toggle("Show disabled", isOn: $showDisabled)
                        .font(HelmFont.subhead).tint(HelmColor.lime)
                        .accessibilityIdentifier("cron-show-disabled")
                        .helmRow()
                }
                jobSection
            } else if let error {
                HelmLoadFailed(title: "Couldn't load cron jobs", message: error) { await load() }
                    .controlPlainRow()
            } else {
                ControlSkeletonRows()
            }
        }
        .helmScreen()
        .navigationTitle("Cron")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Command")
        .refreshable { await load() }
        .task { await load() }
    }

    private var jobSection: some View {
        let total = (jobs ?? []).count
        let on = (jobs ?? []).filter(\.enabled).count
        return Section {
            if shown.isEmpty {
                HelmEmptyState(title: "No cron jobs",
                               message: !query.isEmpty ? "Nothing matches \u{201C}\(query)\u{201D}."
                                : total > 0 ? "All of them are disabled." : "Root's crontab is empty.",
                               showMark: false, systemImage: "calendar.badge.clock")
                    .frame(maxWidth: .infinity)
                    .controlPlainRow()
            }
            ForEach(shown) { j in jobRow(j).helmRow() }
        } header: {
            HelmSectionHeader(title: "Root's crontab", trailing: "\(on) active · \(total - on) off")
        }
    }

    private func jobRow(_ j: CronJob) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.xs) {
            HStack(spacing: HelmSpace.sm) {
                Text(j.schedule)
                    .font(HelmFont.mono(.caption, weight: .medium))
                    .foregroundStyle(j.enabled ? HelmColor.textPrimary : HelmColor.muted)
                Text(describeSchedule(j.schedule))
                    .font(HelmFont.caption).monospacedDigit().foregroundStyle(HelmColor.textSecondary)
                Spacer(minLength: 0)
                if !j.enabled { HelmTag(text: "Off", tint: HelmColor.muted) }
            }
            Text(j.command)
                .font(HelmFont.mono(.caption))
                .foregroundStyle(j.enabled ? HelmColor.textSecondary : HelmColor.muted)
                .lineLimit(3)
                .textSelection(.enabled)
        }
        .padding(.vertical, HelmSpace.xs)
    }

    private func load() async {
        guard store.config.isConfigured else { return }
        do { jobs = try await store.api.boxCron(); error = nil }
        catch is CancellationError {}
        catch { self.error = APIClient.describe(error) }
    }
}

/// Best-effort English for the common cron shapes; falls back to "".
func describeSchedule(_ s: String) -> String {
    if s.hasPrefix("@") { return s.dropFirst().description }
    let f = s.split(separator: " ").map(String.init)
    guard f.count == 5 else { return "" }
    let (m, h, dom, mon, dow) = (f[0], f[1], f[2], f[3], f[4])
    let rest = dom == "*" && mon == "*"
    if m == "*" && h == "*" && rest && dow == "*" { return "every minute" }
    if m.hasPrefix("*/") && h == "*" && rest && dow == "*" { return "every \(m.dropFirst(2)) min" }
    if let mi = Int(m), h == "*" && rest && dow == "*" { return "hourly at :\(String(format: "%02d", mi))" }
    if let mi = Int(m), h.hasPrefix("*/") && rest && dow == "*" { return "every \(h.dropFirst(2))h at :\(String(format: "%02d", mi))" }
    if let mi = Int(m), let hi = Int(h), rest {
        let t = String(format: "%02d:%02d", hi, mi)
        if dow == "*" { return "daily \(t)" }
        let days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        if let d = Int(dow), d < days.count { return "\(days[d]) \(t)" }
        return "\(t) on \(dow)"
    }
    return ""
}
