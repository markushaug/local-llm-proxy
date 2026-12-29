import AppKit
import Foundation
import SwiftUI

// Generates studio-quality README images (`docs/logo.png` and `docs/hero.png`)
// using SwiftUI `ImageRenderer` with zero personal data.

let repoRoot: String = {
    let script = CommandLine.arguments[0]
    let full = URL(fileURLWithPath: script).standardizedFileURL.path
    let macosDir = (full as NSString).deletingLastPathComponent
    return (macosDir as NSString).deletingLastPathComponent
}()

let docsDir = "\(repoRoot)/docs"
try FileManager.default.createDirectory(atPath: docsDir, withIntermediateDirectories: true)

// MARK: - Palette

let canvasTop    = Color(red: 0.043, green: 0.063, blue: 0.102)
let canvasBottom = Color(red: 0.024, green: 0.035, blue: 0.059)
let accentBlue   = Color(red: 0.18, green: 0.52, blue: 0.98)
let emerald      = Color(red: 0.13, green: 0.77, blue: 0.48)
let amber        = Color(red: 0.96, green: 0.65, blue: 0.20)
let winSurface   = Color(red: 0.105, green: 0.118, blue: 0.148)
let groupSurface = Color(red: 0.142, green: 0.160, blue: 0.198)
let popSurface   = Color(red: 0.118, green: 0.133, blue: 0.168)
let subtleBorder = Color.white.opacity(0.09)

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
            Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 11, height: 11)
            Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 11, height: 11)
            Circle().fill(Color.white.opacity(0.18)).frame(width: 11, height: 11)
        }
    }
}

struct SwitchView: View {
    let on: Bool
    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule()
                .fill(on ? accentBlue : Color.white.opacity(0.15))
                .frame(width: 32, height: 18)
            Circle()
                .fill(Color.white)
                .frame(width: 14, height: 14)
                .padding(.horizontal, 2)
        }
    }
}

