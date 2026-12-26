import Observation
import SwiftUI

// Follow-the-bottom scrolling that never moves text the user is reading.
//
// New output only pulls the view down while the user is already at the
// bottom. Once they scroll up, the view stays put until they come back down
// (or tap jump-to-bottom). `following` changes only when the user scrolls,
// never when content grows, so a big streamed chunk can't knock the view out
// of follow mode and a lazily unloaded row can't trick it back in.

/// Name of the coordinate space put on the ScrollView itself (the viewport).
let bottomFollowViewport = "bottomFollow.viewport"
/// Name of the coordinate space put on the scroll content.
let bottomFollowContent = "bottomFollow.content"

struct BottomFollowMetrics: Equatable {
    /// Sentinel's maxY in content coordinates, which is the content height.
    var contentHeight: CGFloat
    /// Sentinel's maxY in viewport coordinates.
    var bottomInViewport: CGFloat
}

struct BottomFollowKey: PreferenceKey {
    static var defaultValue: BottomFollowMetrics? = nil
    static func reduce(value: inout BottomFollowMetrics?, nextValue: () -> BottomFollowMetrics?) {
        value = nextValue() ?? value
    }
}

/// 1pt marker for the end of the content. Place it in a plain (non-lazy)
/// VStack after the content, so it is always laid out, and give it
/// `.id("bottom")` to use as the scrollTo target.
struct BottomFollowSentinel: View {
    var body: some View {
        GeometryReader { g in
            Color.clear.preference(
                key: BottomFollowKey.self,
                value: BottomFollowMetrics(
                    contentHeight: g.frame(in: .named(bottomFollowContent)).maxY,
                    bottomInViewport: g.frame(in: .named(bottomFollowViewport)).maxY))
        }
        .frame(height: 1)
    }
}

/// A class so the per-frame metrics bookkeeping doesn't invalidate the
/// owning view; only `following` and `hasUnseen` are observed.
@Observable
final class BottomFollower {
    /// True while new content should scroll the view down.
    var following = true
    /// Something new arrived while the user was scrolled up. Set by `noteNew`,
    /// not from the height: lazily measured rows and older pages change that too.
    var hasUnseen = false
    @ObservationIgnored private var last: BottomFollowMetrics?
    @ObservationIgnored private var lastViewport: CGFloat = 0
    /// While a jump is animating, layout shifts must not count as scrolling up.
    @ObservationIgnored private var jumpEnds = Date.distantPast

    /// How close to the bottom (in points) still counts as "at the bottom".
    static let slack: CGFloat = 24

    /// Returns true when a following view should scroll: the content grew, or it
    /// shrank and left the view parked past the end, showing nothing (lazy rows
    /// can measure smaller than estimated). Any other shrink is left alone, so
    /// it can't fight a drag or set off another scroll.
    @discardableResult
    func update(_ m: BottomFollowMetrics?, viewport: CGFloat) -> Bool {
        guard let m else { return false }
        defer { last = m; lastViewport = viewport }
        guard let last else { return false }
        let grew = m.contentHeight > last.contentHeight + 0.5
        let strandedByShrink = m.contentHeight < last.contentHeight - 0.5
            && m.bottomInViewport < viewport - Self.slack
        // Content or viewport size changed: that's layout, not the user, so
        // keep whatever mode we were in.
        guard abs(last.contentHeight - m.contentHeight) < 0.5,
              abs(lastViewport - viewport) < 0.5 else {
            return grew || strandedByShrink
        }
        let distance = m.bottomInViewport - viewport
        if distance <= Self.slack {
            if !following { following = true }
            if hasUnseen { hasUnseen = false }
        } else if m.bottomInViewport > last.bottomInViewport + 0.5, following, Date() > jumpEnds {
            // Moved away from the bottom: the user scrolled up. Moving toward
            // it (e.g. a jump-to-bottom animation) never turns following off.
            following = false
        }
        return false
    }

    func jump() {
        jumpEnds = Date().addingTimeInterval(0.6)
        following = true
        hasUnseen = false
    }

    /// The user took over: scrolling up counts again, even mid-jump.
    func cancelJump() {
        guard Date() < jumpEnds else { return }
        jumpEnds = .distantPast
        // Stopped on the way down: stay here until they reach the bottom.
        if !isAtBottom { following = false }
    }

    func noteNew() {
        if !following, !hasUnseen { hasUnseen = true }
    }

    /// Short of the end or past it. A transcript shorter than the screen also
    /// reads as past the end; scrolling it to the bottom does nothing.
    var isOffBottom: Bool {
        guard let last else { return false }
        return abs(last.bottomInViewport - lastViewport) > Self.slack
    }

    var isAtBottom: Bool {
        guard let last else { return true }
        return last.bottomInViewport - lastViewport <= Self.slack
    }
}

extension View {
    /// Runs when a finger starts moving the scroll view. iOS 17 has no scroll
    /// phases, and a drag gesture there would compete with the scrolling.
    @ViewBuilder
    func onUserDrag(_ action: @escaping () -> Void) -> some View {
        if #available(iOS 18.0, *) {
            self.onScrollPhaseChange { _, phase in
                if phase == .interacting { action() }
            }
        } else {
            self
        }
    }

    /// Open scrolled to the bottom without pinning to the bottom when content
    /// grows. The one-argument `defaultScrollAnchor(.bottom)` also governs
    /// size changes, which drags the reader along with new output. iOS 17 has
    /// no per-role variant, so there the caller's onAppear scroll does the
    /// initial positioning.
    @ViewBuilder
    func startsAtBottom() -> some View {
        if #available(iOS 18.0, *) {
            self.defaultScrollAnchor(.bottom, for: .initialOffset)
        } else {
            self
        }
    }
}
