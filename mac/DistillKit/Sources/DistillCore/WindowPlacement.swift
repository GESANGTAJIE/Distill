import Foundation

/// Where the main window may sit.
public enum WindowPlacement {
    /// Whether a remembered frame is still usable: its title bar (the top 28 pt, y pointing up) is on some screen
    /// well enough to be grabbed. A frame saved on a screen that has since been unplugged fails this.
    public static func isReachable(_ frame: CGRect, screens: [CGRect], minimumWidth: CGFloat = 80) -> Bool {
        let titleBar = CGRect(x: frame.minX, y: frame.maxY - 28, width: frame.width, height: 28)
        return screens.contains { screen in
            let overlap = screen.intersection(titleBar)
            return !overlap.isNull && overlap.width >= minimumWidth && overlap.height >= 20
        }
    }

    /// A remembered frame made at least `minimum` wide and high. The top left corner stays: the frame's y axis points
    /// up, so a taller window has a lower origin.
    public static func enforcingMinimum(_ frame: CGRect, minimum: CGSize) -> CGRect {
        let width = max(frame.width, minimum.width)
        let height = max(frame.height, minimum.height)
        return CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
    }
}
