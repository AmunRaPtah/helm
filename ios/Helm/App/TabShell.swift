import Observation
import SwiftUI
import UIKit

/// State of the floating tab bar: whether each tab is at its root, whether the
/// keyboard is up, and how much room root screens must leave for the bar.
@MainActor @Observable
final class TabShell {
    static let shared = TabShell()

    /// Tabs with a screen pushed on top of their root.
    private(set) var pushed: Set<Int> = []
    private(set) var keyboardUp = false
    /// Room the bar takes above the bottom safe area.
    var inset: CGFloat = 0
    /// A tall sheet is up: the app behind it steps back a little.
    var isReceded = false
    /// Bumped when the selected tab is tapped again.
    private(set) var topTicks: [Int: Int] = [:]

    private init() {
        let center = NotificationCenter.default
        for (name, up) in [(UIResponder.keyboardWillShowNotification, true),
                           (UIResponder.keyboardWillHideNotification, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setKeyboard(up) }
            }
        }
    }

    func isBarVisible(on tab: Int) -> Bool { !keyboardUp && !pushed.contains(tab) }

    func setPushed(_ isPushed: Bool, tab: Int) {
        guard pushed.contains(tab) != isPushed else { return }
        if isPushed { pushed.insert(tab) } else { pushed.remove(tab) }
    }

    func scrollToTop(_ tab: Int) { topTicks[tab, default: 0] += 1 }

    private func setKeyboard(_ up: Bool) {
        if keyboardUp != up { keyboardUp = up }
    }
}

// MARK: - Bar

struct HelmTabItem: Identifiable {
    let id: Int
    let title: String
    let symbol: String
    var badge = 0
}

/// Floating pill tab bar. The system TabView stays underneath and owns the
/// screens; this only draws the bar and changes the selection.
struct FloatingTabBar: View {
    let items: [HelmTabItem]
    @Binding var selection: Int
    let isVisible: Bool

    static let height: CGFloat = 60
    @Namespace private var space

    /// Distance from the bottom safe area. Phones with a home indicator already
    /// have 34pt of safe area, so the bar dips into it and sits just above the indicator.
    static func gap(safeBottom: CGFloat) -> CGFloat { safeBottom > 0 ? -10 : HelmSpace.md }

    var body: some View {
        // Taken out of the tree when hidden, so VoiceOver can't reach it either.
        ZStack {
            if isVisible {
                bar.transition(HelmMotion.reduced ? .opacity : .offset(y: Self.height + 60))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .animation(HelmMotion.reduced ? HelmMotion.standard : HelmMotion.smooth, value: isVisible)
    }

    private var bar: some View {
        HStack(spacing: 0) {
            ForEach(items) { tab($0) }
        }
        .padding(HelmSpace.xs)
        .frame(height: Self.height)
        .background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(HelmColor.bg.opacity(0.72)))
        }
        .overlay(Capsule(style: .continuous).strokeBorder(HelmColor.line, lineWidth: 1))
        // The labels stay one size, as in the system tab bar; long-press shows them large.
        .dynamicTypeSize(.large)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .padding(.horizontal, HelmSpace.md)
    }

