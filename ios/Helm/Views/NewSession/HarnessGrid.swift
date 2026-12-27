import SwiftUI

struct HarnessGrid: View {
    let harnesses: [Harness]
    @Binding var selection: String

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        if harnesses.isEmpty {
            HStack {
                ProgressView()
                Text("Loading agents\u{2026}").foregroundStyle(HelmColor.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
        } else {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(harnesses) { h in
                    Button {
                        Haptics.selection()
                        selection = h.id
                    } label: {
                        HarnessCard(harness: h, isSelected: h.id == selection)
                    }
                    .buttonStyle(.pressable)
                    .disabled(!h.available)
                    .accessibilityAddTraits(h.id == selection ? .isSelected : [])
                    .accessibilityHint(h.available ? "" : (h.note ?? "Unavailable"))
                    .accessibilityIdentifier("harness-\(h.id)")
                }
            }
        }
    }
}

struct HarnessCard: View {
    let harness: Harness
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HStack {
                HarnessBadge(harness: harness.id, size: 30)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(HelmColor.lime)
                }
            }
            Text(harness.name)
                .font(HelmFont.headline)
                .foregroundStyle(HelmColor.textPrimary)
                .lineLimit(1)
            if !harness.available {
                Text(harness.note ?? "Unavailable")
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(HelmSpace.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous)
                .fill(isSelected ? HelmColor.raised : HelmColor.fill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous)
                .strokeBorder(isSelected ? HelmColor.lime : HelmColor.line, lineWidth: 1)
        )
        .opacity(harness.available ? 1 : 0.45)
        .contentShape(Rectangle())
    }
}
