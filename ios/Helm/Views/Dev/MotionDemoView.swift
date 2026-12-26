import SwiftUI

/// Hidden page that demos every motion primitive (ios/DESIGN.md, "Motion").
/// Open it from Settings with a long press on the version number.
struct MotionDemoView: View {
    @State private var moved = false
    @State private var items = [1, 2]
    @State private var expanded = false
    @State private var badge = false
    @State private var segment = 0
    @State private var level = 0.3

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HelmSpace.section) {
                section("Pressable", "Scale 0.97, opacity 0.85, snappy spring back") {
                    Button {} label: {
                        Text("Press and hold me")
                            .font(HelmFont.headline)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(HelmColor.raised, in: RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous))
                    }
                    .buttonStyle(.pressable)
                }

                section("Springs", "Snappy, smooth, gentle") {
                    VStack(spacing: HelmSpace.md) {
                        track("snappy", HelmMotion.snappy)
                        track("smooth", HelmMotion.smooth)
                        track("gentle", HelmMotion.gentle)
                    }
                    button("Move") { moved.toggle() }
                }

                section("FadeSlideIn", "Opacity and 8pt up, smooth") {
                    VStack(spacing: HelmSpace.sm) {
                        ForEach(items, id: \.self) { i in
                            Text("Item \(i)")
                                .font(HelmFont.body)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(HelmColor.raised, in: RoundedRectangle(cornerRadius: HelmRadius.chip, style: .continuous))
                                .transition(HelmMotion.appear)
                        }
                    }
                    HStack {
                        button("Add") { withHelmAnimation { items.append((items.last ?? 0) + 1) } }
                        button("Remove") { withHelmAnimation { _ = items.popLast() } }
                    }
                }

                section("Collapse", "Height with a smooth spring, content fades") {
                    button(expanded ? "Collapse" : "Expand") { expanded.toggle() }
                    Collapse(isExpanded: expanded) {
                        Text("The height animates and the text fades. Everything below moves with it.")
                            .font(HelmFont.body)
                            .foregroundStyle(HelmColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, HelmSpace.sm)
                    }
                }

                section("Segmented, ring and bar", "Selection slides; values move with a smooth spring") {
                    HelmSegmented(options: [.init(value: 0, label: "List"), .init(value: 1, label: "Grid")],
                                  selection: $segment)
                    HStack(spacing: HelmSpace.lg) {
                        HelmRing(value: level)
                        HelmBar(value: level)
                    }
                    button("Change") { level = level > 0.5 ? 0.3 : 0.9 }
                }

                section("Notices", "Drop in from the top; swipe up or wait") {
                    HStack {
                        button("Success") { HelmToast.success("Copied") }
                        button("Error") { HelmToast.error("Could not reach the server") }
                        button("Info") { HelmToast.info("An agent finished") }
                    }
                }

                section("Shimmer", "Only while something loads") {
                    SkeletonRow()
                }

                section("Live pulse and pop", "The one animation that loops") {
                    HStack(spacing: HelmSpace.xl) {
                        PulseDot(size: 10)
                        ZStack {
                            if badge {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(HelmColor.success)
                                    .transition(HelmMotion.pop)
                            }
                        }
                        .frame(width: 32, height: 32)
                        button("Pop") { withHelmAnimation(HelmMotion.snappy) { badge.toggle() } }
                    }
                }

                section("Haptics", "Needs a real phone") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: HelmSpace.sm)], spacing: HelmSpace.sm) {
                        button("Light", haptic: false) { Haptics.tap() }
                        button("Medium", haptic: false) { Haptics.send() }
                        button("Success", haptic: false) { Haptics.success() }
                        button("Warning", haptic: false) { Haptics.warning() }
                        button("Selection", haptic: false) { Haptics.selection() }
                    }
                }
            }
            .padding(HelmSpace.lg)
        }
        .helmScreen()
        .navigationTitle("Motion")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section<C: View>(_ title: String, _ note: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: HelmSpace.md) {
            VStack(alignment: .leading, spacing: HelmSpace.xxs) {
                Text(title).font(HelmFont.headline).foregroundStyle(HelmColor.textPrimary)
                Text(note).font(HelmFont.caption).foregroundStyle(HelmColor.muted)
            }
            content()
        }
        .padding(HelmSpace.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .helmCard()
        .fadeSlideIn()
    }

    private func track(_ name: String, _ animation: Animation) -> some View {
        HStack {
            Text(name).font(HelmFont.caption).foregroundStyle(HelmColor.muted).frame(width: 64, alignment: .leading)
            ZStack(alignment: moved ? .trailing : .leading) {
                Capsule().fill(HelmColor.fill)
                Circle().fill(HelmColor.textPrimary).padding(HelmSpace.xxs)
            }
            .frame(height: 24)
            .helmAnimation(animation, value: moved)
        }
    }

    private func button(_ title: String, haptic: Bool = true, action: @escaping () -> Void) -> some View {
        Button(title) {
            if haptic { Haptics.tap() }
            action()
        }
        .buttonStyle(HelmSecondaryButtonStyle())
    }
}
