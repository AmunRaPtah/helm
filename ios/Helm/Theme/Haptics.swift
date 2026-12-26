import UIKit

/// One place for touch feedback, so the same action always feels the same.
@MainActor
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let hard = UIImpactFeedbackGenerator(style: .rigid)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let notice = UINotificationFeedbackGenerator()
    private static let picker = UISelectionFeedbackGenerator()

    /// A tap that changes state.
    static func tap() { light.impactOccurred() }
    /// Sending a message, stopping a run.
    static func send() { medium.impactOccurred() }
    /// Stopping something short, a control snapping into place.
    static func rigid() { hard.impactOccurred() }
    /// Work finished, something was copied.
    static func success() { notice.notificationOccurred(.success) }
    /// A turn that ended in an error.
    static func error() { notice.notificationOccurred(.error) }
    /// Something didn't go through, and before a destructive confirmation.
    static func warning() { notice.notificationOccurred(.warning) }
    /// Segmented controls, swipe thresholds.
    static func selection() { picker.selectionChanged() }
}
