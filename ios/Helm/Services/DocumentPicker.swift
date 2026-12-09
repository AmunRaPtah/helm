import ObjectiveC
import UIKit
import UniformTypeIdentifiers

/// The Files picker, presented straight from UIKit.
///
/// Helm used SwiftUI's `.fileImporter` in six places. Every tab of the TabView stays
/// alive once visited, and with several `.fileImporter`s alive in one hierarchy SwiftUI
/// silently stops presenting some of them: tapping "Files" did nothing. Presenting a
/// `UIDocumentPickerViewController` ourselves sidesteps that and any other SwiftUI
/// presentation (menus, sheets, dialogs) that happens to be on screen.
@MainActor
enum DocumentPicker {
    /// Picks files as copies. Each copy is moved into its own `tmp/in-<uuid>/` folder,
    /// the same shape as Photos and share-sheet temp files, so callers treat them as
    /// Helm-owned (`owned: true` / `ownedTemp: true`) and may delete the parent folder.
    /// Copies also mean iCloud files are downloaded before we see them and no security
    /// scope has to outlive the picker.
    static func pickFiles(types: [UTType] = [.item], multiple: Bool = true,
                          _ done: @escaping ([URL]) -> Void) {
        present(types: types, asCopy: true, multiple: multiple) { urls in
            let kept = urls.compactMap(isolate)
            let failed = urls.count - kept.count
            if failed > 0 {
                alert("Couldn't read \(failed == 1 ? "that file" : "\(failed) of those files")",
                      "Helm couldn't copy it out of the Files picker. Try again, or download it in the Files app first.")
            }
            if !kept.isEmpty { done(kept) }
        }
    }

    /// Picks folders in place (copying a whole folder tree up front would be slow and
    /// doubles the space). The URLs are security-scoped: not owned by Helm.
    static func pickFolders(_ done: @escaping ([URL]) -> Void) {
        present(types: [.folder], asCopy: false, multiple: true, done)
    }

    // MARK: Plumbing

    /// The picker holds its delegate weakly, so each picker keeps its own coordinator
    /// alive as an associated object: it lives exactly as long as that picker.
    private static var coordinatorKey: UInt8 = 0
    /// Set while a picker is being presented, so a double tap can't stack two.
    private static var presenting = false

    private static func present(types: [UTType], asCopy: Bool, multiple: Bool,
                                _ done: @escaping ([URL]) -> Void) {
        guard !presenting else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = multiple
        picker.shouldShowFileExtensions = true
        let c = Coordinator { urls in
            if !urls.isEmpty { done(urls) }
        }
        picker.delegate = c
        objc_setAssociatedObject(picker, &coordinatorKey, c, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        presenting = true
        // Leave the current run loop turn first: the tap usually comes from a Menu that
        // is still animating away, and UIKit drops a present() made mid-transition.
        Task { @MainActor in show(picker, attempt: 0) }
    }

    private static func show(_ picker: UIViewController, attempt: Int) {
        guard let top = topController() else { presenting = false; return }
        if let tc = top.transitionCoordinator, attempt < 5 {
            tc.animate(alongsideTransition: nil) { _ in
                Task { @MainActor in show(picker, attempt: attempt + 1) }
            }
            return
        }
        if top.isBeingDismissed || top.isBeingPresented, attempt < 5 {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                show(picker, attempt: attempt + 1)
            }
            return
        }
        // Cleared now, not in the completion: if UIKit refused the present, a flag left
        // set would block every later picker. Once it's up, the modal blocks taps anyway.
        presenting = false
        top.present(picker, animated: true)
    }

    private static func alert(_ title: String, _ message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400)) // let the picker finish dismissing
            topController()?.present(a, animated: true)
        }
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController else {
            return nil
        }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// Moves a picked copy into a folder of its own: tmp/in-<uuid>/<name>.
    private static func isolate(_ url: URL) -> URL? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("in-\(UUID().uuidString)", isDirectory: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.moveItem(at: url, to: dest)
            return dest
        } catch {
            // Can't move (another volume?): copy instead, then drop the picker's copy.
            guard (try? fm.copyItem(at: url, to: dest)) != nil else { return nil }
            try? fm.removeItem(at: url)
            return dest
        }
    }

    private final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: ([URL]) -> Void
        init(_ finish: @escaping ([URL]) -> Void) { self.finish = finish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish([])
        }
    }
}
