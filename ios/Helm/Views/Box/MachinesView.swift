import SwiftUI

/// The Box tab: the box and the Windows PC behind one Box | PC switch.
/// They used to be separate tabs; with Mission added that made six, and iOS put
/// PC and Files under More, whose own navigation controller wrapped their
/// NavigationStacks and broke Back. Each machine keeps its own NavigationStack;
/// the switch only swaps which one is on screen.
struct MachinesView: View {
    @AppStorage("helm.machine") private var machine = "box"

    var body: some View {
        ZStack {
            if machine == "pc" {
                PCView().transition(.opacity)
            } else {
                BoxView().transition(.opacity)
            }
        }
        .animation(HelmMotion.standard, value: machine)
    }
}

/// The Box | PC switch. First item on both root screens, so it scrolls with them
/// and is not shown over pushed screens.
struct MachinePicker: View {
    @AppStorage("helm.machine") private var machine = "box"

    var body: some View {
        Picker("Machine", selection: Binding(get: { machine }, set: { new in
            guard new != machine else { return }
            Haptics.selection()
            machine = new
        })) {
            Label("Box", systemImage: "server.rack").tag("box")
            Label("PC", systemImage: "desktopcomputer").tag("pc")
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("Show the box or the PC")
    }
}