struct HeroShowcaseView: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [canvasTop, canvasBottom], startPoint: .topLeading, endPoint: .bottomTrailing)

            Circle()
                .fill(accentBlue.opacity(0.16))
                .frame(width: 620, height: 620)
                .blur(radius: 130)
                .offset(x: -320, y: -150)

            Circle()
                .fill(emerald.opacity(0.13))
                .frame(width: 560, height: 560)
                .blur(radius: 130)
                .offset(x: 360, y: 180)

            VStack(spacing: 24) {
                HStack(alignment: .top, spacing: 26) {
                    settingsWindow
                        .frame(width: 730)

                    menuBarPopover
                        .frame(width: 330)
                        .padding(.top, 14)
                }

                HStack(spacing: 14) {
                    trustPill(dot: emerald, text: "100% Local (127.0.0.1)")
                    trustPill(dot: nil, text: "macOS Keychain Secrets")
                    trustPill(dot: nil, text: "<0.2ms PII & Secret Shield")
                    trustPill(dot: nil, text: "Virtual Tokens, Quotas & Cost")
                    trustPill(dot: nil, text: "HTTP / SOCKS5 IP Tunnel")
                }
            }
            .padding(38)
        }
        .frame(width: 1200, height: 640)
        .environment(\.colorScheme, .dark)
    }

    private func trustPill(dot: Color?, text: String) -> some View {
        HStack(spacing: 7) {
            if let dot {
                Circle().fill(dot).frame(width: 7, height: 7)
            }
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.86))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.06))
        .overlay(Capsule().strokeBorder(subtleBorder, lineWidth: 1))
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
                HStack(spacing: 22) {
                    toolbarTab("Keys", symbol: "key.horizontal", active: false)
                    toolbarTab("Providers", symbol: "server.rack", active: false)
                    toolbarTab("Privacy", symbol: "shield.lefthalf.filled", active: true)
                    toolbarTab("Log", symbol: "waveform.path.ecg", active: false)
                    toolbarTab("About", symbol: "info.circle", active: false)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.03))

            Divider().overlay(subtleBorder)

            // Grouped Form Content
            VStack(alignment: .leading, spacing: 14) {
                // Group 1: Privacy Shield Controls
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(accentBlue.opacity(0.18))
                                .frame(width: 30, height: 30)
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(accentBlue)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Local Privacy Shield")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("148 masked · 3 secret leaks blocked")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 0) {
                            segItem("Off", selected: false)
                            segItem("Standard", selected: false)
                            segItem("Strict", selected: true)
                        }
                        .background(Color.black.opacity(0.28))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                        Text("config.yaml…")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .padding(12)

                    Divider().overlay(subtleBorder)
                    formRow("API Keys & Secrets", badge: "Block Outbound Request", badgeColor: amber)
                    Divider().overlay(subtleBorder)
                    toggleRow("Mask PII & Rehydrate Responses (Email, IBAN, Card, Phone, IP)", on: true)
                    Divider().overlay(subtleBorder)
                    toggleRow("Mask Local macOS Paths (/Users/… → /Users/user_1)", on: true)
                    Divider().overlay(subtleBorder)
                    toggleRow("On-Device Name & Address NER (Apple NaturalLanguage)", on: true)
                    Divider().overlay(subtleBorder)
                    toggleRow("Scrub SDK Fingerprint Headers & Request Zero-Retention", on: true)
                }
                .background(groupSurface)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(subtleBorder, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                // Group 2: Live Local Test
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Live Local Test")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("4 detected · 0.14ms")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(emerald)
                        Text("Would Block (secret)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(amber)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 1.5)
                            .background(amber.opacity(0.14))
                            .clipShape(Capsule())
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(verbatim: "IN")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, alignment: .leading)
                            Text(verbatim: "Email alice@acmebank.de from /Users/alice/repo key sk-proj-8f92… IBAN DE89370400440532013000")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.86))
                                .lineLimit(1)
                        }
                        Divider().overlay(subtleBorder)
                        HStack(spacing: 6) {
                            Text(verbatim: "OUT")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(emerald)
                                .frame(width: 28, alignment: .leading)
                            Text(verbatim: "Email user_1@anon.local from /Users/user_1/repo key [REDACTED_SECRET_1] IBAN DE00ANON00000000000001")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(emerald)
                                .lineLimit(1)
                        }
                    }
                    .padding(10)
                    .background(Color.black.opacity(0.26))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .padding(12)
                .background(groupSurface)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(subtleBorder, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(18)
        }
        .background(winSurface)
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .shadow(color: Color.black.opacity(0.55), radius: 28, y: 14)
    }

    private var menuBarPopover: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(emerald.opacity(0.24)).frame(width: 15, height: 15)
                    Circle().fill(emerald).frame(width: 8.5, height: 8.5)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Local LLM Proxy")
                        .font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 4) {
                        Text("127.0.0.1:8787/v1")
                            .font(.system(size: 10.5, design: .monospaced))
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 9))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.07))
                    .clipShape(Capsule())
                }
                Spacer()
                Text("Stop")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .padding(14)

            Divider().overlay(subtleBorder)

            HStack(spacing: 0) {
                popStat("1,420", "Requests")
                Divider().overlay(subtleBorder).frame(height: 28)
                popStat("842k", "Tokens")
                Divider().overlay(subtleBorder).frame(height: 28)
                popStat("$1.84", "Cost")
            }
            .padding(.vertical, 11)

            HStack(spacing: 8) {
                provDot("Gemini", on: true)
                provDot("Claude", on: true)
                provDot("OpenAI", on: true)
                provDot("Groq", on: true)
                Spacer()
                HStack(spacing: 3) {
                    Image(systemName: "shield.lefthalf.filled").font(.system(size: 9.5))
                    Text("Shield").font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(emerald)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Divider().overlay(subtleBorder)

            VStack(spacing: 8) {
                popKeyRow(name: "claude-code", stats: "812 req · $1.12", progress: 0.54)
                popKeyRow(name: "cursor-ide", stats: "496 req · $0.58", progress: 0.31)
                popKeyRow(name: "local-agent", stats: "112 req · $0.14", progress: nil)
            }
            .padding(12)

            Divider().overlay(subtleBorder)

            HStack {
                Text("Settings…  ⌘,")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Quit  ⌘Q")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(popSurface)
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .shadow(color: Color.black.opacity(0.50), radius: 24, y: 12)
    }

    private func toolbarTab(_ label: String, symbol: String, active: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? accentBlue : Color.white.opacity(0.62))
            Text(label)
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.62))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(active ? Color.white.opacity(0.09) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func segItem(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.system(size: 11, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.white : Color.white.opacity(0.68))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(selected ? accentBlue : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func formRow(_ title: String, badge: String, badgeColor: Color) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
            Spacer()
            Text(badge)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(badgeColor.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
    }

    private func toggleRow(_ title: String, on: Bool) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5))
            Spacer()
            SwitchView(on: on)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
    }

    private func popStat(_ val: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(val)
                .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func provDot(_ label: String, on: Bool) -> some View {
        HStack(spacing: 3.5) {
            Circle().fill(on ? emerald : Color.white.opacity(0.25)).frame(width: 5.5, height: 5.5)
            Text(label).font(.system(size: 10.5, weight: .medium))
        }
    }

    private func popKeyRow(name: String, stats: String, progress: Double?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Circle().fill(emerald).frame(width: 6, height: 6)
                Text(name).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(stats).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
            if let p = progress {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.09)).frame(height: 4)
                    Capsule().fill(accentBlue).frame(width: 280 * p, height: 4)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

@MainActor
func renderPNG<V: View>(_ view: V, scale: CGFloat = 2.0, to path: String) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = scale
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
    renderPNG(LogoGlyph(size: 176).padding(12), scale: 2.0, to: "\(docsDir)/logo.png")
    renderPNG(HeroShowcaseView(), scale: 2.0, to: "\(docsDir)/hero.png")
}
