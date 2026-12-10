import SwiftUI

/// What a tool call is "doing", for picking an animation and a caption.
enum ToolKind: Equatable {
    case terminal, read, edit, search, web, agent, todo, other

    static func of(_ name: String) -> ToolKind {
        let n = name.lowercased()
        if n.contains("bash") || n.contains("shell") || n.contains("exec") || n.contains("command") { return .terminal }
        if n.contains("edit") || n.contains("write") || n.contains("patch") { return .edit }
        if n.contains("read") || n.contains("view") { return .read }
        if n.contains("grep") || n.contains("glob") || n.contains("search") || n.contains("find") { return .search }
        if n.contains("web") || n.contains("fetch") || n.contains("http") { return .web }
        if n.contains("task") || n.contains("agent") { return .agent }
        if n.contains("todo") || n.contains("work_state") { return .todo }
        return .other
    }

    var captions: [String] {
        switch self {
        case .terminal: return ["Typing furiously", "Poking the shell", "Herding processes", "Crunching away", "Watching the output scroll"]
        case .read: return ["Leafing through files", "Skimming the pages", "Reading the fine print", "Taking notes"]
        case .edit: return ["Sharpening the pencil", "Making careful edits", "Redrafting", "Tidying as it goes"]
        case .search: return ["Hunting for clues", "Sweeping the codebase", "Following the trail", "Turning over stones"]
        case .web: return ["Surfing the web", "Fetching from afar", "Asking the internet", "Checking the sources"]
        case .agent: return ["Briefing a helper", "Dispatching the crew", "Waiting on the team", "Comparing notes"]
        case .todo: return ["Making a list", "Checking it twice", "Ordering the steps"]
        case .other: return ["Turning the gears", "Tinkering", "Working the levers", "Trying the right tool"]
        }
    }
}

/// A run of consecutive tool calls (plus any thinking between them), shown as
/// a glass card of compact chips, one per step. The live one shimmers; done
/// ones morph to a check; failures turn red. Tap a chip for its details.
struct ToolActivityGroup: View {
    let items: [ChatItem]
    let accent: Color
    /// The agent is running and this run is the newest thing in the transcript.
    let isActive: Bool

    @State private var selected: String?
    @State private var showAll = false
    private let collapsedLimit = 12

    private var calls: [ToolCallItem] {
        items.compactMap { if case .tool(let c) = $0.kind { return c } else { return nil } }
    }

    var body: some View {
        let shown = showAll ? items : Array(items.suffix(collapsedLimit))
        let hidden = items.count - shown.count
        VStack(alignment: .leading, spacing: 10) {
            ToolGroupHeader(calls: calls, isActive: isActive)
            FlowLayout(spacing: 6, lineSpacing: 6) {
                if hidden > 0 {
                    Button {
                        Haptics.tap()
                        withHelmAnimation { showAll = true }
                    } label: {
                        Text("+\(hidden) earlier")
                            .font(HelmFont.mono(.caption2, weight: .medium))
                            .foregroundStyle(HelmColor.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(0.04)))
                    }
                    .buttonStyle(.plain)
                }
                ForEach(shown) { item in
                    ToolChip(item: item, isLive: isActive, selected: selected == item.id) {
                        Haptics.tap()
                        withHelmAnimation { selected = selected == item.id ? nil : item.id }
                    }
                }
            }
            if let sel = selected, let item = items.first(where: { $0.id == sel }) {
                ChipDetail(item: item, isLive: isActive)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .helmGlass(radius: HelmRadius.card, glow: isActive ? 1 : 0)
        .helmAnimation(HelmMotion.spring, value: items.count)
        .helmAnimation(HelmMotion.gentle, value: isActive)
    }
}

private struct ToolGroupHeader: View {
    let calls: [ToolCallItem]
    let isActive: Bool

    private var failures: Int { calls.filter(\.isError).count }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: isActive)
            Text(title)
                .font(.system(.footnote, weight: .semibold))
                .foregroundStyle(HelmColor.textSecondary)
                .contentTransition(.numericText())
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        if isActive { return "gearshape.2.fill" }
        return failures > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal.fill"
    }

    private var tint: Color {
        if isActive { return HelmColor.lime }
        return failures > 0 ? HelmColor.amber : HelmColor.lime
    }

    private var title: String {
        let n = calls.count
        let steps = n == 1 ? "1 step" : "\(n) steps"
        let base = isActive ? "Working \u{00B7} \(steps)" : steps
        return failures > 0 ? "\(base) \u{00B7} \(failures) failed" : base
    }
}