    private func tab(_ item: HelmTabItem) -> some View {
        let selected = selection == item.id
        return Button {
            if selected {
                Haptics.tap()
                TabShell.shared.scrollToTop(item.id)
            } else {
                // RootView plays the haptic for every tab change.
                selection = item.id
            }
        } label: {
            VStack(spacing: HelmSpace.xxs) {
                Image(systemName: item.symbol)
                    .font(.system(size: 20, weight: .regular))
                    .frame(width: 24, height: 24)
                    .overlay(alignment: .topTrailing) { badge(item.badge) }
                Text(item.title)
                    .font(HelmFont.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(selected ? HelmColor.lime : HelmColor.textSecondary)
            .animation(HelmMotion.micro, value: selected)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if selected {
                    Capsule(style: .continuous)
                        .fill(HelmColor.raised)
                        .matchedGeometryEffect(id: "selection", in: space)
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.pressable)
        .helmAnimation(HelmMotion.smooth, value: selection)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.badge > 0 ? "\(item.badge) new" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("tab-\(item.title.lowercased())")
        .accessibilityShowsLargeContentViewer {
            Label(item.title, systemImage: item.symbol)
        }
    }

    @ViewBuilder private func badge(_ count: Int) -> some View {
        ZStack {
            if count > 0 {
                Text(count > 99 ? "99+" : "\(count)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(HelmColor.bg)
                    .padding(.horizontal, HelmSpace.xs)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(Capsule().fill(HelmColor.danger))
                    .fixedSize()
                    .transition(HelmMotion.pop)
            }
        }
        .animation(HelmMotion.reduced ? HelmMotion.micro : HelmMotion.snappy, value: count > 0)
        .alignmentGuide(.trailing) { $0[HorizontalAlignment.center] }
        .offset(y: -HelmSpace.xs)
    }
}

// MARK: - Root screens

extension View {
    /// Marks the first screen of a tab: leaves room for the floating bar, hides the
    /// bar while something is pushed, and scrolls to the top on a second tap.
    /// Apply it to the content inside the NavigationStack, after any other bottom inset.
    func helmTabRoot(_ tab: Int) -> some View { modifier(TabRootModifier(tab: tab)) }
}

private struct TabRootModifier: ViewModifier {
    let tab: Int
    private var shell: TabShell { .shared }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: shell.keyboardUp ? 0 : shell.inset)
                    .accessibilityHidden(true)
            }
            .background {
                NavigationProbe(tab: tab, tick: shell.topTicks[tab] ?? 0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
    }
}

/// Watches the navigation controller around a root screen. SwiftUI cannot report
/// pushes made by plain NavigationLinks, and `onDisappear` also fires on a tab switch.
private struct NavigationProbe: UIViewControllerRepresentable {
    let tab: Int
    let tick: Int

    func makeUIViewController(context: Context) -> ProbeController {
        ProbeController(tab: tab, tick: tick)
    }

    func updateUIViewController(_ controller: ProbeController, context: Context) {
        controller.update(tick: tick)
    }
}

private final class ProbeController: UIViewController {
    /// Not `tab`: UIViewController has one since iOS 18.
    private let tabID: Int
    private var tick: Int

    init(tab: Int, tick: Int) {
        self.tabID = tab
        self.tick = tick
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // During an edge swipe, wait until the finger lifts: the swipe may be cancelled.
        if let c = transitionCoordinator, c.isInteractive {
            c.notifyWhenInteractionChanges { [tabID] context in
                let cancelled = context.isCancelled
                MainActor.assumeIsolated {
                    if !cancelled { TabShell.shared.setPushed(false, tab: tabID) }
                }
            }
        } else {
            TabShell.shared.setPushed(false, tab: tabID)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // A tab switch leaves one controller on the stack; a push leaves two or more.
        let count = navigationController?.viewControllers.count ?? 1
        TabShell.shared.setPushed(count > 1, tab: tabID)
    }

    func update(tick: Int) {
        guard tick != self.tick else { return }
        self.tick = tick
        scrollToTop()
    }

    private func scrollToTop() {
        guard let nav = navigationController, let root = nav.topViewController?.view,
              let scroll = Self.mainScrollView(in: root) else { return }
        var top = scroll.adjustedContentInset.top
        // A collapsed large title adds its height back once the list passes the top.
        if nav.navigationBar.prefersLargeTitles, nav.topViewController?.navigationItem.largeTitleDisplayMode != .never,
           nav.navigationBar.bounds.height < 60, scroll.contentOffset.y > -top {
            top += 52
        }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -top), animated: !HelmMotion.reduced)
    }

    /// The first scroll view, breadth first, that fills most of the screen.
    private static func mainScrollView(in root: UIView) -> UIScrollView? {
        var queue = [root]
        while !queue.isEmpty {
            let v = queue.removeFirst()
            if let s = v as? UIScrollView, s.bounds.height > root.bounds.height / 2 { return s }
            queue.append(contentsOf: v.subviews)
        }
        return nil
    }
}
