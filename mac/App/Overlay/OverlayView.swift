import AppKit
import DistillCore
import SwiftUI

private struct WidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    // Other parts of the tree contribute the default 0 after the real measurement, so the widest value wins.
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct RGB: Sendable {
    var r: Double, g: Double, b: Double

    init(_ name: String) {
        let color = (NSColor(named: name) ?? .white).usingColorSpace(.sRGB) ?? .white
        (r, g, b) = (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
    }

    /// `self` moved `share` of the way to `other`.
    func mixed(with other: RGB, _ share: Double) -> Color {
        Color(.sRGB, red: r + (other.r - r) * share, green: g + (other.g - g) * share, blue: b + (other.b - b) * share)
    }
}

/// The black capsule. Geometry, colours and timing follow docs/mac-app/overlay.js; the window is sized from outside
/// to exactly this capsule, so no transparent area is left to block clicks on what is underneath.
struct OverlayView: View {
    let controller: OverlayController

    private static let accent = RGB("Accent")
    private static let text = RGB("OverlayText")
    private static let ghost = RGB("OverlayGhost")

    var body: some View {
        TimelineView(.animation(paused: !controller.isRunning)) { timeline in
            let frame = controller.step(at: timeline.date)
            if let content = frame.content {
                capsule(content, frame)
            }
        }
    }

    private func capsule(_ content: OverlayContent, _ frame: OverlayMotion.Frame) -> some View {
        let hasRoundControl = content.showsCancel || content.showsFinish || content.action != nil
        return HStack(spacing: 8) {
            leading(content, frame)
            if !content.text.isEmpty {
                Text(content.text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color("OverlayText"))
                    .opacity(frame.textOpacity)
            }
            if let time = content.time {
                Text(time)
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Color("OverlayText2"))
                    .frame(minWidth: 30, alignment: .leading)
            }
            if let action = content.action {
                Button { controller.perform(action.kind) } label: {
                    Text(action.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color("OverlayBackground"))
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Capsule().fill(Color("OverlayText")))
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
                .opacity(frame.textOpacity)
            }
            if content.showsCancel {
                roundButton("x-bold", fill: Color("OverlayGhost"), tint: Color("OverlayText"), label: "取消", help: content.cancelHelp) {
                    controller.cancel()
                }
            }
            if content.showsFinish {
                roundButton("check-bold", fill: Color("Accent"), tint: Color("OnAccent"), label: "结束并整理", help: content.finishHelp) {
                    controller.finish()
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, 7)
        .padding(.trailing, content.isQuiet ? 12 : (hasRoundControl ? 7 : 20))
        .padding(1)
        .frame(height: 48)
        .background(GeometryReader { Color.clear.preference(key: WidthKey.self, value: $0.size.width) })
        .onPreferenceChange(WidthKey.self) { width in
            MainActor.assumeIsolated { controller.setContentWidth(Double(width)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color("OverlayBackground"))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color("OverlayText").opacity(0.16), lineWidth: 1))
    }

    // MARK: Leading element

    @ViewBuilder private func leading(_ content: OverlayContent, _ frame: OverlayMotion.Frame) -> some View {
        switch content.graphic {
        case .copy, .warning, .cancel:
            Image(Self.iconName(content.graphic))
                .resizable()
                .frame(width: 20, height: 20)
                .foregroundStyle(Color("OverlayText"))
                .frame(width: 32, height: 32)
                .opacity(frame.textOpacity)
        case .waveform, .flatLine, .ring, .done:
            mark(frame)
        }
    }

    private static func iconName(_ graphic: OverlayContent.Graphic) -> String {
        switch graphic {
        case .copy: "copy-bold"
        case .warning: "warning-bold"
        default: "x-circle-bold"
        }
    }

    private func mark(_ frame: OverlayMotion.Frame) -> some View {
        ZStack(alignment: .leading) {
            Canvas { context, _ in
                // Lit bars last, so their round caps sit on top of the track.
                for bar in frame.bars.filter({ !$0.isLit }) + frame.bars.filter(\.isLit) {
                    var path = Path()
                    path.move(to: CGPoint(x: bar.from.x, y: bar.from.y))
                    path.addLine(to: CGPoint(x: bar.to.x, y: bar.to.y))
                    // Colour changes late, so the curl stays bright until it closes.
                    let start = bar.isNewest ? Self.accent : Self.text
                    let ring = bar.isLit ? Self.accent : Self.ghost
                    context.stroke(
                        path, with: .color(start.mixed(with: ring, bar.ringShare)),
                        style: StrokeStyle(lineWidth: bar.width, lineCap: .round))
                }
            }
            .frame(width: 162, height: OverlayMotion.height)
            Image("check-bold")
                .resizable()
                .frame(width: 12, height: 12)
                .foregroundStyle(Color("Accent"))
                .scaleEffect(0.6 + 0.4 * frame.check)
                .opacity(frame.check)
                .frame(width: OverlayMotion.slot, height: OverlayMotion.height)
        }
        .frame(width: frame.markWidth, height: OverlayMotion.height, alignment: .leading)
        .clipped()
    }

    private func roundButton(
        _ icon: String, fill: Color, tint: Color, label: String, help: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(icon)
                .resizable()
                .frame(width: 14, height: 14)
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(Circle().fill(fill))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }
}
