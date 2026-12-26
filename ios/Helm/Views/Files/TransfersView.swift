import QuickLook
import SwiftUI

/// Every upload and download this launch: progress, cancel, and where it ended up.
struct TransfersView: View {
    /// Pushed from the Files tab, where the back button already closes it.
    var pushed = false

    @State private var transfers = Transfers.shared
    @State private var previewURL: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if transfers.items.isEmpty {
                HelmEmptyState(title: "No transfers yet",
                               message: "Upload from a box folder's + menu, or swipe right on a file or folder to download it.",
                               systemImage: "arrow.up.arrow.down")
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(transfers.items) { t in
                row(t).helmRow()
            }
        }
        .helmScreen()
        .helmAnimation(HelmMotion.snappy, value: transfers.items.map(\.id))
        .tint(HelmColor.textPrimary)
        .navigationTitle("Transfers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: pushed ? .topBarTrailing : .topBarLeading) { clearButton }
            if !pushed {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(HelmColor.textPrimary)
                }
            }
        }
        .quickLookPreview($previewURL)
    }

    private var clearButton: some View {
        Button("Clear") {
            Haptics.tap()
            transfers.clearFinished()
        }
        .disabled(!transfers.items.contains { !$0.isRunning })
        .accessibilityIdentifier("transfers-clear")
    }

    private func row(_ t: Transfer) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            TransferRow(transfer: t, onPreview: { previewURL = $0 })
            if t.isRunning, t.isFolder, !t.current.isEmpty {
                Text(t.current)
                    .font(HelmFont.mono(.caption2))
                    .foregroundStyle(HelmColor.muted)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            if !t.failures.isEmpty { failures(t) }
        }
        .contextMenu {
            if let p = t.remotePath {
                Button {
                    UIPasteboard.general.string = p
                    HelmToast.success("Path copied")
                } label: { Label(t.pc ? "Copy PC path" : "Copy box path", systemImage: "doc.on.doc") }
            }
            if let url = t.localURL, !t.isRunning {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
    }

    private func failures(_ t: Transfer) -> some View {
        DisclosureGroup("\(t.failures.count) failed") {
            ForEach(t.failures, id: \.self) {
                Text($0).font(HelmFont.mono(.caption2)).foregroundStyle(HelmColor.danger)
            }
        }
        .font(HelmFont.caption)
        .monospacedDigit()
        .foregroundStyle(HelmColor.danger)
        .tint(HelmColor.danger)
    }
}
