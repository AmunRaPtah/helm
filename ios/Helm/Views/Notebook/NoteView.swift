import SwiftUI
import UIKit

/// One note. Opens for reading, where checkboxes can be ticked; Edit shows the Markdown.
/// Saves by itself.
struct NoteView: View {
    @Environment(AppStore.self) private var store
    @Environment(MissionNav.self) private var nav
    @State private var notebook = NotebookStore.shared
    @State private var editor = NoteEditorController()
    @State private var editing: Bool
    @State private var error: String?
    @State private var pending: HelmConfirm?
    let target: NoteTarget

    init(target: NoteTarget) {
        self.target = target
        _editing = State(initialValue: target.isNew)
    }

    private var id: String { target.id }
    private var text: NoteDraft? { notebook.texts[id] }

    var body: some View {
        VStack(spacing: 0) {
            if let theirs = notebook.conflicts[id] { ConflictCard(theirs: theirs).padding(HelmSpace.lg) }
            else if let p = notebook.problems[id], p.refused {
                HelmErrorCard(message: "Not saved to the box: \(p.message)", retry: { await notebook.retry(id, store.api) })
                    .padding(HelmSpace.lg)
            }
            if let t = text {
                if editing { edit(t) } else { read(t) }
            } else if let error {
                HelmLoadFailed(message: error, retry: { await refresh() }).frame(maxHeight: .infinity)
            } else {
                VStack { ForEach(0..<5, id: \.self) { _ in SkeletonRow() } }.padding(HelmSpace.lg)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .helmScreen()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(status.text)
                    .font(HelmFont.caption)
                    .foregroundStyle(status.bad ? HelmColor.warning : HelmColor.muted)
                    .accessibilityIdentifier("note-status")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let t = text {
                    menu(t)
                    Button(editing ? "Done" : "Edit") {
                        editing.toggle()
                        if !editing { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                    }
                    .accessibilityIdentifier("note-mode")
                }
            }
        }
        .task {
            notebook.open(target)
            if !target.isNew || text?.rev != nil { await refresh() }
        }
        .helmConfirm($pending)
        .onDisappear { notebook.close(id, store.api) }
    }

    private func refresh() async {
        do {
            try await notebook.refresh(id, store.api)
            error = nil
        } catch is CancellationError {
        } catch { self.error = APIClient.describe(error) }
    }

    private var status: (text: String, bad: Bool) {
        if notebook.conflicts[id] != nil { return ("Changed in two places", true) }
        if notebook.problems[id] != nil { return ("On this iPhone, not sent yet", true) }
        if notebook.drafts[id] != nil || notebook.sending.contains(id) { return ("Saving\u{2026}", false) }
        guard let t = text, t.rev != nil else { return ("", false) }
        return (notebook.notes[id].map { "Edited \(MissionStyle.ago($0.updated))" } ?? "Saved", false)
    }

    // MARK: Reading

    private func read(_ t: NoteDraft) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HelmSpace.md) {
                if !t.title.isEmpty {
                    Text(t.title).font(HelmFont.title).foregroundStyle(HelmColor.textPrimary)
                }
                ForEach(NoteFormat.pieces(t.body)) { piece in
                    switch piece {
                    case .text(_, let s): MarkdownView(text: s)
                    case .check(let line, let depth, let done, let s): check(line, depth, done, s)
                    }
                }
                if t.isBlank { Text("Empty note").font(HelmFont.body).foregroundStyle(HelmColor.muted) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(HelmSpace.lg)
            .padding(.bottom, HelmSpace.xxl)
        }
    }

