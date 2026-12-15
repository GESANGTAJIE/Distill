import Foundation

/// The overlay's animation state, advanced once per frame. Geometry and timing follow docs/mac-app/overlay.js
/// and design.md section 3; drawing and the window are the app's job.
public struct OverlayMotion {
    public static let barCount = 30
    public static let pitch = 5.0
    public static let height = 28.0
    /// Leading slot that holds the ring or an icon, the same size as the round buttons.
    public static let slot = 32.0
    public static let waveX = 12.0
    public static let ringRadius = 10.0
    public static let litArc = 0.3
    public static let sampleSeconds = 0.07
    public static let morphSeconds = 0.6
    public static let turnSeconds = 1.0
    public static let doneSeconds = 0.35
    public static let enterSeconds = 0.4
    public static let exitSeconds = 0.22
    public static let riseDistance = 8.0
    public static let fadeSeconds = 0.2
    /// The panel's width chases its content with this time constant.
    public static let widthTimeConstant = 0.06

    public struct Point: Sendable, Equatable {
        public var x: Double
        public var y: Double
    }

    public struct Bar: Sendable, Equatable {
        public var from: Point
        public var to: Point
        public var width: Double
        /// 0: still a bar, 1: fully on the ring. Colours change late (cubed), so the curl stays bright until it closes.
        public var ringShare: Double
        public var isLit: Bool
        public var isNewest: Bool
    }

    public struct Frame: Sendable, Equatable {
        /// The last content shown; it stays for the exit animation.
        public var content: OverlayContent?
        public var bars: [Bar]
        /// How far the bars reach: the leading element shrinks from the waveform to the ring.
        public var markWidth: Double
        /// 0...1, the check mark inside the closed ring.
        public var check: Double
        /// 0...1 for labels and buttons that were just replaced.
        public var textOpacity: Double
        /// 0...1 of the window: opacity, and the rise from below.
        public var presence: Double
        /// Points below the resting position.
        public var offsetY: Double
        public var width: Double
        public var isHidden: Bool
    }

    private enum Kind { case bars, ring, done, icon }

    private var levels = [Double](repeating: 0, count: barCount)
    private var sampleClock = 0.0
    private var morph = 0.0
    private var turn = 0.0
    private var doneClock = 0.0
    private var kind = Kind.icon
    private var fadeKey = ""
    private var fadeClock = Self.fadeSeconds
    private var content: OverlayContent?
    private var width = 0.0
    private var presence = 0.0
    private var presenceClock = 0.0
    private var presenceFrom = 0.0
    private var entering = false
    private var exiting = false

    public init() {}

    private static func kind(of graphic: OverlayContent.Graphic) -> Kind {
        switch graphic {
        case .waveform, .flatLine: .bars
        case .ring: .ring
        case .done: .done
        case .copy, .warning, .cancel: .icon
        }
    }

    /// Words that change only in a number (a countdown) do not fade again.
    private static func fadeKey(_ content: OverlayContent) -> String {
        "\(content.graphic)|\(content.action?.title ?? "")|" + content.text.filter { !$0.isNumber }
    }

    /// `dt` is the time since the last frame in seconds (the caller caps it); `level` is 0...1; `contentWidth` is what the
    /// content needs now. With `reduceMotion` nothing slides, curls or spins: states change at once.
    public mutating func step(
        dt: Double, content new: OverlayContent?, level: Double, contentWidth: Double, reduceMotion: Bool
    ) -> Frame {
        let wasHidden = presence == 0 && !entering
        if let new {
            let newKind = Self.kind(of: new.graphic)
            let key = Self.fadeKey(new)
            if newKind != kind {
                if newKind == .done { doneClock = 0 }
                if newKind == .bars, kind != .bars || wasHidden {
                    levels = [Double](repeating: 0, count: Self.barCount)
                    sampleClock = 0
                    morph = 0
                    turn = 0
                }
            }
            if key != fadeKey {
                // The first thing shown does not fade in on top of the window's own entrance.
                fadeClock = wasHidden ? Self.fadeSeconds : 0
                fadeKey = key
            }
            kind = newKind
            content = new
        }
        updatePresence(wantsShown: new != nil, dt: dt, reduceMotion: reduceMotion)
        if wasHidden, new != nil { width = 0 }  // snap to the content on the first frame

        switch kind {
        case .bars:
            sampleClock += dt
            if sampleClock > Self.sampleSeconds {
                levels.removeFirst()
                levels.append(min(1, max(0, level)))
                sampleClock = 0
            }
        case .ring, .done, .icon:
            morph = reduceMotion ? 1 : min(1, morph + dt / Self.morphSeconds)
            if !reduceMotion { turn += dt / Self.turnSeconds }
            if kind == .done { doneClock += dt }
        }
        fadeClock = min(Self.fadeSeconds, fadeClock + dt)

        let arc: Double
        let check: Double
        if kind == .done {
            let grown = reduceMotion ? 1 : min(1, doneClock / Self.doneSeconds)
            arc = Self.litArc + (1 - Self.litArc) * grown
            check = reduceMotion ? 1 : min(1, max(0, (doneClock - 0.2) / 0.2))
        } else {
            arc = Self.litArc
            check = 0
        }

        if width == 0 || reduceMotion {
            width = contentWidth
        } else {
            width += (contentWidth - width) * (1 - exp(-dt / Self.widthTimeConstant))
        }

        let (bars, markWidth) = geometry(arc: arc)
        return Frame(
            content: content, bars: bars, markWidth: markWidth, check: check,
            textOpacity: reduceMotion ? 1 : fadeClock / Self.fadeSeconds, presence: presence,
            offsetY: reduceMotion ? 0 : Self.riseDistance * (1 - presence), width: width, isHidden: presence == 0 && !entering)
    }

