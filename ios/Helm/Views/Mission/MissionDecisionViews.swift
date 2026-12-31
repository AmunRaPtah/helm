import SwiftUI

// Decisions: what a session recorded as waiting on the user, and the sheet that answers one.

extension AttentionItem {
    /// The track or work list that asked. The box puts it in front of the title.
    var decisionLabel: String {
        if let r = title.range(of: ": "), r.lowerBound > title.startIndex { return String(title[..<r.lowerBound]) }
        if let l = list { return MissionStyle.sentence(l) }
        return "Decision"
    }

    /// The ask itself.
    var question: String {
        if let b = body { return b }
        if let r = title.range(of: ": ") { return String(title[r.upperBound...]) }
        return title
    }
}

struct MissionDecisionsSection: View {
    let items: [AttentionItem]
    @State private var expanded = false

    private var limit: Int { 3 }
    private var folds: Bool { items.count > limit + 1 }

    var body: some View {
        if !items.isEmpty {
            Section {
                ForEach(expanded || !folds ? items : Array(items.prefix(limit))) { DecisionRow(item: $0).helmRow() }
                if folds {
                    MissionMoreRow(count: items.count, expanded: $expanded)
                        .accessibilityIdentifier("mission-decisions-more")
                        .helmRow()
                }
            } header: {
                HelmSectionHeader(title: "Decisions", trailing: "\(items.count)")
            }
        }
    }
}

/// A question waiting on the user: who asked, what, and how long ago. Tap to answer.
private struct DecisionRow: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    let item: AttentionItem

    var body: some View {
        Button {
            Haptics.tap()
            nav.detail = item
        } label: {
            HStack(alignment: .top, spacing: HelmSpace.md) {
                HelmIconTile(systemImage: item.icon)
                VStack(alignment: .leading, spacing: HelmSpace.xs) {
                    Text(item.decisionLabel)
                        .font(HelmFont.caption)
                        .foregroundStyle(HelmColor.textSecondary)
                        .lineLimit(1)
                    Text(item.question)
                        .font(HelmFont.body)
                        .foregroundStyle(HelmColor.textPrimary)
                        .lineLimit(3)
                    HStack(spacing: HelmSpace.sm) {
                        if let a = item.asked, a > 0 { Text("Asked \(MissionStyle.ago(a))") }
                        Spacer(minLength: HelmSpace.sm)
                        Text("Answer")
                            .font(HelmFont.subhead)
                            .foregroundStyle(HelmColor.lime)
                    }
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.muted)
                    .lineLimit(1)
                }
                .multilineTextAlignment(.leading)
            }
            .padding(.vertical, HelmSpace.xs)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("decision-\(item.id)")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button { notNow() } label: { Label("Not now", systemImage: "moon.zzz") }
                .tint(HelmColor.raised)
            Button { dismiss() } label: { Label("Dismiss", systemImage: "xmark") }
                .tint(HelmColor.raised)
        }
        .contextMenu {
            Button {
                Haptics.tap()
                nav.detail = item
            } label: {
                Label("Answer", systemImage: "arrowshape.turn.up.left")
            }
            Button { notNow() } label: { Label("Not now", systemImage: "moon.zzz") }
            Button { dismiss() } label: { Label("Dismiss", systemImage: "xmark.circle") }
            Button { MissionNav.copy(item.question) } label: { Label("Copy question", systemImage: "doc.on.doc") }
        }
    }

    private func notNow() {
        let api = store.api
        Task { await MissionStore.shared.snooze(item, days: 7, api: api) }
    }

    private func dismiss() {
        let api = store.api
        Task { await MissionStore.shared.dismiss(item, api: api) }
    }
}