    private func check(_ line: Int, _ depth: Int, _ done: Bool, _ s: String) -> some View {
        Button {
            guard let body = text?.body else { return }
            Haptics.selection()
            notebook.edit(id, body: NoteFormat.tick(body, line: line), store.api)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: HelmSpace.md) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(done ? HelmColor.lime : HelmColor.textSecondary)
                StyledInlineText(source: s)
                    .font(HelmFont.body)
                    .foregroundStyle(done ? HelmColor.muted : HelmColor.prose)
                    .strikethrough(done, color: HelmColor.muted)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * HelmSpace.xl)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : "Not done")
        .accessibilityIdentifier("note-check-\(line)")
    }

    // MARK: Editing

    private func edit(_ t: NoteDraft) -> some View {
        VStack(spacing: 0) {
            TextField("Title", text: Binding(get: { text?.title ?? "" }, set: { new in
                if new != text?.title { notebook.edit(id, title: new, store.api) }
            }))
            .font(HelmFont.title)
            .foregroundStyle(HelmColor.textPrimary)
            .submitLabel(.next)
            .onSubmit { editor.focus() }
            .padding(.horizontal, HelmSpace.lg)
            .padding(.top, HelmSpace.sm)
            .accessibilityIdentifier("note-title")
            if t.title.unicodeScalars.count > NoteDraft.maxTitle {
                Text("The box keeps the first \(NoteDraft.maxTitle) characters of a title. Move the rest into the note.")
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, HelmSpace.lg)
                    .padding(.top, HelmSpace.xs)
            }
            NoteTextView(text: t.body, controller: editor, autofocus: target.isNew) { body in
                if body != text?.body { notebook.edit(id, body: body, store.api) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { tools }
    }

    private var tools: some View {
        HStack(spacing: 0) {
            tool("Checklist", "checklist") { editor.toggle(.check) }
            tool("Bullet list", "list.bullet") { editor.toggle(.bullet) }
            tool("Heading", "textformat.size") { editor.toggle(.heading) }
            tool("Bold", "bold") { editor.bold() }
            tool("Indent less", "decrease.indent") { editor.indent(false) }
            tool("Indent more", "increase.indent") { editor.indent(true) }
        }
        .padding(.horizontal, HelmSpace.sm)
        .background(HelmColor.surface)
        .overlay(alignment: .top) { Rectangle().fill(HelmColor.line).frame(height: 1) }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // six buttons share one row
    }

    private func tool(_ label: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(HelmColor.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(label)
    }

    // MARK: Options

    private func leave() {
        if nav.path.last == .note(target) { nav.path.removeLast() }
    }

    private func menu(_ t: NoteDraft) -> some View {
        Menu {
            Button { Task { await notebook.pin(id, !t.pinned, store.api) } } label: {
                Label(t.pinned ? "Unpin" : "Pin", systemImage: t.pinned ? "pin.slash" : "pin")
            }
            NoteMoveMenu(id: id, book: t.book, section: t.section)
            ShareLink(item: t.title.isEmpty ? t.body : "\(t.title)\n\n\(t.body)")
            Button(role: .destructive) {
                Task {
                    if let ask = await notebook.deleteOrAsk(id, store.api, then: leave) { pending = ask }
                }
            } label: { Label("Delete", systemImage: "trash") }
        } label: { Image(systemName: "ellipsis.circle") }
            .accessibilityLabel("Note options")
    }
}

/// The same note was changed here and somewhere else.
private struct ConflictCard: View {
    @Environment(AppStore.self) private var store
    let theirs: NoteFull

    var body: some View {
        VStack(alignment: .leading, spacing: HelmSpace.sm) {
            Label(theirs.deleted == nil ? "Also changed on another device" : "Deleted on another device",
                  systemImage: "exclamationmark.triangle")
                .font(HelmFont.subhead.weight(.semibold))
                .foregroundStyle(HelmColor.warning)
            if theirs.deleted == nil {
                Text(theirs.body.isEmpty ? "The other version is empty." : theirs.body)
                    .font(HelmFont.caption)
                    .foregroundStyle(HelmColor.textSecondary)
                    .lineLimit(4)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: HelmSpace.lg) { choices }
                VStack(alignment: .leading, spacing: 0) { choices }
            }
            .font(HelmFont.subhead)
            .foregroundStyle(HelmColor.lime)
        }
        .missionCard()
    }

    @ViewBuilder private var choices: some View {
        Button { Task { await NotebookStore.shared.keepMine(theirs.id, store.api) } } label: { choice("Keep mine") }
        if theirs.deleted == nil {
            Button { NotebookStore.shared.useOther(theirs.id) } label: { choice("Use the other") }
            Button { NotebookStore.shared.keepBoth(theirs.id, store.api) } label: { choice("Keep both") }
        }
    }

    private func choice(_ label: String) -> some View {
        Text(label).lineLimit(1).fixedSize().frame(minHeight: 44).contentShape(Rectangle())
    }
}

// MARK: - Text view

/// Lets the toolbar act on the text view's cursor and selection, which SwiftUI's
/// TextEditor only offers from iOS 18.
@MainActor
final class NoteEditorController {
    fileprivate weak var view: UITextView?

    func focus() { view?.becomeFirstResponder() }
    func toggle(_ k: NoteFormat.Kind) { run { NoteFormat.toggle(k, in: $0, selection: $1) } }
    func indent(_ deeper: Bool) { run { NoteFormat.indent(deeper, in: $0, selection: $1) } }
    func bold() { run { NoteFormat.bold(in: $0, selection: $1) } }

    private func run(_ make: (String, NSRange) -> NoteFormat.Change) {
        guard let view else { return }
        if view.markedTextRange != nil { view.unmarkText() }   // finish the word being composed
        apply(make(view.text, view.selectedRange))
    }

    fileprivate func apply(_ c: NoteFormat.Change) {
        guard let view, let a = view.position(from: view.beginningOfDocument, offset: c.range.location),
              let b = view.position(from: a, offset: c.range.length), let r = view.textRange(from: a, to: b) else { return }
        view.replace(r, withText: c.text)   // keeps shake-to-undo working
        view.selectedRange = c.selection
        view.delegate?.textViewDidChange?(view)
    }
}

private struct NoteTextView: UIViewRepresentable {
    let text: String
    let controller: NoteEditorController
    let autofocus: Bool
    let changed: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let v = NoteUITextView()
        v.focusOnAppear = autofocus
        v.delegate = context.coordinator
        v.backgroundColor = .clear
        v.font = UIFont.preferredFont(forTextStyle: .body)
        v.adjustsFontForContentSizeCategory = true
        v.textColor = UIColor(HelmColor.textPrimary)
        v.tintColor = UIColor(HelmColor.lime)
        v.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 24, right: 12)
        // Two dashes stay two dashes; Markdown means something by them.
        v.smartDashesType = .no
        v.alwaysBounceVertical = true
        v.keyboardDismissMode = .interactive
        v.accessibilityIdentifier = "note-body"
        v.accessibilityLabel = "Note text"
        v.text = text
        v.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        controller.view = v
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.parent = self
        controller.view = v
        guard v.text != text, v.markedTextRange == nil else { return }
        let at = v.selectedRange.location
        v.text = text
        v.selectedRange = NSRange(location: min(at, (text as NSString).length), length: 0)
    }

    /// Takes the space it is offered and scrolls inside it.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 240))
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NoteTextView
        init(_ p: NoteTextView) { parent = p }

        func textViewDidChange(_ v: UITextView) { parent.changed(v.text) }

        func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText s: String) -> Bool {
            guard s == "\n", range.length == 0, v.markedTextRange == nil,
                  let c = NoteFormat.newline(in: v.text, at: range.location) else { return true }
            parent.controller.apply(c)
            return false
        }
    }
}

private final class NoteUITextView: UITextView {
    var focusOnAppear = false
    private var height: CGFloat = 0

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, focusOnAppear else { return }
        focusOnAppear = false
        DispatchQueue.main.async { [weak self] in self?.becomeFirstResponder() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The keyboard just took some of the height: keep the cursor in view.
        if bounds.height < height, isFirstResponder { scrollRangeToVisible(selectedRange) }
        height = bounds.height
    }
}
