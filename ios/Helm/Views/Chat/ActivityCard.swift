import SwiftUI

/// The one card for everything the agent does in a turn: a header with state,
/// step count and time, then the steps joined by a rail.
struct ActivityCard: View {
    let turn: TurnCard
    /// Used when the turn's own start time is not known.
    let fallbackStart: Date
    var onRetry: (() -> Void)?
    var onShowOutput: (String) -> Void

    /// How many folded steps have been opened.
    @State private var revealed = 0

    private static let foldAbove = 5
    private static let keepVisible = 4
    /// Long turns run to hundreds of steps; open them a batch at a time.
    private static let batch = 50

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            ActivityHeader(turn: turn, start: start, onRetry: onRetry)
            if turn.showsSteps && !turn.steps.isEmpty { steps }
        }
        .padding(HelmSpace.lg)
        .helmCard()
        .helmAnimation(HelmMotion.smooth, value: turn.phase)
        .helmAnimation(HelmMotion.smooth, value: turn.steps.count)
    }

    private var start: Date {
        turn.startedAt.map { Date(timeIntervalSince1970: $0) } ?? fallbackStart
    }

    private var steps: some View {
        let folded = foldable
        let hidden = folded.prefix(max(0, folded.count - revealed))
        let hiddenIds = Set(hidden.map(\.id))
        return VStack(alignment: .leading, spacing: 0) {
            if !folded.isEmpty {
                FoldButton(title: foldTitle(hidden), isOpen: hidden.isEmpty) { toggleFold(open: !hidden.isEmpty) }
            }
            ForEach(turn.steps.filter { !hiddenIds.contains($0.id) }) { step in
                StepRow(step: step, state: state(of: step), isLast: step.number == turn.steps.count,
                        isLive: turn.phase == .live) { onShowOutput(step.id) }
                    .transition(HelmMotion.appear)
            }
        }
        // Rows carry their own 8pt inset so the running one can be highlighted.
        .padding(.horizontal, -HelmSpace.sm)
    }

    /// Older finished steps fold away; anything still running stays visible.
    private var foldable: [ActivityStep] {
        guard turn.steps.count > Self.foldAbove else { return [] }
        return turn.steps.dropLast(Self.keepVisible).filter { state(of: $0) != .running }
    }

    private func foldTitle(_ hidden: ArraySlice<ActivityStep>) -> String {
        guard !hidden.isEmpty else { return "Show fewer" }
        let failed = hidden.filter(\.call.isError).count
        let base = "+ \(hidden.count) earlier step\(hidden.count == 1 ? "" : "s")"
        return failed == 0 ? base : base + ", \(failed) failed"
    }

    private func toggleFold(open: Bool) {
        Haptics.tap()
        withHelmAnimation(HelmMotion.smooth) { revealed = open ? revealed + Self.batch : 0 }
    }

    private func state(of step: ActivityStep) -> StepState {
        if step.call.isError { return .failed }
        if step.call.output != nil { return .done }
        return turn.phase == .live ? .running : .stopped
    }
}

enum StepState: Equatable { case done, running, failed, stopped }

// MARK: - Header

private struct ActivityHeader: View {
    let turn: TurnCard
    let start: Date
    var onRetry: (() -> Void)?

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            HStack(spacing: HelmSpace.sm) {
                mark.frame(width: 16, height: 16)
                line
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityIdentifier("activity-header")
            Spacer(minLength: 0)
            if turn.phase == .failed, let onRetry {
                Button {
                    onRetry()
                } label: {
                    Text("Retry")
                        .font(HelmFont.subhead.weight(.semibold))
                        .foregroundStyle(HelmColor.lime)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .padding(.vertical, -HelmSpace.md)
                .accessibilityHint("Sends your last message again")
                .accessibilityIdentifier("activity-retry")
            }
        }
    }

    @ViewBuilder
    private var mark: some View {
        switch turn.phase {
        case .live:
            PulseDot(color: HelmColor.lime, size: 8, isActive: true)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(HelmFont.subhead)
                .foregroundStyle(HelmColor.success)
                .transition(HelmMotion.pop)
        case .failed:
            Circle().fill(HelmColor.danger).frame(width: 8, height: 8)
                .transition(HelmMotion.pop)
        case .stopped:
            Image(systemName: "stop.circle")
                .font(HelmFont.subhead)
                .foregroundStyle(HelmColor.muted)
                .transition(HelmMotion.pop)
        }
    }

