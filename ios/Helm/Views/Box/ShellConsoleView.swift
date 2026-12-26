import SwiftUI

/// Arbitrary `bash -lc` on the box, or PowerShell on the Windows PC (pc: true).
/// Output bounded server-side (~20 KB).
struct ShellConsoleView: View {
    @Environment(AppStore.self) private var store

    private let pc: Bool
    @State private var cmd = ""
    @State private var cwd: String

    init(pc: Bool = false, home: String? = nil) {
        self.pc = pc
        _cwd = State(initialValue: home ?? (pc ? PCPath.defaultHome : "/root"))
    }
    @State private var output = ""
    @State private var follower = BottomFollower()
    @State private var exitCode: Int?
    @State private var running = false

    var body: some View {
        VStack(spacing: 0) {
            terminal
                .padding(.horizontal, HelmSpace.sm)
                .padding(.top, HelmSpace.sm)
            if let exitCode {
                exitRow(exitCode)
                    .transition(.opacity)
            }
            inputBar
        }
        .background(HelmBackground())
        .helmAnimation(HelmMotion.snappy, value: exitCode)
        .navigationTitle(pc ? "PowerShell" : "Shell")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var terminal: some View {
        ScrollViewReader { proxy in
            GeometryReader { outer in
                ScrollView {
                    VStack(spacing: 0) {
                        Text(output.isEmpty ? "Run a command to see output here." : output)
                            .font(HelmFont.mono(.caption))
                            .foregroundStyle(output.isEmpty ? HelmColor.muted : HelmColor.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(HelmSpace.md)
                        BottomFollowSentinel()
                            .id("bottom")
                    }
                    .coordinateSpace(name: bottomFollowContent)
                }
                .coordinateSpace(name: bottomFollowViewport)
                .onPreferenceChange(BottomFollowKey.self) { m in
                    follower.update(m, viewport: outer.size.height)
                }
                .onChange(of: output) { _, _ in
                    // Only follow new output if the user is at the bottom.
                    guard follower.following else { return }
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous)
                .fill(HelmColor.well)
        )
        .overlay(
            RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous)
                .strokeBorder(HelmColor.line, lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if running {
                ThinkingIndicator(label: nil)
                    .padding(HelmSpace.sm)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous))
    }

    private func exitRow(_ code: Int) -> some View {
        HStack(spacing: HelmSpace.xs) {
            Image(systemName: code == 0 ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(code == 0 ? HelmColor.success : HelmColor.danger)
            Text(code == 0 ? "Finished, exit 0" : "Failed, exit \(code)")
                .font(HelmFont.caption)
                .monospacedDigit()
                .foregroundStyle(code == 0 ? HelmColor.textSecondary : HelmColor.danger)
            Spacer()
        }
        .padding(.horizontal, HelmSpace.lg)
        .padding(.vertical, HelmSpace.sm)
        .accessibilityElement(children: .combine)
    }

    private var inputBar: some View {
        VStack(spacing: HelmSpace.sm) {
            HStack(spacing: HelmSpace.xs) {
                Image(systemName: "folder")
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
                    .accessibilityHidden(true)
                TextField("Folder", text: $cwd)
                    .font(HelmFont.mono(.caption))
                    .foregroundStyle(HelmColor.textSecondary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Working folder")
            }
            .padding(.horizontal, HelmSpace.md)
            .helmCard(radius: HelmRadius.chip, fill: HelmColor.raised)
            HStack(alignment: .bottom, spacing: HelmSpace.sm) {
                HStack(alignment: .firstTextBaseline, spacing: HelmSpace.xs) {
                    Text(pc ? "PS>" : "$")
                        .font(HelmFont.mono(.body, weight: .bold))
                        .foregroundStyle(HelmColor.muted)
                        .accessibilityHidden(true)
                    TextField("Command", text: $cmd, axis: .vertical)
                        .font(HelmFont.mono(.body))
                        .foregroundStyle(HelmColor.textPrimary)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("shell-command")
                }
                .padding(.horizontal, HelmSpace.md)
                .padding(.vertical, HelmSpace.sm)
                .frame(minHeight: 44)
                .helmCard(radius: HelmRadius.chip, fill: HelmColor.raised)
                Button { run() } label: {
                    Group {
                        if running {
                            ProgressView().tint(HelmColor.textSecondary)
                        } else {
                            Image(systemName: "play.fill")
                        }
                    }
                    .frame(width: 20, height: 20)
                }
                .buttonStyle(HelmPrimaryButtonStyle(fullWidth: false))
                .disabled(cmd.isEmpty || running)
                .accessibilityLabel(running ? "Running" : "Run command")
                .accessibilityIdentifier("shell-run")
            }
        }
        .padding(HelmSpace.sm)
        .background(HelmColor.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(HelmColor.line).frame(height: 1)
        }
    }

    private func run() {
        let c = cmd
        running = true
        follower.following = true  // a new command's output starts at its end
        exitCode = nil
        Haptics.tap()
        Task {
            defer { running = false }
            do {
                let r: ShellResult
                if pc {
                    r = try await store.api.pcShell(c, cwd: cwd, timeout: 120)
                } else {
                    r = try await store.api.boxShell(c, cwd: cwd, timeout: 120)
                }
                output = r.output.isEmpty ? "(no output)" : r.output
                exitCode = r.exit
            } catch {
                output = APIClient.describe(error)
                exitCode = -1
            }
        }
    }
}
