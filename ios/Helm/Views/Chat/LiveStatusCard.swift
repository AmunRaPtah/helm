import SwiftUI

/// The glass card at the foot of a running chat: a 3D orb showing what the
/// agent is doing, a status phrase taken from the actual activity (or a
/// rotating playful one while it thinks), elapsed time and a step counter.
/// When the turn ends it settles into a "Done" state for a moment.
struct LiveStatusCard: View {
    let model: ChatModel

    var body: some View {
        let running = model.isRunning
        let done = running ? nil : model.finishedTurn
        StatusCardContent(
            mode: done != nil ? .done : (model.isReconnecting ? .waiting : .working),
            activity: model.activity,
            writing: model.live.itemId != nil,
            start: model.turnStart,
            done: done,
            waitingLabel: waitingLabel)
    }

    /// "Reconnecting to Claude…" when helmd revives a dead runner; "Starting" for a new chat.
    private var waitingLabel: String {
        let verb = model.transcript.isEmpty ? "Starting" : "Reconnecting to"
        return "\(verb) \(HarnessStyle.of(model.session.harness).shortName)\u{2026}"
    }
}

struct StatusCardContent: View {
    enum Mode: Equatable { case working, waiting, done }

    let mode: Mode
    let activity: TurnActivity
    let writing: Bool
    let start: Date
    let done: TurnSummary?
    let waitingLabel: String

    var body: some View {
        let tint = mode == .waiting ? HelmColor.amber : HelmColor.lime
        HStack(spacing: 14) {
            StatusOrb(mode: mode, kind: orbKind, tint: tint)
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                PhraseLine(headline: headline, pool: pool, start: start, animated: mode == .working)
                if let detail {
                    Text(detail)
                        .font(HelmFont.mono(.caption2))
                        .foregroundStyle(HelmColor.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .transition(.opacity)
                }
                StatsLine(mode: mode, start: start, steps: done?.steps ?? activity.steps,
                          failures: done?.failures ?? activity.failures, elapsed: done?.elapsed)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .helmGlass(radius: 18, tint: tint, glow: mode == .done ? 0.35 : 1)
        .accessibilityElement(children: .combine)
    }

    private var orbKind: ToolKind? {
        guard mode == .working, let tool = activity.runningTool else { return nil }
        return ToolKind.of(tool.name)
    }

    /// A concrete phrase when we know what is happening; nil rotates the pool.
    private var headline: String? {
        switch mode {
        case .done: return "Done"
        case .waiting: return waitingLabel
        case .working:
            if let tool = activity.runningTool { return StatusPhrases.describe(tool) }
            if writing { return "Writing the reply" }
            return nil
        }
    }

    private var detail: String? {
        guard mode == .working, let tool = activity.runningTool else { return nil }
        let line = ToolSummary.oneLine(tool)
        return line.isEmpty ? nil : line
    }

    private var pool: [String] {
        if let tool = activity.runningTool { return ToolKind.of(tool.name).captions }
        if writing { return StatusPhrases.writing }
        return StatusPhrases.thinking
    }
}

/// Headline that swaps with a soft push. With a concrete headline the pool
/// rotates underneath it as a quieter flavour line.
private struct PhraseLine: View {
    let headline: String?
    let pool: [String]
    let start: Date
    let animated: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: start, by: 3.2)) { tl in
            let tick = max(0, Int(tl.date.timeIntervalSince(start) / 3.2))
            let flavour = pool.isEmpty ? "Working" : pool[(tick + seed) % pool.count]
            VStack(alignment: .leading, spacing: 2) {
                rotating(headline ?? flavour, font: .system(.subheadline, weight: .semibold), color: HelmColor.textPrimary)
                if headline != nil, animated {
                    rotating(flavour, font: .caption.italic(), color: HelmColor.textSecondary)
                }
            }
        }
    }

    private var seed: Int { Int(start.timeIntervalSince1970) % 97 }

    private func rotating(_ text: String, font: Font, color: Color) -> some View {
        ZStack(alignment: .leading) {
            Text(text + (text.hasSuffix("\u{2026}") || text == "Done" ? "" : "\u{2026}"))
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .id(text)
                .transition(reduceMotion ? .opacity : .push(from: .bottom))
        }
        .clipped()
        .animation(HelmMotion.animation(HelmMotion.gentle) ?? .easeInOut(duration: 0.2), value: text)
    }
}