/// A decision in full, with the ways to answer it: Yes, No, or in your own words.
struct DecisionSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    let item: AttentionItem
    @State private var text = ""

    private var mission: MissionStore { .shared }
    private var answer: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var track: MissionTrack? { item.track.flatMap { mission.data?.track($0) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: HelmSpace.section) {
                    header
                    if let c = item.context {
                        VStack(alignment: .leading, spacing: HelmSpace.xs) {
                            HelmSectionHeader(title: "What this is for")
                            Text(c)
                                .font(HelmFont.body)
                                .foregroundStyle(HelmColor.prose)
                                .textSelection(.enabled)
                        }
                    }
                    replies
                    if let t = track {
                        Button { nav.leaveDetail { nav.push(.project(t.id)) } } label: {
                            Label("Open \(t.name)", systemImage: "flask").lineLimit(1).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(HelmSecondaryButtonStyle())
                    }
                }
                .padding(.horizontal, HelmSpace.lg)
                .padding(.bottom, HelmSpace.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .helmScreen()
            .navigationTitle("Decision")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { nav.detail = nil }
                        .accessibilityIdentifier("attention-close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Dismiss") { act { await mission.dismiss(item, api: $0) } }
                        .accessibilityIdentifier("decision-dismiss")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            Text(item.decisionLabel)
                .font(HelmFont.subhead)
                .foregroundStyle(HelmColor.textSecondary)
            Text(item.question)
                .font(HelmFont.headline)
                .foregroundStyle(HelmColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: HelmSpace.xs) {
                if let a = item.asked, a > 0 {
                    HelmTag(text: "Asked \(MissionStyle.ago(a))", systemImage: "clock")
                }
                if let d = item.due {
                    HelmTag(text: "Due \(MissionDate.label(d))", systemImage: "calendar",
                            tint: MissionStyle.dueTint(MissionDate.daysFromToday(d)))
                }
            }
        }
    }

    private var replies: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            HelmSectionHeader(title: "Your answer")
            HStack(spacing: HelmSpace.sm) {
                quick("Yes")
                quick("No")
            }
            TextField("Or say it in your own words", text: $text, axis: .vertical)
                .lineLimit(2...6)
                .font(HelmFont.body)
                .foregroundStyle(HelmColor.textPrimary)
                .tint(HelmColor.lime)
                .padding(.horizontal, HelmSpace.lg)
                .padding(.vertical, HelmSpace.md)
                .frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous).fill(HelmColor.surface))
                .overlay(RoundedRectangle(cornerRadius: HelmRadius.card, style: .continuous)
                    .strokeBorder(HelmColor.line, lineWidth: 1))
                .accessibilityIdentifier("decision-text")
            Text("An agent records your answer and carries on from there.")
                .font(HelmFont.caption)
                .foregroundStyle(HelmColor.muted)
        }
    }

    private func quick(_ reply: String) -> some View {
        Button { send(reply) } label: { Text(reply).frame(maxWidth: .infinity) }
            .buttonStyle(HelmSecondaryButtonStyle())
            .accessibilityIdentifier("decision-\(reply.lowercased())")
    }

    private var actions: some View {
        HStack(spacing: HelmSpace.sm) {
            Button { act { await mission.snooze(item, days: 7, api: $0) } } label: {
                Text("Not now")
                    .font(HelmFont.subhead)
                    .foregroundStyle(HelmColor.textPrimary)
                    .padding(.horizontal, HelmSpace.lg)
                    .frame(minHeight: 48)
                    .background(HelmColor.raised, in: Capsule())
            }
            .buttonStyle(.pressable)
            .accessibilityHint("Asks again in a week")
            .accessibilityIdentifier("decision-later")
            Button { send(answer) } label: {
                Label("Send answer", systemImage: "arrow.up")
            }
            .buttonStyle(HelmPrimaryButtonStyle())
            .disabled(answer.isEmpty)
            .accessibilityIdentifier("decision-send")
        }
        .padding(.horizontal, HelmSpace.lg)
        .padding(.vertical, HelmSpace.sm)
        .background(HelmColor.bg)
    }

    private func send(_ reply: String) {
        guard !reply.isEmpty else { return }
        Haptics.send()
        act { await mission.answer(item, text: reply, api: $0) }
    }

    private func act(_ change: @escaping @MainActor (APIClient) async -> Void) {
        let api = store.api
        nav.detail = nil
        Task { await change(api) }
    }
}
