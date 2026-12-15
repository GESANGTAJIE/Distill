import CoreGraphics
import Foundation

func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func make(_ f: (CGMutablePath) -> Void) -> CGPath { let p = CGMutablePath(); f(p); return p }
func band(_ p: CGPath, _ w: CGFloat) -> CGPath { p.copy(strokingWithWidth: w, lineCap: .butt, lineJoin: .round, miterLimit: 10) }
infix operator -- : AdditionPrecedence
func -- (a: CGPath, b: CGPath) -> CGPath { a.subtracting(b) }
// Round convex corners: shrink by r, then grow by r with round joins
func soft(_ p: CGPath, _ r: CGFloat) -> CGPath {
    let inner = p.subtracting(p.copy(strokingWithWidth: 2 * r, lineCap: .round, lineJoin: .round, miterLimit: 10))
    return inner.union(inner.copy(strokingWithWidth: 2 * r, lineCap: .round, lineJoin: .round, miterLimit: 10))
}
func d(_ p: CGPath) -> String {
    var s = ""
    func f(_ q: CGPoint) -> String { String(format: "%.2f %.2f", q.x, q.y) }
    p.applyWithBlock { e in
        let a = e.pointee.points
        switch e.pointee.type {
        case .moveToPoint: s += "M" + f(a[0])
        case .addLineToPoint: s += "L" + f(a[0])
        case .addQuadCurveToPoint: s += "Q" + f(a[0]) + " " + f(a[1])
        case .addCurveToPoint: s += "C" + f(a[0]) + " " + f(a[1]) + " " + f(a[2])
        case .closeSubpath: s += "Z"
        @unknown default: break
        }
    }
    return s
}
// Centre the mark on the tile by its bounding box and write an SVG
func save(_ name: String, _ parts: [(CGPath, String)], tile: String = "#F7F7F5", tileScale: CGFloat = 1) {
    let b = parts.map { $0.0.boundingBoxOfPath }.reduce(CGRect.null) { $0.union($1) }
    var t = CGAffineTransform(translationX: 512 - b.midX, y: 512 - b.midY)
    let body = parts.map { "  <path d=\"\(d($0.0.copy(using: &t)!))\" fill=\"\($0.1)\"/>" }.joined(separator: "\n")
    let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\">\n  <path id=\"tile\"\(tileScale == 1 ? "" : " transform=\"translate(512 512) scale(\(String(format: "%.6f", Double(tileScale)))) translate(-512 -512)\"") d=\"\(tilePath)\" fill=\"\(tile)\"/>\n\(body)\n</svg>\n"
    try! svg.write(toFile: "out/\(name).svg", atomically: true, encoding: .utf8)
}
let tilePath = "M640.59 100C722.19 100 768.76 100 806.92 113.89C854.88 131.34 892.66 169.12 910.11 217.08C924 255.24 924 301.81 924 383.41L924 640.59C924 722.19 924 768.76 910.11 806.92C892.66 854.88 854.88 892.66 806.92 910.11C768.76 924 722.19 924 640.59 924L383.41 924C301.81 924 255.24 924 217.08 910.11C169.12 892.66 131.34 854.88 113.89 806.92C100 768.76 100 722.19 100 640.59L100 383.41C100 301.81 100 255.24 113.89 217.08C131.34 169.12 169.12 131.34 217.08 113.89C255.24 100 301.81 100 383.41 100Z"
let K = "#0E0D0C"
// Drop boolean-op slivers: keep only subpaths with a meaningful bounding box
func clean(_ p: CGPath) -> CGPath {
    var subs: [CGMutablePath] = []
    p.applyWithBlock { e in
        let a = e.pointee.points
        switch e.pointee.type {
        case .moveToPoint: subs.append(CGMutablePath()); subs.last!.move(to: a[0])
        case .addLineToPoint: subs.last!.addLine(to: a[0])
        case .addQuadCurveToPoint: subs.last!.addQuadCurve(to: a[1], control: a[0])
        case .addCurveToPoint: subs.last!.addCurve(to: a[2], control1: a[0], control2: a[1])
        case .closeSubpath: subs.last!.closeSubpath()
        @unknown default: break
        }
    }
    let out = CGMutablePath()
    for s in subs { let b = s.boundingBoxOfPath; if min(b.width, b.height) > 20 { out.addPath(s) } }
    return out
}
// D whose bowl eases out of the straight edges (no visible line-to-arc joint)
func easedD(_ l: CGFloat, _ r: CGFloat, _ h: CGFloat, _ s: CGFloat = 0.40) -> CGPath {
    let t = 512 - h / 2, b = 512 + h / 2, x = l + (r - l) * s
    return make { p in
        p.move(to: P(l, t)); p.addLine(to: P(x, t))
        p.addCurve(to: P(r, 512), control1: P(x + (r - x) * 0.60, t), control2: P(r, 512 - h / 2 * 0.58))
        p.addCurve(to: P(x, b), control1: P(r, 512 + h / 2 * 0.58), control2: P(x + (r - x) * 0.60, b))
        p.addLine(to: P(l, b)); p.closeSubpath()
    }
}
// Wave centre line through (x, y) extrema; vertical tangents at each, so it leaves the edges at 90 degrees
func waveLine(_ k: [CGPoint], _ t: CGFloat = 0.46) -> [CGPoint] {
    var r = [k[0]]
    for i in 1..<k.count { let a = k[i - 1], b = k[i], h = (b.y - a.y) * t; r += [P(a.x, a.y + h), P(b.x, b.y - h), b] }
    return r
}
