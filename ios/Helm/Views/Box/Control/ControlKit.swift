import SwiftUI
import Charts

// Shared building blocks for the box controller screens.

/// Threshold tint used across gauges, meters and tiles. Normal is neutral.
func levelTint(_ pct: Double, warn: Double = 75, crit: Double = 90) -> Color {
    if pct >= crit { return HelmColor.danger }
    if pct >= warn { return HelmColor.warning }
    return HelmColor.textSecondary
}

/// Circular instrument gauge: a hairline track, a tinted arc, value in the middle.
struct RingGauge: View {
    let label: String
    let value: Double       // 0...100
    var display: String? = nil
    var tint: Color? = nil

    private var fraction: Double { min(1, max(0, value / 100)) }

    var body: some View {
        let color = tint ?? levelTint(value)
        VStack(spacing: HelmSpace.sm) {
            ZStack {
                Circle().stroke(HelmColor.fill, lineWidth: 5)
                Circle()
                    .trim(from: 0, to: max(0.004, fraction))
                    .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .helmAnimation(HelmMotion.gentle, value: fraction)
                Text(display ?? "\(Int(value.rounded()))")
                    .font(.system(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.textPrimary)
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .padding(.horizontal, HelmSpace.xs)
            }
            .frame(width: 58, height: 58)
            Text(label)
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(display ?? "\(Int(value.rounded())) percent")
    }
}

/// Live area chart over the sampler history. `series` picks the field.
struct MetricChart: View {
    /// In, read, or the only series: live data. Legends use these two names.
    static let firstTint = HelmColor.lime
    /// Out or write.
    static let secondTint = HelmColor.textSecondary

    enum Series: String, CaseIterable, Identifiable {
        case cpu = "CPU", mem = "Memory", swap = "Swap", load = "Load", net = "Network", disk = "Disk I/O"
        var id: String { rawValue }
    }

    let points: [MetricPoint]
    let series: Series
    var cpus: Int = 1

    var body: some View {
        Chart {
            switch series {
            case .net:
                ForEach(points) { p in
                    LineMark(x: .value("t", p.date), y: .value("rate", p.rx), series: .value("dir", "in"))
                        .foregroundStyle(Self.firstTint)
                    LineMark(x: .value("t", p.date), y: .value("rate", p.tx), series: .value("dir", "out"))
                        .foregroundStyle(Self.secondTint)
                }
            case .disk:
                ForEach(points) { p in
                    LineMark(x: .value("t", p.date), y: .value("rate", p.rd), series: .value("dir", "read"))
                        .foregroundStyle(Self.firstTint)
                    LineMark(x: .value("t", p.date), y: .value("rate", p.wr), series: .value("dir", "write"))
                        .foregroundStyle(Self.secondTint)
                }
            default:
                ForEach(points) { p in
                    AreaMark(x: .value("t", p.date), y: .value("v", value(p)))
                        .foregroundStyle(LinearGradient(colors: [Self.firstTint.opacity(0.35), Self.firstTint.opacity(0)],
                                                        startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("t", p.date), y: .value("v", value(p)))
                        .foregroundStyle(Self.firstTint)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .interpolationMethod(.monotone)
                }
                if series == .load {
                    RuleMark(y: .value("cpus", Double(cpus)))
                        .foregroundStyle(HelmColor.warning.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
        }
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(HelmColor.line)
                AxisValueLabel(format: .dateTime.hour().minute())
                    .font(HelmFont.caption.monospacedDigit())
                    .foregroundStyle(HelmColor.muted)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(HelmColor.line)
                AxisValueLabel {
                    if let d = v.as(Double.self) {
                        Text(axisLabel(d)).font(HelmFont.caption.monospacedDigit())
                            .foregroundStyle(HelmColor.muted)
                    }
                }
            }
        }
        .animation(nil, value: points.count)
    }

    private func value(_ p: MetricPoint) -> Double {
        switch series {
        case .cpu: return p.cpu
        case .mem: return p.mem
        case .swap: return p.swap
        case .load: return p.load
        case .net: return p.rx
        case .disk: return p.rd
        }
    }

    private var yDomain: ClosedRange<Double> {
        switch series {
        case .cpu, .mem, .swap: return 0...100
        case .load:
            let m = max(Double(cpus), points.map(\.load).max() ?? 1)
            return 0...(m * 1.1)
        case .net:
            return 0...max(1024, (points.map { max($0.rx, $0.tx) }.max() ?? 1) * 1.1)
        case .disk:
            return 0...max(1024, (points.map { max($0.rd, $0.wr) }.max() ?? 1) * 1.1)
        }
    }

    private func axisLabel(_ d: Double) -> String {
        switch series {
        case .cpu, .mem, .swap: return "\(Int(d))%"
        case .load: return String(format: "%.0f", d)
        case .net, .disk: return Fmt.bytes(d)
        }
    }
}

/// A compact dashboard tile: icon, big number, caption; tinted when in trouble.
struct StatTile: View {
    let title: String
    let value: String
    var caption: String = ""
    var systemImage: String
    var tint: Color = HelmColor.textSecondary
    var alert: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HStack {
                Image(systemName: systemImage)
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(alert ? HelmColor.danger : tint)
                Spacer()
                if alert { PulseDot(color: HelmColor.danger, size: 6) }
            }
            Text(value)
                .font(.system(.title2, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(HelmColor.textPrimary)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(title)
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(HelmColor.textPrimary)
                if !caption.isEmpty {
                    Text(caption)
                        .font(HelmFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(alert ? HelmColor.danger : HelmColor.muted)
                        .lineLimit(1)
                }
            }
        }
        .padding(HelmSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .helmCard(stroke: alert ? HelmColor.danger.opacity(0.35) : nil)
        .accessibilityElement(children: .combine)
    }
}

/// Generic, searchable, auto-refreshing log/output viewer. Opens at the tail.
struct LogView: View {
    let title: String
    let load: () async throws -> String
    var autoRefresh: Bool = true

    @State private var text = ""
    @State private var error: String?
    @State private var loaded = false
    @State private var follow = true
    @State private var filter = ""
    @State private var wrap = true

    private var lines: [Substring] {
        let all = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard !filter.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(filter) }
    }

    /// Sideways scrolling only makes sense once there are long lines to read.
    private var axes: Axis.Set { wrap || text.isEmpty ? .vertical : [.vertical, .horizontal] }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(axes) { content.padding(HelmSpace.md) }
                .refreshable { await reload() }
                .onChange(of: text) { old, _ in
                    guard follow else { return }
                    proxy.scrollTo("bottom", anchor: .bottom)
                    guard old.isEmpty else { return }
                    // Lazy rows have estimated heights on the first jump; settle once they are laid out.
                    Task {
                        try? await Task.sleep(nanoseconds: 80_000_000)
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
        }
        .safeAreaInset(edge: .top, spacing: 0) { errorBanner }
        .background(HelmColor.well.ignoresSafeArea())
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Filter lines")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { optionsMenu }
        }
        .task {
            await reload()
            guard autoRefresh else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if follow { await reload() }
            }
        }
    }

    @ViewBuilder private var errorBanner: some View {
        if let error, loaded {
            HelmErrorCard(message: error, retry: { await reload() })
                .padding(HelmSpace.md)
        }
    }

    @ViewBuilder private var content: some View {
        if !loaded {
            if let error {
                HelmLoadFailed(title: "Couldn't load the log", message: error) { await reload() }
            } else {
                VStack(spacing: HelmSpace.sm) {
                    ForEach(0..<12, id: \.self) { _ in SkeletonBlock(height: 10) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading")
            }
        } else if text.isEmpty {
            HelmEmptyState(title: "Nothing logged", message: "New lines show up here as they are written.",
                           showMark: false, systemImage: "text.alignleft")
                .frame(maxWidth: .infinity)
        } else {
            logLines
        }
    }

    private var logLines: some View {
        let shown = lines
        return LazyVStack(alignment: .leading, spacing: 1) {
            if shown.isEmpty {
                Text("No lines match \u{201C}\(filter)\u{201D}.")
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textSecondary)
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : String(line))
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(tint(for: line))
                    .lineLimit(wrap ? nil : 1)
                    .fixedSize(horizontal: !wrap, vertical: false)
                    .textSelection(.enabled)
            }
            Color.clear.frame(height: 1).id("bottom")
        }
    }

    private var optionsMenu: some View {
        Menu {
            Toggle("Follow tail", isOn: $follow)
            Toggle("Wrap lines", isOn: $wrap)
            Button { Task { await reload() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }
                .disabled(text.isEmpty)
            Button {
                UIPasteboard.general.string = text
                HelmToast.success("Copied")
            } label: {
                Label("Copy all", systemImage: "doc.on.doc")
            }
            .disabled(text.isEmpty)
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(HelmColor.textPrimary)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Log options")
        .accessibilityIdentifier("log-options")
    }

    private func reload() async {
        do {
            let t = try await load()
            loaded = true
            if t != text { text = t }
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = APIClient.describe(error)
        }
    }

    private func tint(for line: Substring) -> Color {
        let l = line.lowercased()
        if l.contains("error") || l.contains("fatal") || l.contains("panic") || l.contains("traceback") {
            return HelmColor.danger
        }
        if l.contains("warn") { return HelmColor.warning }
        return HelmColor.textSecondary
    }
}

/// Output sheet for a one-shot command (quick actions, container ops).
struct CommandOutputSheet: View {
    let title: String
    let result: ShellResult?
    let running: Bool
    var duration: Double? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HelmSpace.md) {
                    status
                    if let r = result { output(r) }
                }
                .padding(HelmSpace.lg)
            }
            .helmScreen()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if let r = result {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(item: r.output) {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(HelmColor.textPrimary)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Share output")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var status: some View {
        HStack(spacing: HelmSpace.sm) {
            if running {
                PulseDot(size: 7)
                Text("Running\u{2026}").font(HelmFont.subhead).foregroundStyle(HelmColor.textSecondary)
            } else if let r = result {
                HelmTag(text: r.ok ? "exit 0" : "exit \(r.exit)", tint: r.ok ? HelmColor.success : HelmColor.danger)
                if let duration {
                    Text(String(format: "%.1f s", duration))
                        .font(HelmFont.caption).monospacedDigit().foregroundStyle(HelmColor.muted)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func output(_ r: ShellResult) -> some View {
        Text(r.output.isEmpty ? "(no output)" : r.output)
            .font(HelmFont.mono(.caption2))
            .foregroundStyle(r.output.isEmpty ? HelmColor.muted : r.ok ? HelmColor.textPrimary : HelmColor.danger)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(HelmSpace.md)
            .helmCard(fill: HelmColor.well)
    }
}

// MARK: - List pieces

extension View {
    /// A List row that draws its own background, or none: segmented controls, error cards, empty states.
    func controlPlainRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// Placeholder rows for a first load.
struct ControlSkeletonRows: View {
    var count = 6

    var body: some View {
        ForEach(0..<count, id: \.self) { _ in SkeletonRow().helmRow() }
    }
}

/// Name on the left, value on the right. Mono only for ids, paths and commands.
struct ControlFactRow: View {
    let label: String
    let value: String
    var mono = false
    var tint: Color = HelmColor.textPrimary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HelmSpace.md) {
            Text(label)
                .font(HelmFont.subhead)
                .foregroundStyle(HelmColor.textSecondary)
            Spacer(minLength: HelmSpace.sm)
            Text(value)
                .font(mono ? HelmFont.mono(.caption) : HelmFont.subhead)
                .monospacedDigit()
                .foregroundStyle(tint)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .helmRow()
    }
}

/// A start/stop style button that shows a spinner while its action runs.
struct ControlActionButton: View {
    let title: String
    let systemImage: String
    var tint: Color = HelmColor.textPrimary
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
                .opacity(busy ? 0 : 1)
                .overlay { if busy { ProgressView().controlSize(.small) } }
        }
        .buttonStyle(HelmSecondaryButtonStyle(tint: tint))
        .accessibilityIdentifier("control-\(title.lowercased())")
    }
}

/// Buttons side by side, or stacked when large text doesn't fit.
struct ControlButtonRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: HelmSpace.sm) { content }
            VStack(alignment: .leading, spacing: HelmSpace.sm) { content }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, HelmSpace.xs)
        .helmRow()
    }
}
