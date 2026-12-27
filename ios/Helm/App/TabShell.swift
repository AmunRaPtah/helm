import Observation
import SwiftUI
import UIKit

/// State shared between the tab bar and the screens: whether the keyboard is up,
/// and when a root screen should scroll to the top.
@MainActor @Observable
final class TabShell {
    static let shared = TabShell()

    private(set) var keyboardUp = false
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

    func scrollToTop(_ tab: Int) { topTicks[tab, default: 0] += 1 }

    private func setKeyboard(_ up: Bool) {
        if keyboardUp != up { keyboardUp = up }
    }
}

// MARK: - Screens

extension View {
    /// Marks the first screen of a tab: scrolls it to the top when the selected tab
    /// is tapped again. Apply it to the content inside the NavigationStack.
    func helmTabRoot(_ tab: Int) -> some View {
        background {
            ScrollProbe(tick: TabShell.shared.topTicks[tab] ?? 0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    /// Every screen pushed on top of a tab's first screen: the tab bar goes away,
    /// and comes back with the root. Apply it where the screen is pushed.
    func helmPushed() -> some View { toolbar(.hidden, for: .tabBar) }

    /// The view a pushed screen grows out of (iOS 18 and later).
    @ViewBuilder func helmZoomSource(_ id: String, in space: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let space {
            matchedTransitionSource(id: id, in: space)
        } else {
            self
        }
    }

    /// Grows the pushed screen out of its `helmZoomSource`. The standard push on
    /// iOS 17 and with Reduce Motion.
    @ViewBuilder func helmZoomDestination(_ id: String, in space: Namespace.ID) -> some View {
        if #available(iOS 18.0, *), !HelmMotion.reduced {
            navigationTransition(.zoom(sourceID: id, in: space))
        } else {
            self
        }
    }
}

/// Scrolls the list of a root screen to the very top. A ScrollViewReader can only
/// aim at a row, which leaves the large title collapsed.
/// Also tells the navigation bar which list to follow. With a search field SwiftUI
/// often misses that at launch, and the large title then stays on top of the rows.
private struct ScrollProbe: UIViewControllerRepresentable {
    let tick: Int

    func makeUIViewController(context: Context) -> ProbeController { ProbeController(tick: tick) }

    func updateUIViewController(_ controller: ProbeController, context: Context) {
        controller.update(tick: tick)
    }
}

private final class ProbeController: UIViewController {
    private var tick: Int
    private var linking: Task<Void, Never>?

    init(tick: Int) {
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

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        linking?.cancel()
        // The list can arrive, or SwiftUI can clear the link, a little later.
        linking = Task { @MainActor [weak self] in
            for _ in 0..<20 {
                guard let self, !Task.isCancelled else { return }
                self.linkBar()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        linking?.cancel()
    }

    private func linkBar() {
        guard let root = navigationController?.viewControllers.first, view.isDescendant(of: root.view),
              let scroll = Self.mainScrollView(in: root.view), root.contentScrollView(for: .top) !== scroll
        else { return }
        root.setContentScrollView(scroll, for: .top)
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