private struct StatsLine: View {
    let mode: StatusCardContent.Mode
    let start: Date
    let steps: Int
    let failures: Int
    let elapsed: Double?

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                Image(systemName: "clock")
                if let elapsed {
                    Text(Self.format(elapsed))
                } else {
                    TimelineView(.periodic(from: start, by: 1)) { tl in
                        Text(Self.format(tl.date.timeIntervalSince(start)))
                    }
                }
            }
            if steps > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "square.stack.3d.up")
                    Text(steps == 1 ? "1 step" : "\(steps) steps")
                        .contentTransition(.numericText())
                }
            }
            if failures > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("\(failures) failed")
                }
                .foregroundStyle(HelmColor.amber)
            }
        }
        .font(HelmFont.mono(.caption2, weight: .medium))
        .foregroundStyle(HelmColor.textTertiary)
        .monospacedDigit()
        .animation(HelmMotion.animation(HelmMotion.snappy), value: steps)
    }

    static func format(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Orb

/// A glass sphere that tilts in 3D, with an orbiting ring of particles and,
/// while a tool runs, that tool's little scene playing inside it.
struct StatusOrb: View {
    let mode: StatusCardContent.Mode
    let kind: ToolKind?
    let tint: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let paused = reduceMotion || scenePhase != .active || mode == .done
        ZStack {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: paused)) { tl in
                let t = reduceMotion ? 0 : tl.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    OrbPainter.draw(ctx, size: size, t: t, kind: kind, tint: tint, solid: mode == .done)
                }
                .rotation3DEffect(.degrees(sin(t * 0.9) * 10), axis: (x: 1, y: 0, z: 0), perspective: 0.55)
                .rotation3DEffect(.degrees(cos(t * 0.7) * 12), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
            }
            if mode == .done {
                Image(systemName: "checkmark")
                    .font(.system(size: 22, weight: .heavy))
                    .foregroundStyle(HelmColor.onLime)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .animation(HelmMotion.animation(HelmMotion.spring), value: mode)
        .accessibilityHidden(true)
    }
}

