import SwiftUI

/// The Files tab: box folders on one side, Helm's folder on the phone on the other,
/// and the transfer list between them.
struct FilesHomeView: View {
    @State private var transfers = Transfers.shared
    @AppStorage("helm.uploadDir") private var uploadDir = "/root/uploads"

    var body: some View {
        NavigationStack {
            List {
                Section {
                    place("Home", "/root", "house")
                    place("Projects", "/root/projects", "hammer")
                    place("Drop", "/root/drop", "paperplane")
                    place("Uploads", uploadDir, "tray.and.arrow.down")
                    place("Everything", "/", "externaldrive")
                } header: {
                    HelmSectionHeader(title: "Box")
                }
                .helmRow()
                Section {
                    NavigationLink { PhoneFilesView().helmPushed() } label: {
                        HelmNavRow(title: "On this iPhone", subtitle: "On My iPhone \u{203A} Helm",
                                   systemImage: "iphone", chevron: false)
                    }
                } header: {
                    HelmSectionHeader(title: "Phone")
                }
                .helmRow()
                Section {
                    NavigationLink { TransfersView(pushed: true).helmPushed() } label: { transfersRow }
                        .accessibilityIdentifier("files-home-transfers")
                } header: {
                    HelmSectionHeader(title: "Activity")
                } footer: {
                    Text("Open a box folder and use + to upload files or whole folders into it. Swipe right on anything to download it; folders come down with all their subfolders.")
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.muted)
                }
                .helmRow()
            }
            .helmScreen()
            .tint(HelmColor.textPrimary)
            .navigationTitle("Files")
            .navigationBarTitleDisplayMode(.large)
            .helmTabRoot(HelmTab.files)
        }
    }

    private func place(_ title: String, _ path: String, _ icon: String) -> some View {
        NavigationLink { FileBrowserView(path: path).helmPushed() } label: {
            HelmNavRow(title: title, subtitle: path, systemImage: icon, chevron: false)
        }
    }

    private var transfersRow: some View {
        HelmNavRow(title: "Transfers", systemImage: "arrow.up.arrow.down", chevron: false) {
            if transfers.activeCount > 0 {
                HStack(spacing: HelmSpace.xs) {
                    PulseDot()
                    Text("\(transfers.activeCount) active")
                        .font(HelmFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(HelmColor.textSecondary)
                }
            }
        }
    }
}
