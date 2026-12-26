import SwiftUI

/// The streaming assistant message. Settled blocks render once (equatable);
/// only the tail re-renders per frame, with its newest characters fading in
/// and a lime caret at the stream head.
struct LiveMarkdownView: View {
    let live: LiveMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(live.stableBlocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block)
                    .equatable()
            }
            LiveTail(live: live)
        }
        .foregroundStyle(HelmColor.textPrimary)
        .tint(HelmColor.lime)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Reads the per-frame state, so only this view re-renders while text flows.
private struct LiveTail: View {
    let live: LiveMessage

    var body: some View {
        let blocks = MarkdownParser.parse(live.tail)
        let fresh = live.fresh
        VStack(alignment: .leading, spacing: 10) {
            if blocks.isEmpty {
                Text(LiveInk.caret)
            }
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                if i == blocks.count - 1 {
                    LiveLastBlock(block: block, fresh: fresh)
                } else {
                    MarkdownBlockView(block: block).equatable()
                }
            }
        }
    }
}

private struct LiveLastBlock: View {
    let block: MarkdownBlock
    let fresh: Int

    var body: some View {
        switch block {
        case .paragraph(let t):
            Text(LiveInk.ink(t, fresh: fresh))
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let t):
            Text(LiveInk.ink(t, fresh: fresh))
                .font(MarkdownBlockView.headingFont(level))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level <= 2 ? 6 : 2)
        case .listItem(let indent, let marker, let t):
            HStack(alignment: .firstTextBaseline, spacing: HelmSpace.sm) {
                Text(marker)
                    .font(HelmFont.mono(.callout, weight: .medium))
                    .foregroundStyle(HelmColor.muted)
                    .frame(minWidth: 14, alignment: .trailing)
                Text(LiveInk.ink(t, fresh: fresh))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .code(let lang, let code):
            CodeBlockView(language: lang, code: code, streaming: true)
        default:
            MarkdownBlockView(block: block)
        }
    }
}

enum LiveInk {
    static var caret: AttributedString {
        var c = AttributedString("\u{2009}\u{258D}")
        c.foregroundColor = HelmColor.lime
        return c
    }

    /// Inline markdown with the last `fresh` characters ramped from faint to
    /// full ink, so words arriving at the stream head fade in.
    static func ink(_ source: String, fresh: Int) -> AttributedString {
        let styled = StyledInlineText.styled(source)
        let chars = styled.characters
        let n = min(fresh, chars.count)
        guard n > 0 else {
            var out = styled
            out.append(caret)
            return out
        }
        // Built from slices of the untouched original, so no index is used
        // after a mutation.
        var cursor = chars.index(chars.endIndex, offsetBy: -n)
        var out = AttributedString(styled[chars.startIndex..<cursor])
        let steps = 4
        for k in 0..<steps {
            let len = n / steps + (k < n % steps ? 1 : 0)
            guard len > 0 else { continue }
            let end = chars.index(cursor, offsetBy: len)
            var seg = AttributedString(styled[cursor..<end])
            seg.foregroundColor = HelmColor.textPrimary.opacity(0.8 - Double(k) * 0.2)
            out.append(seg)
            cursor = end
        }
        out.append(caret)
        return out
    }
}