/// One step: tool icon, a short label and a status glyph.
private struct ToolChip: View {
    let item: ChatItem
    let isLive: Bool
    let selected: Bool
    var action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Phase: Equatable { case running, done, failed, thought }

    private var phase: Phase {
        guard case .tool(let c) = item.kind else { return .thought }
        if c.isError { return .failed }
        return c.output == nil && isLive ? .running : .done
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(phase == .failed ? HelmColor.red : HelmColor.textSecondary)
                Text(label)
                    .font(HelmFont.mono(.caption2, weight: .medium))
                    .foregroundStyle(phase == .failed ? HelmColor.red : HelmColor.textPrimary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 190, alignment: .leading)
                if phase != .thought {
                    Image(systemName: statusSymbol)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(statusTint)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.pulse, isActive: phase == .running)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(stroke, lineWidth: selected ? 1.2 : 0.75))
            .overlay {
                if phase == .running && !reduceMotion { ChipShimmer() }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(HelmPressStyle())
        .animation(HelmMotion.animation(HelmMotion.spring), value: phase)
        .accessibilityLabel("\(label), \(accessibilityState)")
    }

    private var icon: String {
        if case .tool(let c) = item.kind { return ToolSummary.symbol(c.name) }
        return "brain"
    }

    private var label: String {
        if case .tool(let c) = item.kind { return ToolSummary.chipLabel(c) }
        return "Thought"
    }

    private var statusSymbol: String {
        switch phase {
        case .running: return "circle.dotted"
        case .failed: return "xmark.circle.fill"
        case .done, .thought: return "checkmark.circle.fill"
        }
    }

    private var statusTint: Color {
        switch phase {
        case .running: return HelmColor.lime
        case .failed: return HelmColor.red
        case .done, .thought: return HelmColor.lime.opacity(0.75)
        }
    }

    private var fill: Color {
        switch phase {
        case .failed: return HelmColor.red.opacity(0.10)
        case .running: return HelmColor.lime.opacity(0.08)
        default: return Color.white.opacity(selected ? 0.08 : 0.045)
        }
    }

    private var stroke: Color {
        if selected { return HelmColor.lime.opacity(0.6) }
        switch phase {
        case .failed: return HelmColor.red.opacity(0.4)
        case .running: return HelmColor.lime.opacity(0.35)
        default: return HelmColor.hairlineStrong
        }
    }

    private var accessibilityState: String {
        switch phase {
        case .running: return "running"
        case .failed: return "failed"
        case .done: return "done"
        case .thought: return "thinking"
        }
    }
}

/// A light band sweeping across a running chip.
private struct ChipShimmer: View {
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: scenePhase != .active)) { tl in
            let p = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
            LinearGradient(colors: [.clear, HelmColor.lime.opacity(0.22), .clear],
                           startPoint: UnitPoint(x: p * 2 - 0.7, y: 0.5),
                           endPoint: UnitPoint(x: p * 2 - 0.1, y: 0.5))
                .clipShape(Capsule())
        }
        .allowsHitTesting(false)
    }
}

/// What a tapped chip shows: the call's input and output, or the thought.
private struct ChipDetail: View {
    let item: ChatItem
    let isLive: Bool

    var body: some View {
        switch item.kind {
        case .tool(let call):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: ToolSummary.symbol(call.name))
                    Text(call.name).font(HelmFont.mono(.footnote, weight: .semibold))
                }
                .foregroundStyle(call.isError ? HelmColor.red : HelmColor.textPrimary)
                ToolCallDetail(call: call, isLive: isLive)
            }
        case .thinking(let text):
            Text(text)
                .font(.footnote)
                .italic()
                .foregroundStyle(HelmColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }
}

