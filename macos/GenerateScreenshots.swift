import AppKit
import Foundation
import SwiftUI

// Generates studio-quality README images (`docs/logo.png` and pure-white-background `docs/hero.png`)
// using SwiftUI `ImageRenderer` with zero personal data.

let repoRoot: String = {
    let script = CommandLine.arguments[0]
    let full = URL(fileURLWithPath: script).standardizedFileURL.path
    let macosDir = (full as NSString).deletingLastPathComponent
    return (macosDir as NSString).deletingLastPathComponent
}()

let docsDir = "\(repoRoot)/docs"
try FileManager.default.createDirectory(atPath: docsDir, withIntermediateDirectories: true)

// MARK: - Native macOS Light Palette (Pure White `#FFFFFF` Canvas)

let macBlue       = Color(red: 0.04, green: 0.48, blue: 1.00)
let emerald       = Color(red: 0.06, green: 0.65, blue: 0.39)
let emeraldSoft   = Color(red: 0.06, green: 0.72, blue: 0.44).opacity(0.12)
let winChrome     = Color(red: 0.961, green: 0.965, blue: 0.973)
let toolbarBg     = Color(red: 0.976, green: 0.980, blue: 0.986)
let cardSurface   = Color.white
let inkPrimary    = Color(red: 0.067, green: 0.094, blue: 0.153)
let inkSecondary  = Color(red: 0.420, green: 0.447, blue: 0.502)
let inkTertiary   = Color(red: 0.612, green: 0.639, blue: 0.686)
let hairline      = Color.black.opacity(0.075)
let winBorder     = Color.black.opacity(0.11)

struct LogoGlyph: View {
    let size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.20, green: 0.54, blue: 0.99), Color(red: 0.08, green: 0.32, blue: 0.80)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: max(1, size * 0.015))
                )
                .frame(width: size, height: size)

            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let white = GraphicsContext.Shading.color(.white)

                var inLine = Path()
                inLine.move(to: CGPoint(x: w * 0.19, y: h * 0.5))
                inLine.addLine(to: CGPoint(x: w * 0.43, y: h * 0.5))
                ctx.stroke(inLine, with: white, style: StrokeStyle(lineWidth: size * 0.066, lineCap: .round))

                for ry in [0.24, 0.50, 0.76] {
                    var branch = Path()
                    branch.move(to: CGPoint(x: w * 0.48, y: h * 0.5))
                    branch.addCurve(
                        to: CGPoint(x: w * 0.77, y: h * ry),
                        control1: CGPoint(x: w * 0.62, y: h * 0.5),
                        control2: CGPoint(x: w * 0.63, y: h * ry)
                    )
                    ctx.stroke(branch, with: white, style: StrokeStyle(lineWidth: size * 0.056, lineCap: .round))

                    let r = size * 0.076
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

struct TrafficDots: View {
    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 11.5, height: 11.5)
            Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 11.5, height: 11.5)
            Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 11.5, height: 11.5)
        }
    }
}

struct SwitchView: View {
    let on: Bool
    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule()
                .fill(on ? macBlue : Color.black.opacity(0.14))
                .frame(width: 32, height: 18)
            Circle()
                .fill(Color.white)
                .shadow(color: Color.black.opacity(0.15), radius: 1, y: 0.5)
                .frame(width: 14, height: 14)
                .padding(.horizontal, 2)
        }
    }
}

