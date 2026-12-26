import SwiftUI

/// The Box tab: the box and the Windows PC behind one Box | PC switch.
/// They used to be separate tabs; with Mission added that made six, and iOS put
/// PC and Files under More, whose own navigation controller wrapped their
/// NavigationStacks and broke Back. Each machine keeps its own NavigationStack;
/// the switch only swaps which one is on screen.
struct MachinesView: View {
    @AppStorage("helm.machine") private var machine = "box"

    var body: some View {
        VStack(spacing: 0) {
            Picker("Machine", selection: $machine.animation(HelmMotion.animation())) {
                Label("Box", systemImage: "server.rack").tag("box")
                Label("PC", systemImage: "desktopcomputer").tag("pc")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, HelmSpace.lg)
            .padding(.vertical, HelmSpace.sm)
            .background { HelmChrome() }
            .accessibilityLabel("Show the box or the PC")
            ZStack {
                if machine == "pc" {
                    PCView().transition(.opacity)
                } else {
                    BoxView().transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