/// Left-to-right wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y + (row.height - size.height) / 2),
                                  proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if !row.indices.isEmpty, needed > maxWidth {
                rows.append(row)
                row = Row(y: row.y + row.height + lineSpacing)
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: - Scenes

/// Hand-drawn vector loops, one per tool kind. `t` is seconds; everything is periodic.
struct ToolSceneCanvas: View {
    let kind: ToolKind
    let t: Double

    var body: some View {
        Canvas { ctx, size in Self.draw(kind, ctx, size, t) }
    }

    static func draw(_ kind: ToolKind, _ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        switch kind {
        case .terminal: terminal(ctx, size, t)
        case .read: read(ctx, size, t)
        case .edit: edit(ctx, size, t)
        case .search: search(ctx, size, t)
        case .web: web(ctx, size, t)
        case .agent: agent(ctx, size, t)
        case .todo: todo(ctx, size, t)
        case .other: gears(ctx, size, t)
        }
    }

    private static let lime = HelmColor.lime
    private static let dim = HelmColor.textTertiary
    private static let faint = HelmColor.textTertiary.opacity(0.35)

    /// Lines of "code" scroll up, a cursor blinks and types out the newest line.
    static func terminal(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let lineH = s.height / 6
        let speed = 1.6
        let scroll = (t * speed).truncatingRemainder(dividingBy: 1)
        let base = Int(t * speed)
        for i in 0..<7 {
            let y = s.height - CGFloat(Double(i) + scroll) * lineH - lineH * 0.5
            guard y > 0 else { continue }
            let seed = (base - i) &* 2654435761
            let w = 0.35 + Double(abs(seed % 55)) / 100
            var width = s.width * 0.78 * w
            if i == 0 { width *= min(1, scroll * 1.3) }
            let x: CGFloat = 14
            let fade = 1 - Double(i) / 7
            // prompt chevron
            var chev = Path()
            chev.move(to: CGPoint(x: 2, y: y - 3)); chev.addLine(to: CGPoint(x: 6, y: y)); chev.addLine(to: CGPoint(x: 2, y: y + 3))
            ctx.stroke(chev, with: .color((i == 0 ? lime : dim).opacity(fade)), lineWidth: 1.4)
            ctx.fill(Path(roundedRect: CGRect(x: x, y: y - 2, width: max(width, 2), height: 4), cornerRadius: 2),
                     with: .color((i == 0 ? lime : dim).opacity(fade * (i == 0 ? 0.9 : 0.6))))
            if i == 0 && Int(t * 3) % 2 == 0 {
                ctx.fill(Path(CGRect(x: x + width + 2, y: y - 4, width: 5, height: 8)), with: .color(lime))
            }
        }
    }

    /// A stack of pages; the top one flips over the spine.
    static func read(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let w = s.width * 0.38, h = s.height * 0.7
        let cx = s.width / 2, top = (s.height - h) / 2
        let leftRect = CGRect(x: cx - w, y: top, width: w, height: h)
        let rightRect = CGRect(x: cx, y: top, width: w, height: h)
        for r in [leftRect, rightRect] {
            ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(HelmColor.raised))
            ctx.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(faint), lineWidth: 1)
            for k in 0..<5 {
                let ly = r.minY + 8 + CGFloat(k) * (h - 16) / 5
                ctx.fill(Path(CGRect(x: r.minX + 5, y: ly, width: r.width - 10 - CGFloat(k % 2) * 6, height: 1.5)), with: .color(faint))
            }
        }
        let phase = (t / 1.4).truncatingRemainder(dividingBy: 1)
        let c = cos(phase * .pi) // 1 → -1
        let pw = w * CGFloat(abs(c))
        let px = c >= 0 ? cx : cx - pw
        let page = CGRect(x: px, y: top - CGFloat(sin(phase * .pi)) * 4, width: pw, height: h)
        ctx.fill(Path(roundedRect: page, cornerRadius: 3), with: .color(HelmColor.raisedHigh))
        ctx.stroke(Path(roundedRect: page, cornerRadius: 3), with: .color(lime.opacity(0.8)), lineWidth: 1.2)
        var spine = Path(); spine.move(to: CGPoint(x: cx, y: top)); spine.addLine(to: CGPoint(x: cx, y: top + h))
        ctx.stroke(spine, with: .color(lime.opacity(0.5)), lineWidth: 1)
    }

    /// A pencil scribbling a wavy line across a page.
    static func edit(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let page = CGRect(x: s.width * 0.12, y: s.height * 0.1, width: s.width * 0.76, height: s.height * 0.8)
        ctx.fill(Path(roundedRect: page, cornerRadius: 4), with: .color(HelmColor.raised))
        let rows = 3
        let cycle = 3.0
        let p = (t / cycle).truncatingRemainder(dividingBy: 1)
        let rowF = p * Double(rows)
        let row = Int(rowF)
        let frac = rowF - Double(row)
        var tip = CGPoint(x: page.minX + 6, y: page.minY + 14)
        for r in 0..<rows {
            let y = page.minY + 14 + CGFloat(r) * (page.height - 24) / CGFloat(rows - 1)
            let upto = r < row ? 1.0 : (r == row ? frac : 0)
            guard upto > 0 else { continue }
            var line = Path()
            let x0 = page.minX + 6, span = page.width - 12
            let steps = 30
            for k in 0...Int(Double(steps) * upto) {
                let fx = Double(k) / Double(steps)
                let pt = CGPoint(x: x0 + span * CGFloat(fx), y: y + CGFloat(sin(fx * 18 + Double(r)) * 2.5))
                if k == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                tip = pt
            }
            ctx.stroke(line, with: .color(r == row ? lime : dim), lineWidth: 1.6)
        }
        // pencil
        var pen = ctx
        pen.translateBy(x: tip.x, y: tip.y)
        pen.rotate(by: .degrees(-40))
        var barrel = Path(); barrel.addRect(CGRect(x: 4, y: -3, width: 22, height: 6))
        var nib = Path(); nib.move(to: CGPoint(x: 0, y: 0)); nib.addLine(to: CGPoint(x: 4, y: -3)); nib.addLine(to: CGPoint(x: 4, y: 3)); nib.closeSubpath()
        pen.fill(barrel, with: .color(HelmColor.amber))
        pen.fill(nib, with: .color(HelmColor.textPrimary))
        pen.fill(Path(CGRect(x: 24, y: -3, width: 4, height: 6)), with: .color(HelmColor.red.opacity(0.8)))
    }

    /// A lens drifts over a dot grid; dots under it light up and swell.
    static func search(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let lens = CGPoint(x: s.width / 2 + CGFloat(sin(t * 1.3)) * s.width * 0.28,
                           y: s.height / 2 + CGFloat(sin(t * 0.9 + 1)) * s.height * 0.22)
        let r = s.width * 0.2
        let n = 7
        for i in 0..<n {
            for j in 0..<n {
                let p = CGPoint(x: s.width * CGFloat(i + 1) / CGFloat(n + 1), y: s.height * CGFloat(j + 1) / CGFloat(n + 1))
                let d = hypot(p.x - lens.x, p.y - lens.y)
                let inside = d < r
                let dr: CGFloat = inside ? 2.6 : 1.3
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - dr, y: p.y - dr, width: dr * 2, height: dr * 2)),
                         with: .color(inside ? lime : faint))
            }
        }
        ctx.stroke(Path(ellipseIn: CGRect(x: lens.x - r, y: lens.y - r, width: r * 2, height: r * 2)),
                   with: .color(HelmColor.textPrimary), lineWidth: 2)
        var handle = Path()
        handle.move(to: CGPoint(x: lens.x + r * 0.72, y: lens.y + r * 0.72))
        handle.addLine(to: CGPoint(x: lens.x + r * 1.35, y: lens.y + r * 1.35))
        ctx.stroke(handle, with: .color(HelmColor.textPrimary), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
    }

    /// A spinning wireframe globe with a packet in orbit.
    static func web(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let c = CGPoint(x: s.width / 2, y: s.height / 2)
        let r = min(s.width, s.height) * 0.36
        let globe = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        ctx.fill(Path(ellipseIn: globe), with: .color(HelmColor.raised))
        ctx.stroke(Path(ellipseIn: globe), with: .color(dim), lineWidth: 1.2)
        for k in 0..<4 {
            let ph = (t * 0.5 + Double(k) / 4).truncatingRemainder(dividingBy: 1)
            let w = r * CGFloat(abs(cos(ph * .pi)))
            let front = ph < 0.5
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - w, y: c.y - r, width: w * 2, height: r * 2)),
                       with: .color(front ? lime.opacity(0.7) : faint), lineWidth: 1)
        }
        for lat in [-0.5, 0.0, 0.5] {
            let y = c.y + r * CGFloat(lat)
            let hw = r * CGFloat(sqrt(1 - lat * lat))
            var p = Path(); p.move(to: CGPoint(x: c.x - hw, y: y)); p.addLine(to: CGPoint(x: c.x + hw, y: y))
            ctx.stroke(p, with: .color(faint), lineWidth: 1)
        }
        let a = t * 2.2
        let orbit = CGPoint(x: c.x + CGFloat(cos(a)) * r * 1.25, y: c.y + CGFloat(sin(a)) * r * 0.45)
        ctx.fill(Path(ellipseIn: CGRect(x: orbit.x - 3, y: orbit.y - 3, width: 6, height: 6)), with: .color(HelmColor.amber))
    }

    /// A hub with helpers orbiting, linked by flickering beams.
    static func agent(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let c = CGPoint(x: s.width / 2, y: s.height / 2)
        let r = min(s.width, s.height) * 0.34
        for k in 0..<3 {
            let a = t * 1.1 + Double(k) * 2 * .pi / 3
            let p = CGPoint(x: c.x + CGFloat(cos(a)) * r, y: c.y + CGFloat(sin(a)) * r)
            var beam = Path(); beam.move(to: c); beam.addLine(to: p)
            let on = (Int(t * 4) + k) % 3 == 0
            ctx.stroke(beam, with: .color(on ? lime : faint), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3], dashPhase: CGFloat(-t * 20)))
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(HelmColor.raisedHigh))
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(on ? lime : dim), lineWidth: 1.4)
        }
        let pulse = 9 + CGFloat(sin(t * 4)) * 1.5
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - pulse, y: c.y - pulse, width: pulse * 2, height: pulse * 2)), with: .color(lime))
    }

    /// Three boxes get ticked in turn, then reset.
    static func todo(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let p = (t / 2.4).truncatingRemainder(dividingBy: 1) * 4
        for i in 0..<3 {
            let y = s.height * (0.22 + 0.28 * CGFloat(i))
            let box = CGRect(x: s.width * 0.12, y: y - 7, width: 14, height: 14)
            ctx.stroke(Path(roundedRect: box, cornerRadius: 3), with: .color(dim), lineWidth: 1.4)
            let done = max(0, min(1, p - Double(i)))
            ctx.fill(Path(roundedRect: CGRect(x: box.maxX + 8, y: y - 2, width: (s.width * 0.55) * CGFloat(i == 1 ? 0.7 : 1), height: 4), cornerRadius: 2),
                     with: .color(done >= 1 ? faint : dim.opacity(0.7)))
            if done > 0 {
                var tick = Path()
                let a = CGPoint(x: box.minX + 3, y: box.midY)
                let b = CGPoint(x: box.minX + 6, y: box.maxY - 3)
                let e = CGPoint(x: box.maxX - 2, y: box.minY + 2)
                tick.move(to: a)
                if done < 0.4 {
                    let f = CGFloat(done / 0.4)
                    tick.addLine(to: CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
                } else {
                    let f = CGFloat((done - 0.4) / 0.6)
                    tick.addLine(to: b)
                    tick.addLine(to: CGPoint(x: b.x + (e.x - b.x) * f, y: b.y + (e.y - b.y) * f))
                }
                ctx.stroke(tick, with: .color(lime), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
        }
    }

    /// Two meshing gears.
    static func gears(_ ctx: GraphicsContext, _ s: CGSize, _ t: Double) {
        let big = min(s.width, s.height) * 0.28
        let small = big * 0.62
        let c1 = CGPoint(x: s.width * 0.4, y: s.height * 0.42)
        let c2 = CGPoint(x: c1.x + big + small * 0.82, y: c1.y + big * 0.55)
        drawGear(ctx, center: c1, radius: big, teeth: 10, angle: t * 0.9, color: lime)
        drawGear(ctx, center: c2, radius: small, teeth: 7, angle: -t * 0.9 * 10 / 7 + .pi / 7, color: dim)
    }

    private static func drawGear(_ ctx: GraphicsContext, center: CGPoint, radius: CGFloat, teeth: Int, angle: Double, color: Color) {
        var p = Path()
        let inner = radius * 0.78
        let steps = teeth * 4
        for k in 0..<steps {
            let a = angle + Double(k) / Double(steps) * 2 * .pi
            let rr = (k % 4 == 0 || k % 4 == 1) ? radius : inner
            let pt = CGPoint(x: center.x + CGFloat(cos(a)) * rr, y: center.y + CGFloat(sin(a)) * rr)
            if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        ctx.stroke(p, with: .color(color), lineWidth: 1.6)
        let hub = radius * 0.28
        ctx.stroke(Path(ellipseIn: CGRect(x: center.x - hub, y: center.y - hub, width: hub * 2, height: hub * 2)), with: .color(color), lineWidth: 1.4)
    }
}
