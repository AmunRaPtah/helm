import SwiftUI

/// Colour, shape and destination of graph nodes. Colour never works alone:
/// shape says what a thing is and its label names it.
enum GraphStyle {
    static let themes = ["Research", "Publications", "Ventures", "Applications", "Notes"]

    /// The themes in this graph: the known ones in their usual order, then any new ones.
    static func themes(in g: MissionGraph) -> [String] {
        let present = Set(g.nodes.map(\.theme))
        return themes.filter(present.contains) + present.subtracting(themes).sorted()
    }

    static func color(_ theme: String) -> Color {
        switch theme {
        case "Research": return Color(hex: 0x3987E5)
        case "Publications": return Color(hex: 0xD95926)
        case "Ventures": return Color(hex: 0x199E70)
        case "Applications": return Color(hex: 0xA8ADB3)
        default: return Color(hex: 0x74797F)
        }
    }

    static func typeTitle(_ type: String) -> String {
        switch type {
        case "track": return "Track"
        case "application": return "Application"
        case "note": return "Note"
        default: return MissionStyle.sentence(type)
        }
    }

    static func path(_ type: String, in r: CGRect) -> Path {
        switch type {
        case "track": return Path(ellipseIn: r)
        case "application": return Path(roundedRect: r.insetBy(dx: r.width * 0.06, dy: r.height * 0.06), cornerRadius: 2)
        default:
            var p = Path()
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY))
            p.closeSubpath()
            return p
        }
    }

    /// Where "Open" goes: the track, the application's folder, or the folder a note is in.
    static func route(_ n: MissionGraph.Node) -> MissionRoute? {
        if n.type == "track" { return n.ref.map { .project($0) } }
        guard let p = n.path else { return nil }
        return .folder(n.type == "note" ? (p as NSString).deletingLastPathComponent : p)
    }
}

struct GraphMark: Shape {
    let type: String
    func path(in rect: CGRect) -> Path { GraphStyle.path(type, in: rect) }
}

/// A connected thing and why it is connected.
struct GraphLinkLabel: View {
    let node: MissionGraph.Node
    let why: String
    let mine: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
            GraphMark(type: node.type)
                .fill(GraphStyle.color(node.theme))
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(node.label)
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textPrimary)
                    .lineLimit(2)
                Text(mine ? (why.isEmpty ? "Your link" : "Your link: \(why)") : why)
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
                    .lineLimit(2)
            }
            .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Maps layout space to the screen.
private struct Viewport {
    var size: CGSize
    var camera: CGPoint
    var scale: CGFloat

    init(size: CGSize, camera: CGPoint, zoom: CGFloat) {
        self.size = size
        self.camera = camera
        scale = max(0.01, min((size.width - 56) / 1000, (size.height - 56) / 1300)) * zoom
    }

    func screen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.x - camera.x) * scale, y: size.height / 2 + (p.y - camera.y) * scale)
    }
}

/// The drawn graph. Drag to move, pinch to zoom, tap to pick.
struct GraphMap: View {
    let graph: MissionGraph
    let positions: [String: CGPoint]
    let hidden: Set<String>
    let selected: String?
    let onTap: (String?) -> Void

    @State private var camera = CGPoint.zero
    @State private var zoom: CGFloat = 1
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: CGFloat = 1

    private static let zooms: ClosedRange<CGFloat> = 0.7...7

    var body: some View {
        GeometryReader { geo in
            let view = viewport(geo.size)
            Canvas { ctx, _ in draw(&ctx, view) }
                .contentShape(Rectangle())
                .gesture(move(view.scale).simultaneously(with: magnify))
                .simultaneousGesture(SpatialTapGesture().onEnded { onTap(hit($0.location, view)) })
        }
        .clipped()
        .onAppear { centre(on: selected) }
        .onChange(of: selected) { centre(on: selected) }
        .accessibilityElement()
        .accessibilityLabel("Graph of \(graph.nodes.count) items and \(graph.edges.count) links")
        .accessibilityHint("Switch to List to go through them")
        .accessibilityIdentifier("graph-map")
    }

    private var liveZoom: CGFloat { min(max(zoom * pinch, Self.zooms.lowerBound), Self.zooms.upperBound) }

    private func viewport(_ size: CGSize) -> Viewport {
        var v = Viewport(size: size, camera: camera, zoom: liveZoom)
        v.camera.x -= drag.width / v.scale
        v.camera.y -= drag.height / v.scale
        return v
    }

    private func move(_ scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($drag) { v, s, _ in s = v.translation }
            .onEnded { v in
                camera.x = min(max(camera.x - v.translation.width / scale, -600), 600)
                camera.y = min(max(camera.y - v.translation.height / scale, -750), 750)
            }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .updating($pinch) { v, s, _ in s = v.magnification }
            .onEnded { v in
                zoom = min(max(zoom * v.magnification, Self.zooms.lowerBound), Self.zooms.upperBound)
            }
    }