enum OrbPainter {
    static func draw(_ ctx: GraphicsContext, size: CGSize, t: Double, kind: ToolKind?, tint: Color, solid: Bool) {
        let s = min(size.width, size.height)
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let r = s * 0.36
        let ringR = r * 1.32
        let squash = 0.30
        let ring = Path(ellipseIn: CGRect(x: c.x - ringR, y: c.y - ringR * squash, width: ringR * 2, height: ringR * 2 * squash))

        // Halo.
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - r * 1.4, y: c.y - r * 1.4, width: r * 2.8, height: r * 2.8)),
                 with: .radialGradient(Gradient(colors: [tint.opacity(solid ? 0.35 : 0.24), .clear]),
                                       center: c, startRadius: r * 0.7, endRadius: r * 1.4))
        // Ring and particles behind the sphere.
        ctx.stroke(ring, with: .color(tint.opacity(0.16)), lineWidth: 1)
        particles(ctx, c: c, ringR: ringR, squash: squash, t: t, tint: tint, front: false)

        // Sphere body, lit from the top left.
        let sphere = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        let body: [Color] = solid
            ? [HelmColor.limeGlow, tint, HelmColor.limeDeep.opacity(0.9)]
            : [tint.opacity(0.55), tint.opacity(0.16), HelmColor.obsidian.opacity(0.96)]
        ctx.fill(sphere, with: .radialGradient(Gradient(colors: body),
                                               center: CGPoint(x: c.x - r * 0.35, y: c.y - r * 0.42),
                                               startRadius: 0, endRadius: r * 1.75))

        if !solid {
            var inner = ctx
            inner.clip(to: sphere)
            if let kind {
                // The running tool's scene, seen through the glass.
                let box = r * 1.55
                inner.opacity = 0.75
                inner.translateBy(x: c.x - box / 2, y: c.y - box / 2)
                ToolSceneCanvas.draw(kind, inner, CGSize(width: box, height: box), t)
            } else {
                meridians(inner, c: c, r: r, t: t, tint: tint)
            }
        }

        // Specular highlight and rim light.
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.62, y: c.y - r * 0.82, width: r * 0.78, height: r * 0.46)),
                 with: .linearGradient(Gradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0)]),
                                       startPoint: CGPoint(x: c.x, y: c.y - r * 0.82),
                                       endPoint: CGPoint(x: c.x, y: c.y - r * 0.36)))
        ctx.stroke(sphere, with: .linearGradient(Gradient(colors: [Color.white.opacity(0.4), tint.opacity(0.55)]),
                                                 startPoint: CGPoint(x: c.x, y: c.y - r),
                                                 endPoint: CGPoint(x: c.x, y: c.y + r)),
                   lineWidth: 1)

        // Front half of the ring and the particles passing in front.
        var front = ctx
        front.clip(to: Path(CGRect(x: 0, y: c.y, width: size.width, height: size.height - c.y)))
        front.stroke(ring, with: .color(tint.opacity(0.45)), lineWidth: 1.2)
        particles(ctx, c: c, ringR: ringR, squash: squash, t: t, tint: tint, front: true)
    }

    private static func particles(_ ctx: GraphicsContext, c: CGPoint, ringR: CGFloat, squash: CGFloat,
                                  t: Double, tint: Color, front: Bool) {
        let n = 4
        for k in 0..<n {
            let a = t * 1.3 + Double(k) * 2 * .pi / Double(n)
            let depth = sin(a) // > 0: in front of the sphere
            guard (depth > 0) == front else { continue }
            let p = CGPoint(x: c.x + CGFloat(cos(a)) * ringR, y: c.y + CGFloat(sin(a)) * ringR * squash)
            let size = CGFloat(1.6 + 1.6 * (depth + 1) / 2)
            let alpha = 0.35 + 0.65 * (depth + 1) / 2
            if front {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - size * 2.2, y: p.y - size * 2.2, width: size * 4.4, height: size * 4.4)),
                         with: .color(tint.opacity(0.18 * alpha)))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - size, y: p.y - size, width: size * 2, height: size * 2)),
                     with: .color(tint.opacity(alpha)))
        }
    }

    /// Spinning longitude lines: the sphere turning while the agent thinks.
    private static func meridians(_ ctx: GraphicsContext, c: CGPoint, r: CGFloat, t: Double, tint: Color) {
        for k in 0..<5 {
            let ph = (t * 0.35 + Double(k) / 5).truncatingRemainder(dividingBy: 1)
            let w = r * CGFloat(abs(cos(ph * .pi)))
            let isFront = ph < 0.5
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - w, y: c.y - r, width: w * 2, height: r * 2)),
                       with: .color(tint.opacity(isFront ? 0.42 : 0.12)), lineWidth: 0.9)
        }
        for lat in [-0.55, 0.0, 0.55] {
            let y = c.y + r * CGFloat(lat)
            let hw = r * CGFloat(sqrt(1 - lat * lat))
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - hw, y: y - hw * 0.12, width: hw * 2, height: hw * 0.24)),
                       with: .color(tint.opacity(0.18)), lineWidth: 0.8)
        }
        // A bright mote drifting over the surface.
        let a = t * 0.8
        let p = CGPoint(x: c.x + CGFloat(cos(a)) * r * 0.55, y: c.y + CGFloat(sin(a * 1.3)) * r * 0.4)
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)), with: .color(HelmColor.limeGlow.opacity(0.8)))
    }
}

// MARK: - Phrases

enum StatusPhrases {
    /// Shown while the agent thinks and nothing more specific is known.
    static let thinking = [
        "Thinking it through", "Connecting the dots", "Weighing the options", "Sketching a plan",
        "Reading between the lines", "Lining things up", "Mapping the terrain", "Checking assumptions",
        "Turning it over", "Following a hunch", "Sorting signal from noise", "Drafting an approach",
        "Tracing the logic", "Gathering context", "Putting the pieces together", "Considering edge cases",
        "Charting a course", "Getting oriented", "Running the numbers", "Testing an idea",
        "Narrowing it down", "Cross-checking", "Taking stock", "Lining up the next move",
        "Steering toward an answer", "Plotting the route", "Reviewing the details", "Polishing the plan",
        "Untangling the threads", "Looking for the simplest path", "Double-checking the facts",
        "Holding the helm steady", "Reading the currents", "Trimming the sails", "Taking a bearing",
        "Consulting the charts", "Finding true north",
    ]