    private var line: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(HelmFont.subhead.weight(.semibold))
                .foregroundStyle(HelmColor.textPrimary)
                .contentTransition(.opacity)
            if let steps { Text(" \u{00B7} " + steps).font(HelmFont.subhead) }
            if turn.phase == .live && !turn.isPartial {
                Text(" \u{00B7} ").font(HelmFont.subhead)
                TimelineView(.periodic(from: start, by: 1)) { context in
                    clock(context.date.timeIntervalSince(start))
                }
            } else if let elapsed = turn.elapsed {
                Text(" \u{00B7} ").font(HelmFont.subhead)
                clock(elapsed)
            }
        }
        .foregroundStyle(HelmColor.muted)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func clock(_ seconds: Double) -> some View {
        Text(StepText.clock(seconds)).font(HelmFont.mono(.footnote))
    }

    private var title: String {
        switch turn.phase {
        case .live: return "Working"
        case .done: return "Done"
        case .stopped: return "Stopped"
        case .failed:
            guard !turn.isPartial, let n = failedStep else { return "Failed" }
            return "Failed at step \(n)"
        }
    }

    /// The step it broke on: the last one, whether or not that call itself errored.
    private var failedStep: Int? {
        (turn.steps.last { $0.call.isError } ?? turn.steps.last)?.number
    }

    private var steps: String? {
        let n = turn.steps.count
        guard n > 0 else { return nil }
        switch turn.phase {
        case .live:
            if turn.isPartial { return "\(n)+ steps" }
            let current = turn.steps.last { $0.call.output == nil && !$0.call.isError }?.number ?? n
            return "step \(current) of \(n)"
        case .failed:
            return nil
        case .done, .stopped:
            return "\(n)\(turn.isPartial ? "+" : "") step\(n == 1 && !turn.isPartial ? "" : "s")"
        }
    }

    private var spoken: String {
        var parts = [title]
        if let steps { parts.append(steps) }
        if turn.phase != .live, let elapsed = turn.elapsed {
            let f = DateComponentsFormatter()
            f.unitsStyle = .full
            f.allowedUnits = [.hour, .minute, .second]
            if let t = f.string(from: elapsed) { parts.append(t) }
        }
        return parts.joined(separator: ", ")
    }
}

private struct FoldButton: View {
    let title: String
    let isOpen: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: HelmSpace.xs) {
                Text(title).contentTransition(.opacity)
                DisclosureChevron(isExpanded: isOpen)
            }
            .font(HelmFont.caption)
            .foregroundStyle(HelmColor.muted)
            .padding(.horizontal, HelmSpace.sm)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("earlier-steps")
    }
}

// MARK: - Step

private struct StepRow: View {
    let step: ActivityStep
    let state: StepState
    let isLast: Bool
    let isLive: Bool
    var onShowOutput: () -> Void

    @State private var expanded = false

    private static let mark: CGFloat = 24
    /// A heredoc can be megabytes; the rest is in the output sheet.
    private static let expandedLimit = 4_000

