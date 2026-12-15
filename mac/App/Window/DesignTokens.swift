import SwiftUI

// The values of docs/mac-app/tokens.css. Colours live in the Asset Catalog (checked against the css by
// tests/test_mac_tokens.py); sizes, radii and motion are written here once.

enum Palette {
    static let accent = Color("Accent")
    static let onAccent = Color("OnAccent")
    static let canvas = Color("Canvas")
    static let base = Color("Base")
    static let panel = Color("Panel")
    static let surface = Color("Surface")
    static let raised = Color("Raised")
    static let text = Color("Text")
    static let text2 = Color("Text2")
    static let ghost = Color("Ghost")
    static let fill = Color("Fill")
    static let fillStrong = Color("FillStrong")
    static let line = Color("Line")
    static let danger = Color("Danger")
}

enum Space {
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 24
    static let s6: CGFloat = 32
}

enum Radius {
    static let control: CGFloat = 6
    static let card: CGFloat = 10
    static let window: CGFloat = 10
    static let panel: CGFloat = 10
}

enum TextSize {
    static let callout: CGFloat = 12
    static let body: CGFloat = 13
    static let title3: CGFloat = 15
    static let title1: CGFloat = 22
    static let hero: CGFloat = 34
}

extension Font {
    static let callout = Font.system(size: TextSize.callout)
    static let body13 = Font.system(size: TextSize.body)
    static let title3 = Font.system(size: TextSize.title3, weight: .semibold)
    static let title1 = Font.system(size: TextSize.title1, weight: .semibold)
    /// Running text that is read, not scanned: the words of a record.
    static let read = Font.system(size: TextSize.title3)
    static let hero = Font.system(size: TextSize.hero, weight: .semibold)
}

/// Motion by role. With "reduce motion" on, nothing moves: only colour and opacity change, and those instantly.
enum Motion {
    /// `--ease-settle`, `--t-enter`: things landing.
    static func settle(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.4)
    }

    /// The switch knob: the settle curve over 0.2 s.
    static func knob(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: 0.2)
    }

    /// `--t-tint`: hover and selection colour.
    static func tint(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }
}
