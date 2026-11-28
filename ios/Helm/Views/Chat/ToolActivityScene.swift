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
        case .terminal: return ["Typing furiously", "Poking the shell", "Herding processes", "Crunching away"]
        case .read: return ["Leafing through files", "Skimming the pages", "Reading the fine print"]
        case .edit: return ["Sharpening the pencil", "Making careful edits", "Redrafting"]
        case .search: return ["Hunting for clues", "Sweeping the codebase", "Following the trail"]
        case .web: return ["Surfing the web", "Fetching from afar", "Asking the internet"]
        case .agent: return ["Briefing a helper", "Dispatching the crew", "Waiting on the team"]
        case .todo: return ["Making a list", "Checking it twice"]
        case .other: return ["Turning the gears", "Tinkering", "Working the levers"]
        }
    }
}

/// Stands in for a run of consecutive tool calls (plus any thinking between them).
/// While live it plays an animated scene for the current tool; once done it folds
/// to a one-line trail of step icons. Tap to see the raw calls.
struct ToolActivityScene: View {
    let items: [ChatItem]
    let accent: Color
    /// The agent is running and this run is the newest thing in the transcript.
    let isActive: Bool

    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var calls: [ToolCallItem] {
        items.compactMap { if case .tool(let c) = $0.kind { return c } else { return nil } }
    }
    private var current: ToolCallItem? { calls.last }
    private var failures: Int { calls.filter(\.isError).count }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                Haptics.tap()
                withHelmAnimation { expanded.toggle() }
            } label: {
                if isActive { liveStage } else { summaryRow }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(isActive ? "Working, step \(calls.count)" : "\(calls.count) steps")
            .accessibilityHint(expanded ? "Hides the tool calls" : "Shows the tool calls")

            if expanded {
                Rectangle().fill(HelmColor.hairline).frame(height: 1)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(items) { item in
                        ChatItemView(item: item, accent: accent, isLive: isActive)
                    }
                }
                .padding(10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(shape.fill(HelmColor.surface))
        .overlay {
            if isActive {
                shape.strokeBorder(HelmColor.lime.opacity(0.35), lineWidth: 1)
                    .shadow(color: HelmColor.lime.opacity(0.25), radius: 6)
            } else {
                shape.strokeBorder(HelmColor.hairline, lineWidth: 1)
            }
        }
        .clipShape(shape)
        .helmAnimation(HelmMotion.gentle, value: isActive)
    }

    // MARK: Live

    private var liveStage: some View {
        let kind = ToolKind.of(current?.name ?? "")
        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: HelmRadius.control, style: .continuous)
                    .fill(HelmColor.obsidian)
                if reduceMotion {
                    Image(systemName: ToolSummary.symbol(current?.name ?? ""))
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(HelmColor.lime)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tl in
                        ToolSceneCanvas(kind: kind, t: tl.date.timeIntervalSinceReferenceDate)
                    }
                    .padding(8)
                }
            }
            .frame(width: 92, height: 92)
            .overlay(RoundedRectangle(cornerRadius: HelmRadius.control, style: .continuous)
                .strokeBorder(HelmColor.hairline, lineWidth: 1))

            VStack(alignment: .leading, spacing: 6) {
                RotatingCaption(captions: kind.captions, animated: !reduceMotion)
                if let current {
                    Text(ToolSummary.oneLine(current))
                        .font(HelmFont.mono(.caption2))
                        .foregroundStyle(HelmColor.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                StepTrail(calls: calls, liveLast: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .contentShape(Rectangle())
    }

    // MARK: Done

    private var summaryRow: some View {
        HStack(spacing: 10) {
            Image(systemName: failures > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                .font(.footnote)
                .foregroundStyle(failures > 0 ? HelmColor.amber : HelmColor.lime)
            Text(summaryText)
                .font(.system(.footnote, weight: .semibold))
                .foregroundStyle(HelmColor.textSecondary)
            StepTrail(calls: calls, liveLast: false)
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(HelmColor.textTertiary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private var summaryText: String {
        let n = calls.count
        let base = n == 1 ? "1 step" : "\(n) steps"
        return failures > 0 ? "\(base) \u{00B7} \(failures) failed" : base
    }
}

/// Small icons for each step, newest last; the live one pulses.
private struct StepTrail: View {
    let calls: [ToolCallItem]
    let liveLast: Bool
    private let maxShown = 10

    var body: some View {
        let shown = Array(calls.suffix(maxShown))
        let hidden = calls.count - shown.count
        HStack(spacing: 4) {
            if hidden > 0 {
                Text("+\(hidden)")
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(HelmColor.textTertiary)
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { i, call in
                let isLive = liveLast && i == shown.count - 1 && call.output == nil
                Image(systemName: ToolSummary.symbol(call.name))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(call.isError ? HelmColor.red : (isLive ? HelmColor.lime : HelmColor.textTertiary))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(isLive ? HelmColor.lime.opacity(0.15) : HelmColor.raised))
                    .symbolEffect(.pulse, isActive: isLive)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .lineLimit(1)
        .helmAnimation(HelmMotion.spring, value: calls.count)
    }
}

/// A caption that swaps every couple of seconds with a little push.
private struct RotatingCaption: View {
    let captions: [String]
    let animated: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2.6)) { tl in
            let idx = animated ? Int(tl.date.timeIntervalSinceReferenceDate / 2.6) % max(captions.count, 1) : 0
            ZStack(alignment: .leading) {
                Text((captions.isEmpty ? "Working" : captions[idx]) + "\u{2026}")
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(HelmColor.textPrimary)
                    .id(idx)
                    .transition(.push(from: .bottom))
            }
            .animation(HelmMotion.gentle, value: idx)
        }
        .clipped()
    }
}

// MARK: - Scenes

/// Hand-drawn vector loops, one per tool kind. `t` is seconds; everything is periodic.
struct ToolSceneCanvas: View {
    let kind: ToolKind
    let t: Double

    var body: some View {
        Canvas { ctx, size in
            switch kind {
            case .terminal: Self.terminal(ctx, size, t)
            case .read: Self.read(ctx, size, t)
            case .edit: Self.edit(ctx, size, t)
            case .search: Self.search(ctx, size, t)
            case .web: Self.web(ctx, size, t)
            case .agent: Self.agent(ctx, size, t)
            case .todo: Self.todo(ctx, size, t)
            case .other: Self.gears(ctx, size, t)
            }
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