    var body: some View {
        HStack(alignment: .top, spacing: HelmSpace.md) {
            StepMark(state: state).frame(width: Self.mark, height: Self.mark)
            VStack(alignment: .leading, spacing: HelmSpace.xs) {
                summary
                if expanded {
                    ForEach(Array(step.thoughts.enumerated()), id: \.offset) { _, thought in
                        ThinkingBlock(text: thought)
                    }
                }
                if showsOutputButton { outputButton }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(HelmSpace.sm)
        .background {
            RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous)
                .fill(Color.white.opacity(state == .running ? 0.04 : 0))
        }
        .background(alignment: .topLeading) {
            if !isLast { StepRail(animated: isLive).padding(.leading, HelmSpace.sm + Self.mark / 2 - 0.5) }
        }
        .helmAnimation(HelmMotion.snappy, value: state)
    }

    private var summary: some View {
        let command = StepText.command(step.call)
        return Button {
            Haptics.tap()
            withHelmAnimation(HelmMotion.smooth) { expanded.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(StepText.title(step.call, running: state == .running))
                    .font(HelmFont.body.weight(.medium))
                    .foregroundStyle(titleInk)
                    .lineLimit(expanded ? nil : 2)
                if !command.isEmpty {
                    Text(String(command.prefix(Self.expandedLimit)))
                        .font(HelmFont.mono(.caption2))
                        .foregroundStyle(HelmColor.muted)
                        .lineLimit(expanded ? nil : 2)
                        .truncationMode(.tail)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: Self.mark, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(spoken)
        .accessibilityHint(expanded ? "Shows less" : "Shows the full command")
        .accessibilityIdentifier("step-\(step.number)")
    }

    private var titleInk: Color {
        switch state {
        case .running: return HelmColor.lime
        case .failed: return HelmColor.danger
        case .done, .stopped: return HelmColor.textPrimary
        }
    }

    private var spoken: String {
        let status: String
        switch state {
        case .done: status = "done"
        case .running: status = "running"
        case .failed: status = "failed"
        case .stopped: status = "stopped"
        }
        return "Step \(step.number), \(StepText.title(step.call, running: state == .running)), \(status)"
    }

    private var showsOutputButton: Bool {
        guard state != .stopped || step.call.output != nil else { return false }
        return isLast || expanded || state == .running || state == .failed
    }

    private var outputButton: some View {
        Button {
            Haptics.tap()
            onShowOutput()
        } label: {
            Text("Show output")
                .font(HelmFont.caption.weight(.medium))
                .foregroundStyle(HelmColor.textSecondary)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .padding(.vertical, -HelmSpace.sm)
        .accessibilityLabel("Show output of step \(step.number)")
        .accessibilityIdentifier("show-output-\(step.number)")
    }
}

/// The circle in front of a step; the ring turns into a check when it finishes.
private struct StepMark: View {
    let state: StepState

    var body: some View {
        ZStack {
            Circle().fill(fill)
            Circle().strokeBorder(ring, lineWidth: 1.5)
            switch state {
            case .running:
                Circle().fill(HelmColor.lime).frame(width: 8, height: 8).transition(HelmMotion.pop)
            case .done:
                icon("checkmark", HelmColor.textPrimary)
            case .failed:
                icon("xmark", HelmColor.danger)
            case .stopped:
                icon("minus", HelmColor.muted)
            }
        }
        .accessibilityHidden(true)
    }

    private func icon(_ name: String, _ ink: Color) -> some View {
        // Fixed size: it sits inside a fixed 24pt circle.
        Image(systemName: name)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(ink)
            .transition(HelmMotion.pop)
    }

    private var fill: Color {
        switch state {
        case .running: return .clear
        case .failed: return HelmColor.danger.opacity(0.14)
        case .done, .stopped: return Color.white.opacity(0.10)
        }
    }

    private var ring: Color {
        switch state {
        case .running: return HelmColor.lime
        case .failed: return HelmColor.danger.opacity(0.6)
        case .done, .stopped: return .clear
        }
    }
}

/// The line to the next step. Draws downwards when a live turn adds one.
private struct StepRail: View {
    @State private var grown: Bool

    init(animated: Bool) { _grown = State(initialValue: !animated || HelmMotion.reduced) }

    var body: some View {
        Rectangle()
            .fill(HelmColor.line)
            .frame(width: 1)
            .scaleEffect(y: grown ? 1 : 0, anchor: .top)
            // From just under this circle to just above the next one.
            .padding(.top, HelmSpace.sm + 24 + HelmSpace.xxs)
            .padding(.bottom, -(HelmSpace.sm - HelmSpace.xxs))
            .onAppear {
                guard !grown else { return }
                withHelmAnimation(HelmMotion.smooth) { grown = true }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Waiting

/// Shown while helmd starts the agent, or revives one that had stopped.
struct WaitingCard: View {
    let label: String

    var body: some View {
        HStack(spacing: HelmSpace.sm) {
            ProgressView().controlSize(.small).tint(HelmColor.warning)
            Text(label)
                .font(HelmFont.subhead.weight(.semibold))
                .foregroundStyle(HelmColor.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(HelmSpace.lg)
        .helmCard()
        .accessibilityElement(children: .combine)
    }
}