struct SmallButtonPill: View {
    let title: String
    var green: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if green {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
            }
            Text(title)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(green ? emerald : inkPrimary)
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(green ? emeraldSoft : Color.white)
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(green ? emerald.opacity(0.25) : Color.black.opacity(0.13), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct HeroShowcaseView: View {
    var body: some View {
        ZStack {
            // Pure opaque white background (#FFFFFF) so GitHub Light & Dark modes render cleanly
            Color.white

            VStack(spacing: 22) {
                HStack(alignment: .top, spacing: 26) {
                    settingsWindow
                        .frame(width: 736)

                    menuBarPopover
                        .frame(width: 336)
                        .padding(.top, 18)
                }

                HStack(spacing: 12) {
                    trustPill(dot: emerald, text: "100% Local on Your Mac")
                    trustPill(dot: nil, text: "macOS Keychain & ChatGPT OAuth")
                    trustPill(dot: nil, text: "Apple Neural Engine Shield (2.5 ms)")
                    trustPill(dot: nil, text: "300+ Providers")
                    trustPill(dot: nil, text: "Scoped Keys & Spend Caps")
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 28)
        }
        .frame(width: 1180, height: 610)
        .environment(\.colorScheme, .light)
    }

    private func trustPill(dot: Color?, text: String) -> some View {
        HStack(spacing: 6) {
            if let dot {
                Circle().fill(dot).frame(width: 7, height: 7)
            }
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(inkPrimary)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .background(Color(red: 0.969, green: 0.973, blue: 0.980))
        .overlay(Capsule().strokeBorder(Color.black.opacity(0.09), lineWidth: 1))
        .clipShape(Capsule())
    }

    private var settingsWindow: some View {
        VStack(spacing: 0) {
            // macOS Preference Toolbar
            ZStack {
                HStack {
                    TrafficDots()
                    Spacer()
                }
                HStack(spacing: 20) {
                    toolbarTab("Keys", symbol: "key.horizontal", active: false)
                    toolbarTab("Providers", symbol: "server.rack", active: false)
                    toolbarTab("Privacy", symbol: "shield.lefthalf.filled", active: true)
                    toolbarTab("Log", symbol: "waveform.path.ecg", active: false)
                    toolbarTab("About", symbol: "info.circle", active: false)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(toolbarBg)

            Rectangle().fill(hairline).frame(height: 1)

            VStack(alignment: .leading, spacing: 13) {
                // Section 1: Main Privacy Shield Card
                VStack(spacing: 0) {
                    HStack(spacing: 11) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(emeraldSoft)
                                .frame(width: 28, height: 28)
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(emerald)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text("Privacy Shield")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(inkPrimary)
                                infoIcon
                            }
                            Text("1,482 masked · 4 secret leaks blocked")
                                .font(.system(size: 11))
                                .foregroundStyle(inkSecondary)
                        }
                        Spacer()
                        HStack(spacing: 1) {
                            segItem("Off", selected: false)
                            segItem("Standard", selected: false)
                            segItem("Strict", selected: true)
                        }
                        .padding(2)
                        .background(Color.black.opacity(0.065))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)

                    rowDivider

                    HStack(spacing: 6) {
                        rowTitle("API Keys & Passwords")
                        Spacer()
                        HStack(spacing: 4) {
                            Text("Block Request")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(inkPrimary)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(inkSecondary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Color(red: 0.965, green: 0.969, blue: 0.976))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.black.opacity(0.11), lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)

                    rowDivider

                    HStack(spacing: 8) {
                        rowTitle("Personal & Financial Data")
                        Spacer()
                        Text("6/6")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(inkSecondary)
                        SmallButtonPill(title: "Customize…")
                        SwitchView(on: true)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)

                    rowDivider

                    HStack(spacing: 8) {
                        rowTitle("Names & Street Addresses")
                        Spacer()
                        SmallButtonPill(title: "Neural Engine", green: true)
                        SwitchView(on: true)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)

                    rowDivider
                    simpleToggleRow("Hide Username in File Paths (/Users/…)", on: true)
                    rowDivider
                    simpleToggleRow("Remove App, Device & Photo GPS Tracking", on: true)
                    rowDivider
                    simpleToggleRow("Ask Providers Not to Train on Prompts", on: true)
                }
                .background(cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(hairline, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                // Section 2: Compact Secondary Controls
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        rowTitle("Word Replacements")
                        Spacer()
                        Text("2 active")
                            .font(.system(size: 11.5))
                            .foregroundStyle(inkSecondary)
                        SmallButtonPill(title: "Manage…")
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)

                    rowDivider

                    HStack(spacing: 8) {
                        rowTitle("Outbound IP Proxy")
                        Spacer()
                        Text("Direct")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(inkSecondary)
                        SmallButtonPill(title: "Configure…")
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)

                    rowDivider

                    HStack(spacing: 8) {
                        rowTitle("Shield Alerts")
                        Spacer()
                        SmallButtonPill(title: "Test Shield…")
                        SmallButtonPill(title: "config.yaml…")
                        SwitchView(on: true)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                }
                .background(cardSurface)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(hairline, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(16)
        }
        .background(winChrome)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(winBorder, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: Color.black.opacity(0.11), radius: 22, y: 10)
        .shadow(color: Color.black.opacity(0.05), radius: 4, y: 2)
    }

    private var menuBarPopover: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(emerald.opacity(0.20)).frame(width: 15, height: 15)
                    Circle().fill(emerald).frame(width: 8.5, height: 8.5)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Local LLM Proxy")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(inkPrimary)
                    HStack(spacing: 4) {
                        Text("127.0.0.1:8787/v1")
                            .font(.system(size: 10.5, design: .monospaced))
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 9))
                    }
                    .foregroundStyle(inkSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.045))
                    .clipShape(Capsule())
                }
                Spacer()
                SmallButtonPill(title: "Stop")
            }
            .padding(14)

            rowDivider

            HStack(spacing: 0) {
                popStat("1,420", "Requests")
                Rectangle().fill(hairline).frame(width: 1, height: 28)
                popStat("842k", "Tokens")
                Rectangle().fill(hairline).frame(width: 1, height: 28)
                popStat("$1.84", "Cost")
            }
            .padding(.vertical, 11)

            HStack(spacing: 8) {
                provDot("ChatGPT")
                provDot("Claude")
                provDot("Gemini")
                provDot("300+")
                Spacer()
                HStack(spacing: 3) {
                    Image(systemName: "shield.lefthalf.filled").font(.system(size: 9.5))
                    Text("Strict").font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(emerald)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            rowDivider

            VStack(spacing: 9) {
                popKeyRow(name: "claude-code", stats: "812 req · $1.12", progress: 0.56)
                popKeyRow(name: "opencode", stats: "496 req · $0.58", progress: 0.34)
                popKeyRow(name: "cursor", stats: "112 req · $0.14", progress: 0.12)
            }
            .padding(13)

            rowDivider

            HStack {
                Text("Settings…  ⌘,")
                    .font(.system(size: 11.5))
                    .foregroundStyle(inkSecondary)
                Spacer()
                Text("Quit  ⌘Q")
                    .font(.system(size: 11.5))
                    .foregroundStyle(inkSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(Color.white)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(winBorder, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: Color.black.opacity(0.10), radius: 20, y: 9)
        .shadow(color: Color.black.opacity(0.04), radius: 3, y: 1)
    }

    private var rowDivider: some View {
        Rectangle().fill(hairline).frame(height: 1)
    }

    private var infoIcon: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 11.5))
            .foregroundStyle(inkTertiary)
    }

    private func rowTitle(_ text: String) -> some View {
        HStack(spacing: 5) {
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(inkPrimary)
            infoIcon
        }
    }

    private func simpleToggleRow(_ title: String, on: Bool) -> some View {
        HStack {
            rowTitle(title)
            Spacer()
            SwitchView(on: on)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
    }

    private func toolbarTab(_ label: String, symbol: String, active: Bool) -> some View {
        VStack(spacing: 2.5) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? macBlue : inkSecondary)
            Text(label)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? macBlue : inkSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(active ? macBlue.opacity(0.10) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func segItem(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.system(size: 11, weight: selected ? .semibold : .regular))
            .foregroundStyle(inkPrimary)
            .padding(.horizontal, 11)
            .padding(.vertical, 3.5)
            .background(selected ? Color.white : Color.clear)
            .shadow(color: selected ? Color.black.opacity(0.08) : .clear, radius: 1.5, y: 0.5)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func popStat(_ val: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(val)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(inkPrimary)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(inkSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func provDot(_ label: String) -> some View {
        HStack(spacing: 3.5) {
            Circle().fill(emerald).frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(inkPrimary)
        }
    }

    private func popKeyRow(name: String, stats: String, progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Circle().fill(emerald).frame(width: 6, height: 6)
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(inkPrimary)
                Spacer()
                Text(stats)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(inkSecondary)
            }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.065)).frame(height: 4)
                Capsule().fill(macBlue).frame(width: 280 * progress, height: 4)
            }
        }
        .padding(.horizontal, 6)
    }
}

@MainActor
func renderPNG<V: View>(_ view: V, scale: CGFloat = 2.0, to path: String) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = scale
    renderer.isOpaque = true
    guard let cgImage = renderer.cgImage else {
        fputs("Failed to render \(path)\n", stderr)
        exit(1)
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed PNG encoding \(path)\n", stderr)
        exit(1)
    }
    try! png.write(to: URL(fileURLWithPath: path))
    print("Wrote \(path)")
}

await MainActor.run {
    let logoRenderer = ImageRenderer(content: LogoGlyph(size: 176).padding(12))
    logoRenderer.scale = 2.0
    if let cg = logoRenderer.cgImage,
       let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
        try! png.write(to: URL(fileURLWithPath: "\(docsDir)/logo.png"))
        print("Wrote \(docsDir)/logo.png")
    }
    renderPNG(HeroShowcaseView(), scale: 2.0, to: "\(docsDir)/hero.png")
}