    // MARK: Presence

    private mutating func updatePresence(wantsShown: Bool, dt: Double, reduceMotion: Bool) {
        if wantsShown, !entering {
            entering = true
            exiting = false
            presenceClock = 0
            presenceFrom = presence
        } else if !wantsShown, !exiting {
            exiting = true
            entering = false
            presenceClock = 0
            presenceFrom = presence
        }
        presenceClock += dt
        if entering {
            let t = min(1, presenceClock / Self.enterSeconds)
            presence = presenceFrom + (1 - presenceFrom) * cubicBezier(0.16, 1, 0.3, 1, t)
            if reduceMotion { presence = 1 }
        } else if exiting {
            let t = min(1, presenceClock / Self.exitSeconds)
            presence = presenceFrom * (1 - cubicBezier(0.55, 0.06, 0.68, 0.19, t))
            if t >= 1 || reduceMotion { presence = 0 }
        }
        if presence == 0, exiting {
            exiting = false
            content = nil
        }
    }

    // MARK: Bars

    private func geometry(arc: Double) -> ([Bar], Double) {
        let count = Double(Self.barCount)
        let mid = Self.height / 2
        var right = Self.slot
        var bars: [Bar] = []
        for (i, level) in levels.enumerated() {
            let index = Double(i)
            // Bars leave one after another, so the line visibly curls up.
            let local = max(0, min(1, morph * 1.5 - (index / count) * 0.5))
            let u = local < 0.5 ? 2 * local * local : 1 - pow(-2 * local + 2, 2) / 2
            func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * u }
            let half = level * 11
            let x = Self.waveX + 1 + index * Self.pitch
            // On the ring each bar becomes a short chord; 30 of them with round caps read as one line.
            func angle(_ k: Double) -> Double { (k / count + turn - 0.25) * 2 * .pi }
            func ringX(_ k: Double) -> Double { Self.slot / 2 + Self.ringRadius * cos(angle(k)) }
            func ringY(_ k: Double) -> Double { mid + Self.ringRadius * sin(angle(k)) }
            let from = Point(x: mix(x, ringX(index)), y: mix(mid - half, ringY(index)))
            let to = Point(x: mix(x, ringX(index + 1)), y: mix(mid + half, ringY(index + 1)))
            bars.append(
                Bar(
                    from: from, to: to, width: mix(2, 2.5), ringShare: u * u * u, isLit: index >= count * (1 - arc) - 0.01,
                    isNewest: i == Self.barCount - 1))
            right = max(right, from.x + 2, to.x + 2)
        }
        return (bars, right)
    }
}

/// CSS `cubic-bezier(x1, y1, x2, y2)`: the value at time `t` (both 0...1).
func cubicBezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ t: Double) -> Double {
    func curve(_ a: Double, _ b: Double, _ s: Double) -> Double {
        let inv = 1 - s
        return 3 * inv * inv * s * a + 3 * inv * s * s * b + s * s * s
    }
    var low = 0.0
    var high = 1.0
    for _ in 0..<30 {
        let mid = (low + high) / 2
        if curve(x1, x2, mid) < t { low = mid } else { high = mid }
    }
    return curve(y1, y2, (low + high) / 2)
}