    private func centre(on id: String?) {
        guard let id, let p = positions[id] else { return }
        withHelmAnimation(HelmMotion.smooth) {
            camera = p
            zoom = max(zoom, 2)
        }
    }

    private func hit(_ at: CGPoint, _ view: Viewport) -> String? {
        var best: (id: String, d: CGFloat)?
        for n in graph.nodes where !hidden.contains(n.theme) {
            guard let p = positions[n.id].map(view.screen) else { continue }
            let d = hypot(p.x - at.x, p.y - at.y)
            if d < 26, d < (best?.d ?? .infinity) { best = (n.id, d) }
        }
        return best?.id
    }

    // MARK: Drawing

    private func draw(_ ctx: inout GraphicsContext, _ view: Viewport) {
        let nodes = graph.nodes.filter { !hidden.contains($0.theme) && positions[$0.id] != nil }
        let shown = Set(nodes.map(\.id))
        let at = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, view.screen(positions[$0.id]!)) })
        var degree: [String: Int] = [:]
        var near: Set<String> = []
        for e in graph.edges {
            degree[e.a, default: 0] += 1
            degree[e.b, default: 0] += 1
            if let s = selected, let o = e.other(s) { near.insert(o) }
        }
        let focus = selected.flatMap { shown.contains($0) ? $0 : nil }
        func lit(_ id: String) -> Bool { focus == nil || id == focus || near.contains(id) }

        for e in graph.edges {
            guard let a = at[e.a], let b = at[e.b] else { continue }
            let on = focus != nil && (e.a == focus || e.b == focus)
            var line = Path()
            line.move(to: a)
            line.addLine(to: b)
            let color = e.mine ? HelmColor.lime : HelmColor.textPrimary
            let opacity = on ? 0.7 : focus != nil ? 0.05 : e.mine ? 0.7 : 0.16
            ctx.stroke(line, with: .color(color.opacity(opacity)), lineWidth: e.mine ? 2 : 1)
        }

        let grow = min(1.6, max(1, liveZoom.squareRoot()))
        var taken: [CGRect] = []
        var rects: [String: CGRect] = [:]
        for n in nodes {
            let p = at[n.id]!
            let r = (4 + CGFloat(min(degree[n.id] ?? 0, 16)).squareRoot() * 1.7) * grow
            let rect = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
            rects[n.id] = rect
            let shape = GraphStyle.path(n.type, in: rect)
            ctx.fill(GraphStyle.path(n.type, in: rect.insetBy(dx: -2, dy: -2)), with: .color(HelmColor.bg))
            ctx.fill(shape, with: .color(GraphStyle.color(n.theme).opacity(lit(n.id) ? 1 : 0.2)))
            if lit(n.id) {
                taken.append(rect)
                if n.status == .waiting || n.status == .drifting {
                    let ring = Path(ellipseIn: rect.insetBy(dx: -4, dy: -4))
                    ctx.stroke(ring, with: .color(HelmColor.textPrimary),
                               style: StrokeStyle(lineWidth: 1.5, dash: n.status == .drifting ? [3, 3] : []))
                }
            }
            if n.id == focus {
                ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -8, dy: -8)), with: .color(HelmColor.lime), lineWidth: 2)
            }
        }

        // Names, most important first, wherever they do not cover each other.
        func rank(_ n: MissionGraph.Node) -> Int {
            (n.id == focus ? 1000 : 0) + (near.contains(n.id) ? 500 : 0) + (n.type == "track" ? 50 : 0) + (degree[n.id] ?? 0)
        }
        let frame = CGRect(origin: .zero, size: view.size)
        for n in nodes.filter({ lit($0.id) }).sorted(by: { rank($0) > rank($1) }) {
            guard let r = rects[n.id], frame.intersects(r) else { continue }
            if focus == nil, n.type != "track", liveZoom < 1.8 { continue }
            let name = n.label.count > 28 ? n.label.prefix(27) + "\u{2026}" : n.label[...]
            let text = ctx.resolve(Text(String(name)).font(.caption2.weight(n.id == focus ? .semibold : .regular))
                .foregroundStyle(n.id == focus ? HelmColor.textPrimary : HelmColor.textSecondary))
            let size = text.measure(in: CGSize(width: 220, height: 40))
            let x = min(max(r.midX - size.width / 2, 4), max(4, view.size.width - size.width - 4))
            let spots = [CGRect(x: x, y: r.maxY + 5, width: size.width, height: size.height),
                         CGRect(x: x, y: r.minY - 5 - size.height, width: size.width, height: size.height)]
            guard let spot = spots.first(where: { s in !taken.contains { $0.intersects(s) } })
                    ?? (n.id == focus ? spots[0] : nil) else { continue }
            taken.append(spot.insetBy(dx: -3, dy: -1))
            ctx.draw(text, in: spot)
        }
    }
}