    /// Flavour while the reply streams in.
    static let writing = [
        "Finding the right words", "Choosing the phrasing", "Laying it out clearly", "Keeping it tight",
        "Adding the details", "Shaping the answer", "Putting it into words",
    ]

    /// "Reading build.py", "Running tests", "Searching for “TODO”".
    static func describe(_ call: ToolCallItem) -> String {
        let o = ToolSummary.inputObject(call)
        let name = call.name.lowercased()
        let path = o?["file_path"]?.string ?? o?["path"]?.string ?? o?["notebook_path"]?.string
        let file = path.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
        let phrase: String
        switch ToolKind.of(call.name) {
        case .terminal:
            phrase = command(o?["command"]?.string ?? o?["cmd"]?.string ?? call.input,
                             description: o?["description"]?.string)
        case .read:
            phrase = file.map { "Reading \($0)" } ?? "Reading files"
        case .edit:
            let verb = name.contains("write") ? "Writing" : "Editing"
            phrase = file.map { "\(verb) \($0)" } ?? "\(verb) files"
        case .search:
            let q = o?["pattern"]?.string ?? o?["query"]?.string ?? ""
            if name.contains("web") {
                phrase = q.isEmpty ? "Searching the web" : "Searching the web for \u{201C}\(q)\u{201D}"
            } else if name.contains("glob") {
                phrase = q.isEmpty ? "Finding files" : "Finding \(q)"
            } else {
                phrase = q.isEmpty ? "Searching the code" : "Searching for \u{201C}\(q)\u{201D}"
            }
        case .web:
            if let u = o?["url"]?.string, let host = URL(string: u)?.host {
                phrase = "Fetching \(host)"
            } else {
                phrase = "Browsing the web"
            }
        case .agent:
            if let d = o?["description"]?.string, !d.isEmpty { phrase = "Helper: \(d)" } else { phrase = "Briefing a helper" }
        case .todo:
            phrase = "Updating the plan"
        case .other:
            if let skill = o?["skill"]?.string, !skill.isEmpty {
                phrase = "Loading the \(skill) skill"
            } else if name.hasPrefix("mcp__") {
                let parts = call.name.components(separatedBy: "__")
                phrase = parts.count >= 3 ? "Using \(parts[1]): \(parts[2])" : "Using \(call.name)"
            } else {
                phrase = "Using \(call.name)"
            }
        }
        return ToolSummary.clip(phrase, 48)
    }

    private static func command(_ raw: String, description: String?) -> String {
        if let d = description?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty, d.count <= 48 { return d }
        let cmd = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func has(_ words: String...) -> Bool { words.contains { cmd.contains($0) } }
        if has("pytest", "npm test", "go test", "cargo test", "jest", "xcodebuild test", "unittest") { return "Running tests" }
        if cmd.hasPrefix("git ") || has("&& git ", "; git ") { return "Checking git" }
        if has("pip install", "npm install", "apt install", "apt-get install", "brew install", "uv add") { return "Installing packages" }
        if has("make", "build", "tsc", "cargo b") { return "Building" }
        if has("docker") { return "Working with Docker" }
        if has("curl ", "wget ", "http") { return "Calling the network" }
        if has("ssh ", "scp ", "rsync ") { return "Reaching another machine" }
        if cmd.hasPrefix("grep") || cmd.hasPrefix("rg ") { return "Searching the code" }
        if cmd.hasPrefix("ls") || cmd.hasPrefix("find ") || cmd.hasPrefix("tree") { return "Looking around" }
        if cmd.hasPrefix("cat ") || cmd.hasPrefix("head ") || cmd.hasPrefix("tail ") || cmd.hasPrefix("sed -n") { return "Reading files" }
        if has("python", "node ", "bash ", "./") { return "Running a script" }
        return "Running a command"
    }
}
