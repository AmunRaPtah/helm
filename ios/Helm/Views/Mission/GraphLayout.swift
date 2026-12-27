import CoreGraphics
import Foundation

/// Places graph nodes: linked things pull together, everything else pushes
/// apart, and each theme leans to its own side. The same graph always gives
/// the same map, so places stay familiar.
enum GraphLayout {
    struct Input: Sendable {
        var ids: [String]
        /// Index of each node's theme.
        var themes: [Int]
        var themeCount: Int
        var links: [Link]
    }
    struct Link: Sendable { var a: Int; var b: Int }

    /// Positions in a space about 1000 wide and 1300 tall, centred on zero.
    static func positions(_ g: Input) -> [String: CGPoint] {
        let n = g.ids.count
        guard n > 1 else { return Dictionary(uniqueKeysWithValues: g.ids.map { ($0, .zero) }) }
        let ideal = 900 / Double(n).squareRoot()
        let anchors = (0..<max(1, g.themeCount)).map { t -> (x: Double, y: Double) in
            let turn = 2 * Double.pi * Double(t) / Double(max(1, g.themeCount)) - Double.pi / 2
            return (300 * cos(turn), 400 * sin(turn))
        }
        var x = [Double](repeating: 0, count: n), y = x
        for i in 0..<n {
            // Golden-angle spiral around the theme's anchor: no two start together.
            let turn = Double(i) * 2.399963, r = 8 * Double(i + 1).squareRoot()
            x[i] = anchors[g.themes[i]].x + r * cos(turn)
            y[i] = anchors[g.themes[i]].y + r * sin(turn)
        }
        let rounds = 320
        for round in 0..<rounds {
            var dx = [Double](repeating: 0, count: n), dy = dx
            for i in 0..<n {
                for j in stride(from: i + 1, to: n, by: 1) {
                    let ex = x[i] - x[j], ey = y[i] - y[j]
                    let d2 = max(1, ex * ex + ey * ey)
                    let f = ideal * ideal / d2
                    dx[i] += ex * f; dy[i] += ey * f
                    dx[j] -= ex * f; dy[j] -= ey * f
                }
                dx[i] += (anchors[g.themes[i]].x - x[i]) * 0.12
                dy[i] += (anchors[g.themes[i]].y - y[i]) * 0.12
            }
            for l in g.links {
                let ex = x[l.a] - x[l.b], ey = y[l.a] - y[l.b]
                let f = min(1, (ex * ex + ey * ey).squareRoot() / ideal * 0.25)
                dx[l.a] -= ex * f; dy[l.a] -= ey * f
                dx[l.b] += ex * f; dy[l.b] += ey * f
            }
            let reach = 60 * (1 - Double(round) / Double(rounds)) + 1
            for i in 0..<n {
                let d = max(0.001, (dx[i] * dx[i] + dy[i] * dy[i]).squareRoot())
                x[i] += dx[i] / d * min(d, reach)
                y[i] += dy[i] / d * min(d, reach)
            }
        }
        // Centre it and fit the frame the map is drawn for.
        let loX = x.min()!, hiX = x.max()!, loY = y.min()!, hiY = y.max()!
        let sx = 1000 / max(1, hiX - loX), sy = 1300 / max(1, hiY - loY)
        return Dictionary(uniqueKeysWithValues: (0..<n).map { i in
            (g.ids[i], CGPoint(x: (x[i] - (loX + hiX) / 2) * sx, y: (y[i] - (loY + hiY) / 2) * sy))
        })
    }
}
