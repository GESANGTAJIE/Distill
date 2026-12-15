import AppKit

/// The menu bar icon: the waveform, plus a small dot at the bottom right while something is wrong. One template
/// image either way, at the same size, so it follows light and dark menu bars and nothing shifts.
enum MenuBarIcon {
    private static let dot = 5.0
    private static let ring = 1.0

    static func image(hasProblem: Bool) -> NSImage {
        let base = NSImage(named: "waveform-bold") ?? NSImage()
        let image = NSImage(size: base.size, flipped: false) { rect in
            guard hasProblem else {
                base.draw(in: rect)
                return true
            }
            let outer = dot + 2 * ring
            let clear = NSRect(x: rect.maxX - outer, y: 0, width: outer, height: outer)
            // Everything except the ring's circle, so the waveform leaves a clear gap around the dot.
            NSGraphicsContext.saveGraphicsState()
            let keep = NSBezierPath(rect: rect)
            keep.append(NSBezierPath(ovalIn: clear))
            keep.windingRule = .evenOdd
            keep.addClip()
            base.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: clear.insetBy(dx: ring, dy: ring)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
