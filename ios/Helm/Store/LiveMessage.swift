import Foundation
import Observation
import QuartzCore
import UIKit

/// The assistant message currently streaming in.
///
/// Deltas land here instead of in the Transcript, so a token never re-lays out
/// the history. Text is queued word by word and revealed on a display link at
/// screen rate: bursty network frames turn into an even flow, and the newest
/// words fade in (`fresh`). Markdown is parsed incrementally: blocks before the
/// last paragraph break are parsed once (`stableBlocks`), only the tail is
/// re-parsed per frame.
@Observable
@MainActor
final class LiveMessage {
    /// Transcript row this message renders into, or nil when nothing is streaming.
    private(set) var itemId: String?
    /// Finished blocks of the revealed text. Changes only at paragraph breaks.
    private(set) var stableBlocks: [MarkdownBlock] = []
    /// Revealed text after the last paragraph break (re-parsed per frame).
    private(set) var tail = ""
    /// How many trailing characters are still fading in.
    private(set) var fresh = 0

    @ObservationIgnored private var revealed = ""
    @ObservationIgnored private var stableLength = 0 // utf8 bytes of `revealed` in stableBlocks
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var head = 0
    @ObservationIgnored private var fullText = ""
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var frame = 0

    /// Everything received so far, revealed or not.
    var text: String { fullText }
    var isActive: Bool { itemId != nil }

    func begin(id: String, base: String) {
        stopLink()
        itemId = id
        fullText = base
        revealed = ""
        stableLength = 0
        stableBlocks = []
        tail = ""
        fresh = 0
        queue = []
        head = 0
        if !base.isEmpty { reveal(base, fade: false) }
    }

    func append(_ s: String) {
        guard itemId != nil, !s.isEmpty else { return }
        fullText += s
        if UIAccessibility.isReduceMotionEnabled {
            // No pacing or fades: show each frame as it arrives.
            reveal(s, fade: false)
            return
        }
        queue.append(contentsOf: Self.pieces(s))
        startLink()
    }

    /// Ends the stream and returns the full text.
    @discardableResult
    func finish() -> String {
        stopLink()
        let t = fullText
        itemId = nil
        stableBlocks = []
        tail = ""
        fresh = 0
        revealed = ""
        fullText = ""
        queue = []
        head = 0
        return t
    }

    // MARK: Reveal

    private func tick() {
        frame += 1
        let backlog = queue.count - head
        if backlog > 0 {
            // Spread a burst over ~6 frames; trickle the last couple of words.
            let n = backlog <= 2 ? (frame % 2 == 0 ? 1 : 0) : max(1, (backlog + 5) / 6)
            guard n > 0 else { return }
            let chunk = queue[head..<(head + n)].joined()
            head += n
            if head > 512 {
                queue.removeFirst(head)
                head = 0
            }
            reveal(chunk, fade: true)
        } else if fresh > 0 {
            fresh = max(0, fresh - 3)
        } else {
            stopLink()
        }
    }

    private func reveal(_ chunk: String, fade: Bool) {
        revealed += chunk
        if fade { fresh = min(fresh + chunk.count, 40) }
        settleBlocks()
    }

    /// Moves complete paragraphs out of the per-frame tail.
    private func settleBlocks() {
        // Only the unsettled part is scanned; offsets below are relative to it.
        let bytes = Array(revealed.utf8.dropFirst(stableLength))
        var inFence = false
        var lineStart = 0
        var cut = 0
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x0A {
                let line = bytes[lineStart..<i]
                let trimmed = line.drop { $0 == 0x20 || $0 == 0x09 }
                if trimmed.starts(with: [0x60, 0x60, 0x60]) || trimmed.starts(with: [0x7E, 0x7E, 0x7E]) {
                    inFence.toggle()
                } else if !inFence, trimmed.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
                    cut = i + 1
                }
                lineStart = i + 1
            }
            i += 1
        }
        if cut > 0 {
            let chunk = String(decoding: bytes[0..<cut], as: UTF8.self)
            stableBlocks += MarkdownParser.parse(chunk)
            stableLength += cut
        }
        tail = String(decoding: bytes[cut...], as: UTF8.self)
    }

    /// Words with their trailing whitespace, so reveals land on word boundaries.
    static func pieces(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inSpace = false
        for ch in s {
            if ch.isWhitespace {
                cur.append(ch)
                inSpace = true
            } else {
                if inSpace, !cur.isEmpty {
                    out.append(cur)
                    cur = ""
                }
                inSpace = false
                cur.append(ch)
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: Display link

    private func startLink() {
        if let link {
            link.isPaused = false
            return
        }
        let proxy = DisplayLinkProxy { [weak self] link in
            // The chat went away mid-stream: don't leave a link ticking forever.
            guard let self else { link.invalidate(); return }
            self.tick()
        }
        let l = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }
}

/// CADisplayLink retains its target; this keeps it from retaining the model.
private final class DisplayLinkProxy: NSObject {
    let onStep: @MainActor (CADisplayLink) -> Void
    init(_ onStep: @escaping @MainActor (CADisplayLink) -> Void) { self.onStep = onStep }
    @objc func step(_ link: CADisplayLink) {
        MainActor.assumeIsolated { onStep(link) }
    }
}
