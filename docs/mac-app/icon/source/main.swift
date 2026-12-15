// Draws the Distill icon SVGs into ./out. How to run: see ../README.md
import CoreGraphics
import Foundation
let D = easedD(252, 776, 560)
func cut(_ k: [CGPoint], _ w: CGFloat, _ t: CGFloat, _ r: CGFloat = 32, _ D: CGPath = D) -> CGPath {
    let q = waveLine(k, t)
    let line = make { p in
        p.move(to: P(k[0].x, 120)); p.addLine(to: k[0])
        for i in stride(from: 1, to: q.count, by: 3) { p.addCurve(to: q[i + 2], control1: q[i], control2: q[i + 1]) }
        p.addLine(to: P(k.last!.x, 900))
    }
    return soft(D -- band(line, w), r)
}

let O = "#FF6B2C", W = "#F7F7F5"
func trio(_ name: String, _ p: CGPath, tileScale: CGFloat = 1) {
    let c = clean(p).componentsSeparated().sorted { $0.boundingBoxOfPath.midX < $1.boundingBoxOfPath.midX }
    save(name + "-light", [(c[0], K), (c[1], K)], tileScale: tileScale)
    save(name + "-dark", [(c[0], W), (c[1], W)], tile: K, tileScale: tileScale)
    save(name + "-accent", [(c[0], W), (c[1], O)], tile: K, tileScale: tileScale)
}

trio("distill-icon", cut([P(376, 240), P(508, 480), P(400, 784)], 58, 0.42))
// For 16 and 32 px. 1 px = 64 units at 16 px: the letter sits exactly on pixels 4-12 and the gap is about 1.5 px
trio("distill-icon-small", cut([P(388, 262), P(500, 480), P(404, 762)], 92, 0.42, 30, easedD(256, 768, 512)), tileScale: 896.0 / 824)
// menu bar template: black on transparent, 18 pt canvas, letter 14 pt high
let m = clean(cut([P(384, 240), P(506, 480), P(404, 784)], 74, 0.42, 30))
let b = m.boundingBoxOfPath, k = 14 / b.height
var t = CGAffineTransform(translationX: 9 - b.midX * k, y: 9 - b.midY * k).scaledBy(x: k, y: k)
let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"18\" height=\"18\" viewBox=\"0 0 18 18\">\n  <path d=\"\(d(m.copy(using: &t)!))\" fill=\"#000000\"/>\n</svg>\n"
try! svg.write(toFile: "out/distill-menubar.svg", atomically: true, encoding: .utf8)
