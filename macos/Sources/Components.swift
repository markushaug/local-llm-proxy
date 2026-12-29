import AppKit
import SwiftUI

enum GatewayIcon {
    static func menuBarImage(running: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            let alpha: CGFloat = running ? 1.0 : 0.45
            NSColor.black.withAlphaComponent(alpha).setStroke()
            NSColor.black.withAlphaComponent(alpha).setFill()

            let stem = NSBezierPath()
            stem.lineWidth = 1.6
            stem.lineCapStyle = .round
            stem.move(to: NSPoint(x: 2.2, y: 9.0))
            stem.line(to: NSPoint(x: 7.2, y: 9.0))
            stem.stroke()

            for ty in [CGFloat(14.2), CGFloat(9.0), CGFloat(3.8)] {
                let branch = NSBezierPath()
                branch.lineWidth = 1.45
                branch.lineCapStyle = .round
                branch.move(to: NSPoint(x: 8.6, y: 9.0))
                branch.curve(
                    to: NSPoint(x: 14.3, y: ty),
                    controlPoint1: NSPoint(x: 11.2, y: 9.0),
                    controlPoint2: NSPoint(x: 11.6, y: ty)
                )
                branch.stroke()

                let nodeRect = NSRect(x: 13.8, y: ty - 1.55, width: 3.1, height: 3.1)
                let nodePath = NSBezierPath(ovalIn: nodeRect)
                if running {
                    nodePath.fill()
                } else {
                    nodePath.lineWidth = 1.2
                    nodePath.stroke()
                }
            }

            let hubRect = NSRect(x: 5.8, y: 6.6, width: 4.8, height: 4.8)
            let hubPath = NSBezierPath(roundedRect: hubRect, xRadius: 1.5, yRadius: 1.5)
            if running {
                hubPath.fill()
            } else {
                hubPath.lineWidth = 1.4
                hubPath.stroke()
            }

            return true
        }
        img.isTemplate = true
        return img
    }
}

/// Crisp vector X logo mark (formerly Twitter) matching standard SF Symbol sizing.
struct XLogoView: View {
    var size: CGFloat = 12

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let fill = GraphicsContext.Shading.foreground

            // Outer left-to-right hollow parallelogram bar
            var bar = Path()
            bar.move(to: CGPoint(x: w * 0.06, y: h * 0.06))
            bar.addLine(to: CGPoint(x: w * 0.34, y: h * 0.06))
            bar.addLine(to: CGPoint(x: w * 0.94, y: h * 0.94))
            bar.addLine(to: CGPoint(x: w * 0.66, y: h * 0.94))
            bar.closeSubpath()

            // Inner cutout
            var cutout = Path()
            cutout.move(to: CGPoint(x: w * 0.21, y: h * 0.16))
            cutout.addLine(to: CGPoint(x: w * 0.29, y: h * 0.16))
            cutout.addLine(to: CGPoint(x: w * 0.79, y: h * 0.84))
            cutout.addLine(to: CGPoint(x: w * 0.71, y: h * 0.84))
            cutout.closeSubpath()

            var combined = Path()
            combined.addPath(bar)
            combined.addPath(cutout)
            ctx.fill(combined, with: fill, style: FillStyle(eoFill: true))

            // Cross diagonal stroke (bottom-left to top-right)
            var diag = Path()
            diag.move(to: CGPoint(x: w * 0.88, y: h * 0.06))
            diag.addLine(to: CGPoint(x: w * 0.12, y: h * 0.94))
            ctx.stroke(diag, with: fill, style: StrokeStyle(lineWidth: max(1.3, w * 0.115), lineCap: .square))
        }
        .frame(width: size, height: size)
    }
}

struct BrandEmblemView: View {
    var size: CGFloat = 64

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                .fill(Color.accentColor.gradient)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 4)
                .frame(width: size, height: size)

            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let white = GraphicsContext.Shading.color(.white)

                var inLine = Path()
                inLine.move(to: CGPoint(x: w * 0.18, y: h * 0.5))
                inLine.addLine(to: CGPoint(x: w * 0.43, y: h * 0.5))
                ctx.stroke(inLine, with: white, style: StrokeStyle(lineWidth: size * 0.065, lineCap: .round))

                for ry in [0.24, 0.50, 0.76] {
                    var branch = Path()
                    branch.move(to: CGPoint(x: w * 0.48, y: h * 0.5))
                    branch.addCurve(
                        to: CGPoint(x: w * 0.77, y: h * ry),
                        control1: CGPoint(x: w * 0.62, y: h * 0.5),
                        control2: CGPoint(x: w * 0.63, y: h * ry)
                    )
                    ctx.stroke(branch, with: white, style: StrokeStyle(lineWidth: size * 0.055, lineCap: .round))

                    let r = size * 0.075
                    let dot = Path(ellipseIn: CGRect(x: w * 0.77 - r, y: h * ry - r, width: r * 2, height: r * 2))
                    ctx.fill(dot, with: white)
                }

                let hs = size * 0.22
                let hub = Path(roundedRect: CGRect(x: w * 0.45 - hs / 2, y: h * 0.5 - hs / 2, width: hs, height: hs), cornerRadius: size * 0.06)
                ctx.fill(hub, with: white)
            }
            .frame(width: size, height: size)
        }
    }
}

struct StatusDot: View {
    let active: Bool
    var size: CGFloat = 8

    var body: some View {
        ZStack {
            if active {
                Circle()
                    .fill(Color.green.opacity(0.22))
                    .frame(width: size + 6, height: size + 6)
            }
            Circle()
                .fill(active ? Color.green : Color.secondary.opacity(0.35))
                .frame(width: size, height: size)
        }
        .frame(width: size + 6, height: size + 6)
    }
}

struct IconTile: View {
    let symbol: String
    let active: Bool
    var tint: Color = .accentColor
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(active ? tint.opacity(0.14) : Color.primary.opacity(0.06))
                .frame(width: size, height: size)
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(active ? tint : Color.secondary)
        }
    }
}

struct EndpointCopyPill: View {
    @ObservedObject var vm: CompanionViewModel

    var body: some View {
        Button {
            vm.copyEndpointUrl()
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: vm.proxyRunning ? "127.0.0.1:\(vm.proxyPort)/v1" : "Offline")
                    .font(.system(size: 11, design: .monospaced))
                if vm.proxyRunning {
                    Image(systemName: vm.copiedUrlFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(vm.copiedUrlFeedback ? Color.green : Color.secondary)
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Color.primary.opacity(0.055))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Copy base URL")
    }
}

struct SelectableChip: View {
    let title: String
    var dotActive: Bool? = nil
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dotActive {
                    Circle()
                        .fill(dotActive ? Color.green : Color.secondary.opacity(0.35))
                        .frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.055))
            .overlay(
                Capsule()
                    .strokeBorder(selected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
