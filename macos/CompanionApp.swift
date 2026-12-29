import AppKit
import CryptoKit
import Foundation
import SwiftUI

// MARK: - Metadata & Formatting

enum AppMeta {
    static let name = "Local LLM Proxy"
    static let version = "0.1.0"
    static let author = "Markus Haug"
    static let websiteDisplay = "haugmarkus.com"
    static let websiteURL = URL(string: "https://haugmarkus.com")!
    static let handleDisplay = "@markushaug_"
    static let handleURL = URL(string: "https://x.com/markushaug_")!
    static let copyright = "MIT License · © 2026 Markus Haug"
}

enum Fmt {
    static func compact(_ n: Int) -> String {
        if n >= 1_000_000 {
            let v = Double(n) / 1_000_000.0
            return String(format: v >= 10 ? "%.0fM" : "%.1fM", v).replacingOccurrences(of: ".0M", with: "M")
        }
        if n >= 10_000 {
            let v = Double(n) / 1_000.0
            return String(format: "%.1fk", v).replacingOccurrences(of: ".0k", with: "k")
        }
        if n >= 1_000 {
            let v = Double(n) / 1_000.0
            return String(format: "%.2fk", v)
                .replacingOccurrences(of: "00k", with: "k")
                .replacingOccurrences(of: "0k", with: "k")
                .replacingOccurrences(of: ".k", with: "k")
        }
        return "\(n)"
    }

    static func exact(_ n: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal)
    }

    static func usd(_ amount: Double) -> String {
        if amount <= 0 { return "$0.00" }
        if amount < 0.0001 { return "<$0.0001" }
        if amount < 0.01 { return String(format: "$%.4f", amount) }
        return String(format: "$%.2f", amount)
    }

    static func shortProvider(_ id: String) -> String {
        switch id {
        case "anthropic": return "Claude"
        case "gemini": return "Gemini"
        case "openai": return "OpenAI"
        default: return id
        }
    }

    static func providerSymbol(_ id: String) -> String {
        switch id {
        case "gemini": return "sparkles"
        case "anthropic": return "text.bubble"
        case "openai": return "circle.hexagongrid"
        case "ollama", "lmstudio": return "desktopcomputer"
        default: return "point.3.connected.trianglepath.dotted"
        }
    }

    static func clock(_ iso: String) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
        guard let date else { return String(iso.prefix(8)) }
        let out = DateFormatter()
        out.dateFormat = "HH:mm:ss"
        return out.string(from: date)
    }
}

// MARK: - Vector Menu Bar & App Emblem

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

// MARK: - Models

struct ProviderItem: Identifiable, Codable {
    let id: String
    var label: String
    var baseUrl: String
    var protocolType: String?
    var builtIn: Bool?
    var configured: Bool
    var keyHint: String?
    var updatedAt: String?
    var usage: ProviderUsage?

    var isBuiltIn: Bool {
        builtIn ?? ["gemini", "anthropic", "openai"].contains(id)
    }

    enum CodingKeys: String, CodingKey {
        case id, label, baseUrl, builtIn, configured, keyHint, updatedAt, usage
        case protocolType = "protocol"
    }
}

struct QuotaInfo: Codable {
    var maxRequests: Int?
    var maxTokens: Int?
}

struct ProviderUsage: Codable {
    var requests: Int
    var inputTokens: Int
    var outputTokens: Int
    var totalTokens: Int
    var costUsd: Double?
}

struct UsageInfo: Codable {
    var requests: Int
    var inputTokens: Int
    var outputTokens: Int
    var totalTokens: Int
    var costUsd: Double?
    var lastUsedAt: String?
    var byProvider: [String: ProviderUsage]?
}

struct VirtualKeyItem: Identifiable, Codable {
    let id: String
    var name: String
    var tokenPrefix: String
    var tokenHash: String?
    var allowedProviders: [String]
    var revoked: Bool
    var quota: QuotaInfo
    var usage: UsageInfo
    var createdAt: String
}

struct ActivityItem: Identifiable, Codable {
    let id: String
    var ts: String
    var method: String
    var path: String
    var provider: String?
    var mode: String?
    var upstreamUrl: String?
    var model: String?
    var keyId: String?
    var keyName: String?
    var status: Int
    var durationMs: Int
    var stream: Bool?
    var inputTokens: Int
    var outputTokens: Int
    var totalTokens: Int
    var costUsd: Double?
    var quotaRequests: String?
    var quotaTokens: String?
    var error: String?
}

struct ProviderModelItem: Identifiable, Codable {
    let id: String
    var displayName: String?
    var inputTokenLimit: Int?
    var outputTokenLimit: Int?
}

struct ProviderModelsResponse: Codable {
    var ok: Bool
    var provider: String
    var count: Int
    var durationMs: Int
    var models: [ProviderModelItem]
    var error: String?
}

struct ProviderTestResult: Codable {
    var ok: Bool
    var status: Int
    var durationMs: Int
    var modelCount: Int
    var message: String
}

struct OutboundProxyInfo: Codable {
    var enabled: Bool
    var configured: Bool
    var urlHint: String?
    var updatedAt: String?
}

struct OutboundProxyTestResult: Codable {
    var ok: Bool
    var ip: String?
    var durationMs: Int?
    var error: String?
}

struct DiskOutboundProxy: Codable {
    var enabled: Bool?
    var urlHint: String?
    var updatedAt: String?
}

struct DiskProviderRecord: Codable {
    var id: String
    var label: String
    var baseUrl: String
    var protocolType: String?
    var builtIn: Bool?
    var keyHint: String?
    var updatedAt: String?
    var usage: ProviderUsage?

    enum CodingKeys: String, CodingKey {
        case id, label, baseUrl, builtIn, keyHint, updatedAt, usage
        case protocolType = "protocol"
    }
}

struct DiskState: Codable {
    var version: Int
    var providers: [String: DiskProviderRecord]
    var outboundProxy: DiskOutboundProxy?
    var virtualKeys: [VirtualKeyItem]
}

struct RuntimeInfo: Codable {
    var nodePath: String
    var projectDir: String
    var serverPath: String
    var cliPath: String?
}

struct PidInfo: Codable {
    var pid: Int32
    var port: Int
}

struct IPCStateResponse: Codable {
    var pid: Int?
    var providers: [ProviderItem]
    var outboundProxy: OutboundProxyInfo?
    var virtualKeys: [VirtualKeyItem]
    var recentActivity: [ActivityItem]?
}

struct IPCMintResponse: Codable {
    var token: String
    var key: VirtualKeyItem
}

enum ConfigPane: String, CaseIterable, Identifiable {
    case keys = "Keys"
    case providers = "Providers"
    case log = "Log"
    case about = "About"

    var id: String { rawValue }

    var toolbarID: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("llmp.pane.\(rawValue.lowercased())")
    }

    var symbol: String {
        switch self {
        case .keys: return "key.horizontal"
        case .providers: return "server.rack"
        case .log: return "waveform.path.ecg"
        case .about: return "info.circle"
        }
    }

    static func from(toolbarID: NSToolbarItem.Identifier) -> ConfigPane? {
        allCases.first { $0.toolbarID == toolbarID }
    }
}

// MARK: - Keychain Helper (/usr/bin/security)

enum KeychainCLI {
    static let service = "local-llm-proxy"

    private static func escapeArg(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    static func hasSecret(provider: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["find-generic-password", "-s", service, "-a", "provider:\(provider)"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    static func setSecret(provider: String, secret: String) throws {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "LLMP", code: 1, userInfo: [NSLocalizedDescriptionKey: "Key is empty"])
        }
        let cmd = "add-generic-password -U -s \(escapeArg(service)) -a \(escapeArg("provider:\(provider)")) -w \(escapeArg(trimmed))\n"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["-i"]
        let inPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        if let data = cmd.data(using: .utf8) {
            inPipe.fileHandleForWriting.write(data)
        }
        try? inPipe.fileHandleForWriting.close()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw NSError(domain: "LLMP", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "Keychain write failed"])
        }
    }

    static func deleteSecret(provider: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["delete-generic-password", "-s", service, "-a", "provider:\(provider)"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }

    static func maskSecret(_ s: String) -> String {
        if s.count <= 8 { return "••••" }
        return "\(s.prefix(4))…\(s.suffix(4))"
    }
}

// MARK: - ViewModel

@MainActor
final class CompanionViewModel: ObservableObject {
    @Published var proxyRunning = false
    @Published var proxyPort = 8787
    @Published var proxyPid: Int? = nil
    @Published var providers: [ProviderItem] = []
    @Published var outboundProxy = OutboundProxyInfo(enabled: false, configured: false, urlHint: nil, updatedAt: nil)
    @Published var outboundProxyTestStatus: String? = nil
    @Published var virtualKeys: [VirtualKeyItem] = []
    @Published var activity: [ActivityItem] = []
    @Published var providerTests: [String: String] = [:]
    @Published var statusBanner: String? = nil
    @Published var mintedToken: String? = nil
    @Published var selectedPane: ConfigPane = .keys
    @Published var isBusy = false
    @Published var startAtLogin = false
    @Published var copiedUrlFeedback = false

    let dataDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local-llm-proxy")
    private let launchAgentURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/local.llmp.companion.plist")
    private var pollTimer: Timer?
    private var activeSurfaces = 0

    init() {
        startAtLogin = FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    static let providerOrder = ["gemini", "anthropic", "openai"]
    static let defaultProviders: [String: (label: String, url: String)] = [
        "openai": ("OpenAI", "https://api.openai.com"),
        "anthropic": ("Claude", "https://api.anthropic.com"),
        "gemini": ("Gemini", "https://generativelanguage.googleapis.com")
    ]

    var onRunningChanged: ((Bool) -> Void)?
    var onOpenPanelRequested: ((ConfigPane?) -> Void)?

    var totalRequests: Int {
        virtualKeys.reduce(0) { $0 + $1.usage.requests }
    }

    var totalTokens: Int {
        virtualKeys.reduce(0) { $0 + $1.usage.totalTokens }
    }

    var totalCostUsd: Double {
        virtualKeys.reduce(0.0) { $0 + ($1.usage.costUsd ?? 0.0) }
    }

    var configuredProviderCount: Int {
        providers.filter(\.configured).count
    }

    var baseEndpointUrl: String {
        "http://127.0.0.1:\(proxyPort)/v1"
    }

    func providerDisplayName(_ id: String) -> String {
        if let found = providers.first(where: { $0.id == id }), !found.label.isEmpty {
            return found.label
        }
        return Fmt.shortProvider(id)
    }

    func copyEndpointUrl() {
        copyToClipboard(baseEndpointUrl)
        copiedUrlFeedback = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copiedUrlFeedback = false
        }
    }

    func setStartAtLogin(_ enabled: Bool) {
        if enabled {
            guard let execPath = Bundle.main.executablePath else { return }
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
              <key>Label</key>
              <string>local.llmp.companion</string>
              <key>ProgramArguments</key>
              <array>
                <string>\(execPath)</string>
                <string>--login</string>
              </array>
              <key>RunAtLoad</key>
              <true/>
            </dict>
            </plist>
            """
            do {
                try FileManager.default.createDirectory(
                    at: launchAgentURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try plist.write(to: launchAgentURL, atomically: true, encoding: .utf8)
                startAtLogin = true
            } catch {
                startAtLogin = false
                flash(error.localizedDescription)
            }
        } else {
            try? FileManager.default.removeItem(at: launchAgentURL)
            startAtLogin = false
        }
    }

    func fetchModels(providerId: String) async -> ProviderModelsResponse {
        if !proxyRunning {
            return ProviderModelsResponse(
                ok: false,
                provider: providerId,
                count: 0,
                durationMs: 0,
                models: [],
                error: "Start the proxy first to fetch models"
            )
        }
        if let (code, data) = try? await ipcRequest(path: "/_llmp/providers/\(providerId)/models", method: "GET", timeout: 10.0),
           code == 200,
           let decoded = try? JSONDecoder().decode(ProviderModelsResponse.self, from: data) {
            return decoded
        }
        return ProviderModelsResponse(
            ok: false,
            provider: providerId,
            count: 0,
            durationMs: 0,
            models: [],
            error: "Failed to fetch models"
        )
    }

    func surfaceOpened() {
        activeSurfaces += 1
        Task { await refresh() }
        if pollTimer == nil {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    await self?.refresh()
                }
            }
        }
    }

    func surfaceClosed() {
        activeSurfaces = max(0, activeSurfaces - 1)
        if activeSurfaces == 0 {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    func openPanel(_ pane: ConfigPane? = nil) {
        if let pane { selectedPane = pane }
        onOpenPanelRequested?(pane)
    }

    func flash(_ msg: String) {
        statusBanner = msg
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if statusBanner == msg {
                statusBanner = nil
            }
        }
    }

    private func readAdminToken() -> String? {
        let tokenURL = dataDir.appendingPathComponent("admin.token")
        guard let raw = try? String(contentsOf: tokenURL, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func detectPort() -> Int {
        let pidURL = dataDir.appendingPathComponent("proxy.pid")
        if let data = try? Data(contentsOf: pidURL),
           let info = try? JSONDecoder().decode(PidInfo.self, from: data),
           info.port > 0 {
            return info.port
        }
        return 8787
    }

    private func ipcRequest(path: String, method: String = "GET", body: [String: Any]? = nil, timeout: TimeInterval = 2.0) async throws -> (Int, Data) {
        let port = detectPort()
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        if let token = readAdminToken() {
            req.setValue(token, forHTTPHeaderField: "x-llmp-admin")
        }
        if let body = body {
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, res) = try await URLSession.shared.data(for: req)
        let code = (res as? HTTPURLResponse)?.statusCode ?? 500
        return (code, data)
    }

    func refresh() async {
        let port = detectPort()
        proxyPort = port
        startAtLogin = FileManager.default.fileExists(atPath: launchAgentURL.path)

        if let (code, data) = try? await ipcRequest(path: "/_llmp/state"),
           code == 200,
           let decoded = try? JSONDecoder().decode(IPCStateResponse.self, from: data) {
            setRunning(true, pid: decoded.pid)
            providers = sortProviders(decoded.providers)
            if let op = decoded.outboundProxy {
                outboundProxy = op
            }
            virtualKeys = decoded.virtualKeys
            activity = Array((decoded.recentActivity ?? []).reversed())
            return
        }

        if let url = URL(string: "http://127.0.0.1:\(port)/health"),
           let (_, res) = try? await URLSession.shared.data(from: url),
           (res as? HTTPURLResponse)?.statusCode == 200 {
            setRunning(true, pid: nil)
        } else {
            setRunning(false, pid: nil)
        }

        loadOfflineDiskState()
    }

    private func setRunning(_ running: Bool, pid: Int?) {
        let changed = (proxyRunning != running)
        proxyRunning = running
        proxyPid = pid
        if changed {
            onRunningChanged?(running)
        }
    }

    private func sortProviders(_ list: [ProviderItem]) -> [ProviderItem] {
        let builtIns = CompanionViewModel.providerOrder.compactMap { id in
            list.first(where: { $0.id == id })
        }
        let customs = list
            .filter { !CompanionViewModel.providerOrder.contains($0.id) }
            .sorted { $0.id < $1.id }
        return builtIns + customs
    }

    // MARK: - Offline Disk Fallback

    private func loadDiskStateStruct() -> DiskState {
        let stateURL = dataDir.appendingPathComponent("state.json")
        var defaultMap: [String: DiskProviderRecord] = [:]
        for (id, def) in CompanionViewModel.defaultProviders {
            defaultMap[id] = DiskProviderRecord(id: id, label: def.label, baseUrl: def.url, protocolType: id, builtIn: true, keyHint: nil, updatedAt: nil)
        }
        guard let data = try? Data(contentsOf: stateURL),
              var decoded = try? JSONDecoder().decode(DiskState.self, from: data) else {
            return DiskState(version: 1, providers: defaultMap, outboundProxy: nil, virtualKeys: [])
        }
        for (id, def) in defaultMap where decoded.providers[id] == nil {
            decoded.providers[id] = def
        }
        return decoded
    }

    private func saveDiskStateStruct(_ disk: DiskState) throws {
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stateURL = dataDir.appendingPathComponent("state.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(disk)
        try data.write(to: stateURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
    }

    private func loadOfflineDiskState() {
        let disk = loadDiskStateStruct()
        var items: [ProviderItem] = CompanionViewModel.providerOrder.map { id in
            let rec = disk.providers[id]
            let def = CompanionViewModel.defaultProviders[id]!
            let configured = KeychainCLI.hasSecret(provider: id)
            return ProviderItem(
                id: id,
                label: def.label,
                baseUrl: rec?.baseUrl ?? def.url,
                protocolType: id,
                builtIn: true,
                configured: configured,
                keyHint: configured ? rec?.keyHint : nil,
                updatedAt: rec?.updatedAt,
                usage: rec?.usage
            )
        }
        let customIds = disk.providers.keys
            .filter { !CompanionViewModel.providerOrder.contains($0) }
            .sorted()
        for id in customIds {
            guard let rec = disk.providers[id] else { continue }
            let configured = KeychainCLI.hasSecret(provider: id)
            items.append(
                ProviderItem(
                    id: id,
                    label: rec.label.isEmpty ? id : rec.label,
                    baseUrl: rec.baseUrl,
                    protocolType: rec.protocolType ?? "openai",
                    builtIn: false,
                    configured: configured,
                    keyHint: configured ? rec.keyHint : nil,
                    updatedAt: rec.updatedAt,
                    usage: rec.usage
                )
            )
        }
        providers = items
        virtualKeys = disk.virtualKeys
        let opConfigured = KeychainCLI.hasSecret(provider: "outbound-proxy")
        outboundProxy = OutboundProxyInfo(
            enabled: opConfigured && (disk.outboundProxy?.enabled ?? false),
            configured: opConfigured,
            urlHint: opConfigured ? disk.outboundProxy?.urlHint : nil,
            updatedAt: disk.outboundProxy?.updatedAt
        )

        let actURL = dataDir.appendingPathComponent("activity.jsonl")
        if let raw = try? String(contentsOf: actURL, encoding: .utf8) {
            let items = raw
                .split(separator: "\n")
                .suffix(50)
                .compactMap { line -> ActivityItem? in
                    guard let d = line.data(using: .utf8) else { return nil }
                    return try? JSONDecoder().decode(ActivityItem.self, from: d)
                }
            activity = Array(items.reversed())
        }
    }

    // MARK: - Actions

    func saveProviderKey(id: String, rawKey: String) async {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            flash("Clipboard is empty")
            return
        }
        providerTests[id] = nil
        if proxyRunning,
           let (code, _) = try? await ipcRequest(path: "/_llmp/providers/\(id)", method: "PUT", body: ["apiKey": trimmed]),
           code == 200 {
            flash("Saved to Keychain")
            await refresh()
            return
        }
        do {
            try KeychainCLI.setSecret(provider: id, secret: trimmed)
            var disk = loadDiskStateStruct()
            var rec: DiskProviderRecord
            if let existing = disk.providers[id] {
                rec = existing
            } else if let def = CompanionViewModel.defaultProviders[id] {
                rec = DiskProviderRecord(id: id, label: def.label, baseUrl: def.url, protocolType: id, builtIn: true, keyHint: nil, updatedAt: nil)
            } else {
                flash("Configure Base URL first")
                return
            }
            rec.keyHint = trimmed == "local" ? "local" : KeychainCLI.maskSecret(trimmed)
            rec.updatedAt = ISO8601DateFormatter().string(from: Date())
            disk.providers[id] = rec
            try saveDiskStateStruct(disk)
            flash("Saved to Keychain")
            await refresh()
        } catch {
            flash(error.localizedDescription)
        }
    }

    func saveCustomProvider(id: String, label: String, baseUrl: String, protocolType: String, rawKey: String?) async -> String? {
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUrl = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)

        guard !cleanId.isEmpty else { return "Provider ID is required" }
        guard cleanId.range(of: "^[a-z0-9][a-z0-9_-]{0,31}$", options: .regularExpression) != nil else {
            return "ID must use lowercase letters, numbers, - or _"
        }
        guard !cleanUrl.isEmpty, let parsed = URL(string: cleanUrl),
              let scheme = parsed.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              parsed.host != nil else {
            return "Enter a valid http:// or https:// Base URL"
        }

        let isLocal = ["127.0.0.1", "localhost", "::1"].contains(parsed.host?.lowercased() ?? "")
        let trimmedKey = rawKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        var effectiveKey = trimmedKey
        if (effectiveKey == nil || effectiveKey!.isEmpty), isLocal, !KeychainCLI.hasSecret(provider: cleanId) {
            effectiveKey = "local"
        }

        providerTests[cleanId] = nil

        if proxyRunning {
            var payload: [String: Any] = [
                "id": cleanId,
                "label": cleanLabel.isEmpty ? cleanId : cleanLabel,
                "baseUrl": cleanUrl,
                "protocol": protocolType
            ]
            if let k = effectiveKey, !k.isEmpty {
                payload["apiKey"] = k
            }
            if let (code, data) = try? await ipcRequest(path: "/_llmp/providers/\(cleanId)", method: "PUT", body: payload) {
                if code == 200 {
                    await refresh()
                    return nil
                }
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let err = obj["error"] as? String {
                    return err
                }
            }
        }

        do {
            var hint: String? = nil
            if let k = effectiveKey, !k.isEmpty {
                try KeychainCLI.setSecret(provider: cleanId, secret: k)
                hint = (k == "local") ? "local" : KeychainCLI.maskSecret(k)
            } else if !KeychainCLI.hasSecret(provider: cleanId) {
                return "API Key is required"
            }

            var disk = loadDiskStateStruct()
            let prev = disk.providers[cleanId]
            disk.providers[cleanId] = DiskProviderRecord(
                id: cleanId,
                label: cleanLabel.isEmpty ? cleanId : cleanLabel,
                baseUrl: cleanUrl,
                protocolType: protocolType,
                builtIn: CompanionViewModel.providerOrder.contains(cleanId),
                keyHint: hint ?? prev?.keyHint,
                updatedAt: ISO8601DateFormatter().string(from: Date()),
                usage: prev?.usage
            )
            try saveDiskStateStruct(disk)
            await refresh()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func removeProviderKey(id: String) async {
        providerTests[id] = nil
        if proxyRunning,
           let (code, _) = try? await ipcRequest(path: "/_llmp/providers/\(id)", method: "DELETE"),
           code == 200 {
            await refresh()
            return
        }
        KeychainCLI.deleteSecret(provider: id)
        var disk = loadDiskStateStruct()
        if CompanionViewModel.providerOrder.contains(id) {
            disk.providers[id]?.keyHint = nil
        } else {
            disk.providers.removeValue(forKey: id)
        }
        try? saveDiskStateStruct(disk)
        await refresh()
    }

    func saveOutboundProxy(rawUrl: String) async {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            flash("Proxy URL is empty")
            return
        }
        outboundProxyTestStatus = nil
        if proxyRunning,
           let (code, _) = try? await ipcRequest(path: "/_llmp/outbound-proxy", method: "PUT", body: ["url": trimmed, "enabled": true]),
           code == 200 {
            await refresh()
            return
        }
        let withScheme = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let parsed = URL(string: withScheme), let host = parsed.host, !host.isEmpty else {
            flash("Invalid proxy URL")
            return
        }
        let scheme = parsed.scheme ?? "http"
        let port = parsed.port ?? (scheme == "https" ? 443 : (scheme.hasPrefix("socks5") ? 1080 : 8080))
        let hasAuth = (parsed.user != nil || parsed.password != nil)
        let hint = "\(scheme)://\(hasAuth ? "•••@" : "")\(host):\(port)"

        do {
            try KeychainCLI.setSecret(provider: "outbound-proxy", secret: withScheme)
            var disk = loadDiskStateStruct()
            disk.outboundProxy = DiskOutboundProxy(
                enabled: true,
                urlHint: hint,
                updatedAt: ISO8601DateFormatter().string(from: Date())
            )
            try saveDiskStateStruct(disk)
            await refresh()
        } catch {
            flash(error.localizedDescription)
        }
    }

    func setOutboundProxyEnabled(_ enabled: Bool) async {
        if proxyRunning,
           let (code, _) = try? await ipcRequest(path: "/_llmp/outbound-proxy", method: "PUT", body: ["enabled": enabled]),
           code == 200 {
            await refresh()
            return
        }
        var disk = loadDiskStateStruct()
        var op = disk.outboundProxy ?? DiskOutboundProxy(enabled: false, urlHint: nil, updatedAt: nil)
        op.enabled = enabled
        op.updatedAt = ISO8601DateFormatter().string(from: Date())
        disk.outboundProxy = op
        try? saveDiskStateStruct(disk)
        await refresh()
    }

    func removeOutboundProxy() async {
        outboundProxyTestStatus = nil
        if proxyRunning,
           let (code, _) = try? await ipcRequest(path: "/_llmp/outbound-proxy", method: "DELETE"),
           code == 200 {
            await refresh()
            return
        }
        KeychainCLI.deleteSecret(provider: "outbound-proxy")
        var disk = loadDiskStateStruct()
        disk.outboundProxy = DiskOutboundProxy(enabled: false, urlHint: nil, updatedAt: nil)
        try? saveDiskStateStruct(disk)
        await refresh()
    }

    func testOutboundProxy() async {
        outboundProxyTestStatus = "Testing…"
        if !proxyRunning {
            outboundProxyTestStatus = "Proxy stopped"
            return
        }
        if let (code, data) = try? await ipcRequest(path: "/_llmp/outbound-proxy/test", method: "POST", timeout: 10.0),
           code == 200,
           let res = try? JSONDecoder().decode(OutboundProxyTestResult.self, from: data) {
            if res.ok, let ip = res.ip {
                let ms = res.durationMs.map { " · \($0)ms" } ?? ""
                outboundProxyTestStatus = "\(ip)\(ms)"
            } else {
                outboundProxyTestStatus = res.error ?? "Failed"
            }
        } else {
            outboundProxyTestStatus = "Test failed"
        }
    }

    func testProvider(id: String) async {
        providerTests[id] = "Testing…"
        if !proxyRunning {
            providerTests[id] = "Proxy stopped"
            return
        }
        if let (code, data) = try? await ipcRequest(path: "/_llmp/providers/\(id)/test", method: "POST", timeout: 8.0),
           code == 200,
           let res = try? JSONDecoder().decode(ProviderTestResult.self, from: data) {
            providerTests[id] = res.message
        } else {
            providerTests[id] = "Test failed"
        }
    }

    func clearActivity() async {
        if proxyRunning {
            _ = try? await ipcRequest(path: "/_llmp/activity", method: "DELETE")
        }
        let actURL = dataDir.appendingPathComponent("activity.jsonl")
        try? "".write(to: actURL, atomically: true, encoding: .utf8)
        activity = []
    }

    func mintKey(name: String, allowedProviders: [String], maxRequests: Int?, maxTokens: Int?) async {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        let provs = allowedProviders.isEmpty ? CompanionViewModel.providerOrder : allowedProviders

        if proxyRunning {
            var payload: [String: Any] = [
                "name": cleanName,
                "allowedProviders": provs
            ]
            payload["maxRequests"] = maxRequests ?? NSNull()
            payload["maxTokens"] = maxTokens ?? NSNull()
            if let (code, data) = try? await ipcRequest(path: "/_llmp/keys", method: "POST", body: payload),
               code == 201,
               let minted = try? JSONDecoder().decode(IPCMintResponse.self, from: data) {
                copyToClipboard(minted.token)
                mintedToken = minted.token
                await refresh()
                return
            }
        }

        var randomBytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        let hexToken = randomBytes.map { String(format: "%02x", $0) }.joined()
        let token = "llmp_\(hexToken)"

        var idBytes = [UInt8](repeating: 0, count: 6)
        _ = SecRandomCopyBytes(kSecRandomDefault, idBytes.count, &idBytes)
        let keyId = "vk_" + idBytes.map { String(format: "%02x", $0) }.joined()

        let hashDigest = SHA256.hash(data: Data(token.utf8))
        let hashHex = hashDigest.map { String(format: "%02x", $0) }.joined()

        let item = VirtualKeyItem(
            id: keyId,
            name: cleanName,
            tokenPrefix: "\(token.prefix(12))…",
            tokenHash: hashHex,
            allowedProviders: provs,
            revoked: false,
            quota: QuotaInfo(maxRequests: maxRequests, maxTokens: maxTokens),
            usage: UsageInfo(requests: 0, inputTokens: 0, outputTokens: 0, totalTokens: 0, costUsd: 0, lastUsedAt: nil, byProvider: [:]),
            createdAt: ISO8601DateFormatter().string(from: Date())
        )

        var disk = loadDiskStateStruct()
        disk.virtualKeys.insert(item, at: 0)
        try? saveDiskStateStruct(disk)
        copyToClipboard(token)
        mintedToken = token
        await refresh()
    }

    func updateKey(id: String, allowedProviders: [String]? = nil, maxRequests: Int?? = nil, maxTokens: Int?? = nil, revoked: Bool? = nil, resetUsage: Bool = false) async {
        if proxyRunning {
            var payload: [String: Any] = [:]
            if let ap = allowedProviders { payload["allowedProviders"] = ap }
            if let mr = maxRequests { payload["maxRequests"] = mr ?? NSNull() }
            if let mt = maxTokens { payload["maxTokens"] = mt ?? NSNull() }
            if let rev = revoked { payload["revoked"] = rev }
            if resetUsage { payload["resetUsage"] = true }
            if let (code, _) = try? await ipcRequest(path: "/_llmp/keys/\(id)", method: "PATCH", body: payload),
               code == 200 {
                await refresh()
                return
            }
        }

        var disk = loadDiskStateStruct()
        guard let idx = disk.virtualKeys.firstIndex(where: { $0.id == id }) else { return }
        if let ap = allowedProviders, !ap.isEmpty { disk.virtualKeys[idx].allowedProviders = ap }
        if let mr = maxRequests { disk.virtualKeys[idx].quota.maxRequests = mr }
        if let mt = maxTokens { disk.virtualKeys[idx].quota.maxTokens = mt }
        if let rev = revoked { disk.virtualKeys[idx].revoked = rev }
        if resetUsage {
            disk.virtualKeys[idx].usage = UsageInfo(requests: 0, inputTokens: 0, outputTokens: 0, totalTokens: 0, costUsd: 0, lastUsedAt: nil, byProvider: [:])
        }
        try? saveDiskStateStruct(disk)
        await refresh()
    }

    func deleteKey(id: String) async {
        if proxyRunning,
           let (code, _) = try? await ipcRequest(path: "/_llmp/keys/\(id)", method: "DELETE"),
           code == 200 {
            await refresh()
            return
        }
        var disk = loadDiskStateStruct()
        disk.virtualKeys.removeAll(where: { $0.id == id })
        try? saveDiskStateStruct(disk)
        await refresh()
    }

    func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // MARK: - Daemon Start / Stop

    private func discoverNodeBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = []

        if let plistNode = Bundle.main.object(forInfoDictionaryKey: "LLMPNodePath") as? String,
           !plistNode.isEmpty {
            candidates.append(plistNode)
        }

        candidates.append(contentsOf: [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "\(home)/.volta/bin/node",
            "\(home)/.local/share/fnm/aliases/default/bin/node",
            "\(home)/.asdf/shims/node",
            "\(home)/.mise/shims/node"
        ])

        let nvmDir = "\(home)/.nvm/versions/node"
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: nvmDir) {
            let sorted = entries.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending })
            for ver in sorted {
                candidates.append("\(nvmDir)/\(ver)/bin/node")
            }
        }

        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private func resolveRuntime() -> (node: String, server: String)? {
        let runtimeURL = dataDir.appendingPathComponent("runtime.json")
        if let data = try? Data(contentsOf: runtimeURL),
           let info = try? JSONDecoder().decode(RuntimeInfo.self, from: data),
           FileManager.default.isExecutableFile(atPath: info.nodePath),
           FileManager.default.fileExists(atPath: info.serverPath) {
            return (info.nodePath, info.serverPath)
        }

        let bundledServer = Bundle.main.resourceURL?
            .appendingPathComponent("runtime/src/server.mjs").path
        let plistServer = Bundle.main.object(forInfoDictionaryKey: "LLMPServerPath") as? String

        let serverPath: String? = [bundledServer, plistServer]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) })

        guard let server = serverPath, let node = discoverNodeBinary() else {
            return nil
        }
        return (node, server)
    }

    func toggleProxy() async {
        isBusy = true
        defer { isBusy = false }

        if proxyRunning {
            let pidURL = dataDir.appendingPathComponent("proxy.pid")
            var targetPid: Int32? = proxyPid.map { Int32($0) }
            if targetPid == nil,
               let data = try? Data(contentsOf: pidURL),
               let info = try? JSONDecoder().decode(PidInfo.self, from: data) {
                targetPid = info.pid
            }
            if let pid = targetPid {
                kill(pid, SIGTERM)
                for _ in 0..<18 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    if kill(pid, 0) != 0 { break }
                }
            }
            await refresh()
        } else {
            guard let rt = resolveRuntime() else {
                flash("Start once via `llmp start`")
                return
            }
            try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let logURL = dataDir.appendingPathComponent("proxy.log")
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let logHandle = try? FileHandle(forWritingTo: logURL)
            _ = try? logHandle?.seekToEnd()

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: rt.node)
            proc.arguments = [rt.server]
            if let logHandle = logHandle {
                proc.standardOutput = logHandle
                proc.standardError = logHandle
            }
            do {
                try proc.run()
                for _ in 0..<22 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    await refresh()
                    if proxyRunning { return }
                }
            } catch {
                flash(error.localizedDescription)
            }
        }
    }
}

// MARK: - Shared Reusable Native Micro-Components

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
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                .frame(width: size, height: size)
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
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
                Text(vm.proxyRunning ? "127.0.0.1:\(vm.proxyPort)/v1" : "Offline")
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

// MARK: - 1. Menu Bar Popover

struct MenuBarDropdownView: View {
    @ObservedObject var vm: CompanionViewModel
    @ObservedObject private var updater = UpdateChecker.shared

    var body: some View {
        VStack(spacing: 0) {
            // Top Control Header
            HStack(spacing: 10) {
                StatusDot(active: vm.proxyRunning)

                VStack(alignment: .leading, spacing: 3) {
                    Text(AppMeta.name)
                        .font(.system(size: 13, weight: .semibold))
                    EndpointCopyPill(vm: vm)
                }

                Spacer()

                if vm.proxyRunning {
                    Button("Stop") {
                        Task { await vm.toggleProxy() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(vm.isBusy)
                } else {
                    Button("Start") {
                        Task { await vm.toggleProxy() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(vm.isBusy)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            // Metrics Strip
            HStack(spacing: 0) {
                metricColumn(value: Fmt.exact(vm.totalRequests), label: "Requests")
                Divider().frame(height: 28)
                metricColumn(value: Fmt.compact(vm.totalTokens), label: "Tokens")
                Divider().frame(height: 28)
                metricColumn(value: Fmt.usd(vm.totalCostUsd), label: "Cost")
            }
            .padding(.vertical, 11)

            // Active Providers & Tunnel Strip
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(vm.providers) { p in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(p.configured ? Color.green : Color.secondary.opacity(0.28))
                                    .frame(width: 5.5, height: 5.5)
                                Text(p.label)
                                    .font(.system(size: 11, weight: p.configured ? .medium : .regular))
                                    .foregroundStyle(p.configured ? .primary : .tertiary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 4)
                if vm.outboundProxy.enabled {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.swap")
                            .font(.system(size: 9.5))
                        Text("Tunneled")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            // Keys Glance
            if !vm.virtualKeys.isEmpty {
                Divider()
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(vm.virtualKeys) { key in
                            MenuBarKeyRow(key: key) {
                                vm.openPanel(.keys)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 168)
            }

            Divider()

            // Native Menu-Style Action Footer
            HStack(spacing: 4) {
                MenuFooterButton(title: "Settings…", shortcut: "⌘,") {
                    vm.openPanel(.keys)
                }
                if let update = updater.availableUpdate {
                    MenuFooterButton(title: "Update v\(update.version)") {
                        vm.openPanel(.about)
                    }
                }
                Spacer()
                MenuFooterButton(title: "Quit", shortcut: "⌘Q") {
                    NSApplication.shared.terminate(nil)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(width: 320)
    }

    private func metricColumn(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct MenuBarKeyRow: View {
    let key: VirtualKeyItem
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(key.revoked ? Color.secondary.opacity(0.35) : Color.green)
                        .frame(width: 6, height: 6)
                    Text(key.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(key.revoked ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Fmt.exact(key.usage.requests)) req · \(Fmt.usd(key.usage.costUsd ?? 0))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if let maxReq = key.quota.maxRequests, maxReq > 0 {
                    ProgressView(value: min(1.0, Double(key.usage.requests) / Double(maxReq)))
                        .controlSize(.small)
                } else if let maxTok = key.quota.maxTokens, maxTok > 0 {
                    ProgressView(value: min(1.0, Double(key.usage.totalTokens) / Double(maxTok)))
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.07) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct MenuFooterButton: View {
    let title: String
    var shortcut: String? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12))
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.08) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - 2. Fixed-Size Native macOS Settings Window

struct ConfigPanelWindowView: View {
    @ObservedObject var vm: CompanionViewModel

    var body: some View {
        Group {
            switch vm.selectedPane {
            case .keys:
                KeysPaneView(vm: vm)
            case .providers:
                ProvidersPaneView(vm: vm)
            case .log:
                LogPaneView(vm: vm)
            case .about:
                AboutPaneView()
            }
        }
        .frame(width: 620, height: 450)
    }
}

// MARK: - Pane 1: Keys

struct KeysPaneView: View {
    @ObservedObject var vm: CompanionViewModel
    @State private var showMintSheet = false
    @State private var editingQuotaKey: VirtualKeyItem? = nil
    @State private var copiedMinted = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    StatusDot(active: vm.proxyRunning, size: 9)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(vm.proxyRunning ? "Proxy Running" : "Proxy Stopped")
                            .font(.system(size: 13, weight: .semibold))
                        EndpointCopyPill(vm: vm)
                    }

                    Spacer()

                    if vm.proxyRunning {
                        Button("Stop") {
                            Task { await vm.toggleProxy() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(vm.isBusy)
                    } else {
                        Button("Start") {
                            Task { await vm.toggleProxy() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(vm.isBusy)
                    }
                }
                .padding(.vertical, 2)

                HStack(spacing: 0) {
                    summaryMetric(value: Fmt.exact(vm.totalRequests), label: "Requests")
                    Divider().frame(height: 30)
                    summaryMetric(value: Fmt.compact(vm.totalTokens), label: "Tokens")
                    Divider().frame(height: 30)
                    summaryMetric(value: Fmt.usd(vm.totalCostUsd), label: "Total Cost")
                }
                .padding(.vertical, 4)

                Toggle("Start at Login", isOn: Binding(
                    get: { vm.startAtLogin },
                    set: { vm.setStartAtLogin($0) }
                ))
            }

            if let token = vm.mintedToken {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(token)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(copiedMinted ? "Copied" : "Copy") {
                            vm.copyToClipboard(token)
                            copiedMinted = true
                        }
                        .controlSize(.small)
                        Button("Done") {
                            vm.mintedToken = nil
                            copiedMinted = false
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            Section {
                if vm.virtualKeys.isEmpty {
                    HStack {
                        Label("No virtual keys", systemImage: "key.horizontal")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("New Key…") { showMintSheet = true }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(vm.virtualKeys) { item in
                        KeyRowView(
                            key: item,
                            vm: vm,
                            onEditQuota: { editingQuotaKey = item }
                        )
                    }
                }
            } header: {
                HStack {
                    Text("Virtual Keys")
                    Spacer()
                    if !vm.virtualKeys.isEmpty {
                        Button("New Key…") { showMintSheet = true }
                            .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showMintSheet) {
            MintKeySheet(vm: vm)
        }
        .sheet(item: $editingQuotaKey) { key in
            EditQuotaSheet(key: key, vm: vm)
        }
    }

    private func summaryMetric(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct KeyRowView: View {
    let key: VirtualKeyItem
    @ObservedObject var vm: CompanionViewModel
    let onEditQuota: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                IconTile(symbol: "key.fill", active: !key.revoked, size: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(key.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(key.revoked ? .secondary : .primary)
                        if key.revoked {
                            Text("Paused")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.primary.opacity(0.06))
                                .clipShape(Capsule())
                        }
                    }
                    Text(key.allowedProviders.map { vm.providerDisplayName($0) }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(Fmt.usd(key.usage.costUsd ?? 0))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("\(Fmt.exact(key.usage.requests)) req · \(Fmt.compact(key.usage.totalTokens)) tok")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Menu {
                    Button("Edit Quota & Providers…", action: onEditQuota)
                    Button("Reset Usage") {
                        Task { await vm.updateKey(id: key.id, resetUsage: true) }
                    }
                    Button(key.revoked ? "Enable Key" : "Pause Key") {
                        Task { await vm.updateKey(id: key.id, revoked: !key.revoked) }
                    }
                    Divider()
                    Button("Delete Key", role: .destructive) {
                        Task { await vm.deleteKey(id: key.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
            }

            if key.quota.maxRequests != nil || key.quota.maxTokens != nil {
                HStack(spacing: 14) {
                    if let maxReq = key.quota.maxRequests, maxReq > 0 {
                        HStack(spacing: 6) {
                            ProgressView(value: min(1.0, Double(key.usage.requests) / Double(maxReq)))
                                .controlSize(.small)
                            Text("\(Fmt.exact(key.usage.requests))/\(Fmt.exact(maxReq)) req")
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let maxTok = key.quota.maxTokens, maxTok > 0 {
                        HStack(spacing: 6) {
                            ProgressView(value: min(1.0, Double(key.usage.totalTokens) / Double(maxTok)))
                                .controlSize(.small)
                            Text("\(Fmt.compact(key.usage.totalTokens))/\(Fmt.compact(maxTok)) tok")
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, 38)
            }
        }
        .padding(.vertical, 2)
    }
}

struct MintKeySheet: View {
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var selectedProviders: Set<String> = []
    @State private var maxReq = ""
    @State private var maxTok = ""

    private let columns = [GridItem(.adaptive(minimum: 95), alignment: .leading)]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New Virtual Key")
                .font(.headline)

            Form {
                TextField("Name:", text: $name, prompt: Text("Cursor, OpenCode, Postman"))

                LabeledContent("Providers:") {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                        ForEach(vm.providers) { p in
                            Toggle(p.label, isOn: Binding(
                                get: { selectedProviders.contains(p.id) },
                                set: { on in
                                    if on { selectedProviders.insert(p.id) }
                                    else if selectedProviders.count > 1 { selectedProviders.remove(p.id) }
                                }
                            ))
                            .toggleStyle(.checkbox)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                TextField("Max Requests:", text: $maxReq, prompt: Text("Unlimited"))
                TextField("Max Tokens:", text: $maxTok, prompt: Text("Unlimited"))
            }
            .formStyle(.columns)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create & Copy") {
                    let mr = Int(maxReq.trimmingCharacters(in: .whitespaces))
                    let mt = Int(maxTok.trimmingCharacters(in: .whitespaces))
                    let ordered = vm.providers.map(\.id).filter { selectedProviders.contains($0) }
                    Task {
                        await vm.mintKey(name: name, allowedProviders: ordered, maxRequests: mr, maxTokens: mt)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            selectedProviders = Set(vm.providers.map(\.id))
        }
    }
}

struct EditQuotaSheet: View {
    let key: VirtualKeyItem
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProviders: Set<String> = []
    @State private var maxReq = ""
    @State private var maxTok = ""

    private let columns = [GridItem(.adaptive(minimum: 95), alignment: .leading)]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Edit Key — \(key.name)")
                .font(.headline)

            Form {
                LabeledContent("Providers:") {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                        ForEach(vm.providers) { p in
                            Toggle(p.label, isOn: Binding(
                                get: { selectedProviders.contains(p.id) },
                                set: { on in
                                    if on { selectedProviders.insert(p.id) }
                                    else if selectedProviders.count > 1 { selectedProviders.remove(p.id) }
                                }
                            ))
                            .toggleStyle(.checkbox)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                TextField("Max Requests:", text: $maxReq, prompt: Text("Unlimited"))
                TextField("Max Tokens:", text: $maxTok, prompt: Text("Unlimited"))
            }
            .formStyle(.columns)

            HStack {
                Button("Clear Limits") {
                    maxReq = ""
                    maxTok = ""
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let mrStr = maxReq.trimmingCharacters(in: .whitespaces)
                    let mtStr = maxTok.trimmingCharacters(in: .whitespaces)
                    let mr: Int? = mrStr.isEmpty ? nil : Int(mrStr)
                    let mt: Int? = mtStr.isEmpty ? nil : Int(mtStr)
                    let ordered = vm.providers.map(\.id).filter { selectedProviders.contains($0) }
                    Task {
                        await vm.updateKey(
                            id: key.id,
                            allowedProviders: ordered.isEmpty ? nil : ordered,
                            maxRequests: .some(mr),
                            maxTokens: .some(mt)
                        )
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            selectedProviders = Set(key.allowedProviders)
            maxReq = key.quota.maxRequests.map(String.init) ?? ""
            maxTok = key.quota.maxTokens.map(String.init) ?? ""
        }
    }
}

// MARK: - Pane 2: Providers & Outbound Proxy

struct ProvidersPaneView: View {
    @ObservedObject var vm: CompanionViewModel
    @State private var editingProxySheet = false
    @State private var addingCustomProvider = false

    var body: some View {
        Form {
            Section {
                ForEach(vm.providers) { provider in
                    ProviderCleanRow(provider: provider, vm: vm)
                }
            } header: {
                HStack {
                    Text("Providers (macOS Keychain)")
                    Spacer()
                    Button("Add Provider…") {
                        addingCustomProvider = true
                    }
                    .controlSize(.small)
                }
            }

            Section("Network") {
                HStack(spacing: 10) {
                    IconTile(symbol: "network", active: vm.outboundProxy.enabled, size: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Outbound IP Proxy")
                                .font(.system(size: 13, weight: .medium))
                            if let ipStatus = vm.outboundProxyTestStatus {
                                Text(ipStatus)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.06))
                                    .clipShape(Capsule())
                            }
                        }
                        Text(vm.outboundProxy.configured ? (vm.outboundProxy.urlHint ?? "Saved in Keychain") : "Direct connection")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if vm.outboundProxy.configured {
                        Toggle("", isOn: Binding(
                            get: { vm.outboundProxy.enabled },
                            set: { on in Task { await vm.setOutboundProxyEnabled(on) } }
                        ))
                        .labelsHidden()
                        .controlSize(.small)

                        Menu {
                            Button("Test Exit IP") {
                                Task { await vm.testOutboundProxy() }
                            }
                            Button("Change Proxy…") {
                                editingProxySheet = true
                            }
                            Button("Paste from Clipboard") {
                                let clip = NSPasteboard.general.string(forType: .string) ?? ""
                                Task { await vm.saveOutboundProxy(rawUrl: clip) }
                            }
                            Divider()
                            Button("Remove Proxy", role: .destructive) {
                                Task { await vm.removeOutboundProxy() }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 24)
                    } else {
                        Button("Paste") {
                            let clip = NSPasteboard.general.string(forType: .string) ?? ""
                            Task { await vm.saveOutboundProxy(rawUrl: clip) }
                        }
                        .controlSize(.small)

                        Button("Configure…") {
                            editingProxySheet = true
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $editingProxySheet) {
            SecretEntrySheet(
                title: "Outbound IP Proxy",
                label: "Proxy URL:",
                placeholder: "http://user:pass@ip:port or socks5://ip:port",
                isSecure: false
            ) { value in
                await vm.saveOutboundProxy(rawUrl: value)
            }
        }
        .sheet(isPresented: $addingCustomProvider) {
            CustomProviderSheet(vm: vm, existing: nil)
        }
    }
}

struct CustomProviderPreset: Identifiable {
    let id: String
    let label: String
    let baseUrl: String
    let protocolType: String
}

private let CUSTOM_PROVIDER_PRESETS: [CustomProviderPreset] = [
    CustomProviderPreset(id: "custom", label: "Custom Endpoint", baseUrl: "", protocolType: "openai"),
    CustomProviderPreset(id: "openrouter", label: "OpenRouter", baseUrl: "https://openrouter.ai/api/v1", protocolType: "openai"),
    CustomProviderPreset(id: "groq", label: "Groq", baseUrl: "https://api.groq.com/openai/v1", protocolType: "openai"),
    CustomProviderPreset(id: "deepseek", label: "DeepSeek", baseUrl: "https://api.deepseek.com/v1", protocolType: "openai"),
    CustomProviderPreset(id: "xai", label: "xAI (Grok)", baseUrl: "https://api.x.ai/v1", protocolType: "openai"),
    CustomProviderPreset(id: "mistral", label: "Mistral", baseUrl: "https://api.mistral.ai/v1", protocolType: "openai"),
    CustomProviderPreset(id: "together", label: "Together AI", baseUrl: "https://api.together.xyz/v1", protocolType: "openai"),
    CustomProviderPreset(id: "ollama", label: "Ollama (Local)", baseUrl: "http://127.0.0.1:11434/v1", protocolType: "openai")
]

struct CustomProviderSheet: View {
    @ObservedObject var vm: CompanionViewModel
    let existing: ProviderItem?
    @Environment(\.dismiss) private var dismiss

    @State private var presetId = "custom"
    @State private var label = ""
    @State private var slug = ""
    @State private var slugEditedManually = false
    @State private var protocolType = "openai"
    @State private var baseUrl = ""
    @State private var apiKey = ""
    @State private var errorMsg: String? = nil

    private var isLocalUrl: Bool {
        guard let host = URL(string: baseUrl.trimmingCharacters(in: .whitespaces))?.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    private static func slugify(_ input: String) -> String {
        let lower = input.lowercased()
        let replaced = lower.replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        let trimmed = replaced.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return String(trimmed.prefix(24))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "Add Custom Provider" : "Edit \(existing!.label)")
                .font(.headline)

            Form {
                if existing == nil {
                    Picker("Preset:", selection: $presetId) {
                        ForEach(CUSTOM_PROVIDER_PRESETS) { p in
                            Text(p.label).tag(p.id)
                        }
                    }
                    .onChange(of: presetId) { _, newValue in
                        guard let p = CUSTOM_PROVIDER_PRESETS.first(where: { $0.id == newValue }) else { return }
                        if p.id == "custom" {
                            label = ""
                            slug = ""
                            baseUrl = ""
                            protocolType = "openai"
                            slugEditedManually = false
                        } else {
                            label = p.label.replacingOccurrences(of: " (Local)", with: "")
                            slug = p.id
                            baseUrl = p.baseUrl
                            protocolType = p.protocolType
                            slugEditedManually = true
                        }
                    }
                }

                TextField("Name:", text: $label, prompt: Text("OpenRouter, Groq, Ollama"))
                    .onChange(of: label) { _, newValue in
                        if existing == nil && !slugEditedManually {
                            slug = CustomProviderSheet.slugify(newValue)
                        }
                    }

                if existing == nil {
                    TextField("ID:", text: $slug, prompt: Text("openrouter"))
                        .font(.system(size: 12, design: .monospaced))
                } else {
                    LabeledContent("ID:") {
                        Text(slug)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                Picker("Format:", selection: $protocolType) {
                    Text("OpenAI Compatible").tag("openai")
                    Text("Anthropic Compatible").tag("anthropic")
                }

                TextField("Base URL:", text: $baseUrl, prompt: Text("https://api.example.com/v1"))
                    .font(.system(size: 12, design: .monospaced))

                SecureField(
                    "API Key:",
                    text: $apiKey,
                    prompt: Text(existing != nil ? "Leave blank to keep existing key" : (isLocalUrl ? "Optional for localhost" : "Saved to macOS Keychain"))
                )
            }
            .formStyle(.columns)

            if let err = errorMsg {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            HStack {
                Button("Paste Key") {
                    apiKey = NSPasteboard.general.string(forType: .string) ?? ""
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    errorMsg = nil
                    Task {
                        if let err = await vm.saveCustomProvider(
                            id: slug,
                            label: label.isEmpty ? slug : label,
                            baseUrl: baseUrl,
                            protocolType: protocolType,
                            rawKey: apiKey
                        ) {
                            errorMsg = err
                        } else {
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(slug.trimmingCharacters(in: .whitespaces).isEmpty || baseUrl.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            if let ex = existing {
                label = ex.label
                slug = ex.id
                protocolType = ex.protocolType ?? "openai"
                baseUrl = ex.baseUrl
                slugEditedManually = true
            }
        }
    }
}

struct ProviderCleanRow: View {
    let provider: ProviderItem
    @ObservedObject var vm: CompanionViewModel
    @State private var showKeySheet = false
    @State private var showEditSheet = false
    @State private var showModelsSheet = false

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: Fmt.providerSymbol(provider.id), active: provider.configured, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(provider.label)
                        .font(.system(size: 13, weight: .medium))
                    if !provider.isBuiltIn {
                        Text("/\(provider.id)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    if provider.configured {
                        Text(provider.keyHint ?? "Keychain")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if let testStatus = vm.providerTests[provider.id] {
                        Text(testStatus)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                            .lineLimit(1)
                    }
                }

                let u = provider.usage
                if provider.configured || (u?.requests ?? 0) > 0 {
                    Text("\(Fmt.exact(u?.requests ?? 0)) req · \(Fmt.compact(u?.totalTokens ?? 0)) tok · \(Fmt.usd(u?.costUsd ?? 0))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text(provider.isBuiltIn ? "Not configured" : provider.baseUrl)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if provider.configured {
                Button("Models") {
                    showModelsSheet = true
                }
                .controlSize(.small)

                Menu {
                    Button("Inspect Models…") {
                        showModelsSheet = true
                    }
                    Button("Test Connection") {
                        Task { await vm.testProvider(id: provider.id) }
                    }
                    Divider()
                    if !provider.isBuiltIn {
                        Button("Edit Provider…") {
                            showEditSheet = true
                        }
                    }
                    Button("Replace from Clipboard") {
                        let clip = NSPasteboard.general.string(forType: .string) ?? ""
                        Task { await vm.saveProviderKey(id: provider.id, rawKey: clip) }
                    }
                    Button("Enter New Key…") {
                        showKeySheet = true
                    }
                    Divider()
                    Button(provider.isBuiltIn ? "Remove from Keychain" : "Delete Provider", role: .destructive) {
                        Task { await vm.removeProviderKey(id: provider.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
            } else {
                Button("Paste Key") {
                    let clip = NSPasteboard.general.string(forType: .string) ?? ""
                    Task { await vm.saveProviderKey(id: provider.id, rawKey: clip) }
                }
                .controlSize(.small)

                Button("Enter…") {
                    if provider.isBuiltIn {
                        showKeySheet = true
                    } else {
                        showEditSheet = true
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 3)
        .sheet(isPresented: $showKeySheet) {
            SecretEntrySheet(
                title: "\(provider.label) API Key",
                label: "API Key:",
                placeholder: "Saved to macOS Keychain",
                isSecure: true
            ) { value in
                await vm.saveProviderKey(id: provider.id, rawKey: value)
            }
        }
        .sheet(isPresented: $showEditSheet) {
            CustomProviderSheet(vm: vm, existing: provider)
        }
        .sheet(isPresented: $showModelsSheet) {
            ProviderModelsSheet(provider: provider, vm: vm)
        }
    }
}

struct SecretEntrySheet: View {
    let title: String
    let label: String
    let placeholder: String
    let isSecure: Bool
    let onSave: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var value = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title)
                .font(.headline)

            Form {
                if isSecure {
                    SecureField(label, text: $value, prompt: Text(placeholder))
                } else {
                    TextField(label, text: $value, prompt: Text(placeholder))
                }
            }
            .formStyle(.columns)

            HStack {
                Button("Paste") {
                    value = NSPasteboard.general.string(forType: .string) ?? ""
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        await onSave(trimmed)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

struct ProviderModelsSheet: View {
    let provider: ProviderItem
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var loading = true
    @State private var errorMessage: String? = nil
    @State private var models: [ProviderModelItem] = []
    @State private var filterText = ""
    @State private var copiedId: String? = nil

    private var filteredModels: [ProviderModelItem] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return models }
        return models.filter {
            $0.id.lowercased().contains(q) ||
            ($0.displayName?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                IconTile(symbol: Fmt.providerSymbol(provider.id), active: true, size: 24)
                Text("\(provider.label) Models")
                    .font(.headline)
                if !loading && errorMessage == nil {
                    Text("\(filteredModels.count)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Filter", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !filterText.isEmpty {
                        Button {
                            filterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(width: 175)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if loading {
                VStack {
                    ProgressView()
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = errorMessage {
                ContentUnavailableView {
                    Label("Unable to Load Models", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(err)
                } actions: {
                    Button("Retry") {
                        Task { await load() }
                    }
                }
            } else if filteredModels.isEmpty {
                ContentUnavailableView.search(text: filterText)
            } else {
                List(filteredModels) { model in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.id)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .textSelection(.enabled)
                            if let dn = model.displayName, !dn.isEmpty, dn != model.id {
                                Text(dn)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let ctx = model.inputTokenLimit, ctx > 0 {
                            Text("\(Fmt.compact(ctx)) ctx")
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.05))
                                .clipShape(Capsule())
                        }
                        Button(copiedId == model.id ? "Copied" : "Copy") {
                            vm.copyToClipboard(model.id)
                            copiedId = model.id
                        }
                        .controlSize(.mini)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }

            Divider()

            HStack {
                Button("Refresh") {
                    Task { await load() }
                }
                .controlSize(.small)
                .disabled(loading)

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 500, height: 390)
        .task {
            await load()
        }
    }

    private func load() async {
        loading = true
        errorMessage = nil
        let res = await vm.fetchModels(providerId: provider.id)
        loading = false
        if res.ok {
            models = res.models
        } else {
            errorMessage = res.error ?? "Unable to load models"
        }
    }
}

// MARK: - Pane 3: Live Log

struct LogPaneView: View {
    @ObservedObject var vm: CompanionViewModel
    @State private var filterText = ""
    @State private var expandedIds: Set<String> = []
    @State private var verboseAll = false

    private var filteredActivity: [ActivityItem] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return vm.activity }
        return vm.activity.filter {
            ($0.model?.lowercased().contains(q) ?? false) ||
            ($0.keyName?.lowercased().contains(q) ?? false) ||
            ($0.provider?.lowercased().contains(q) ?? false) ||
            $0.path.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Filter model, key, or provider", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !filterText.isEmpty {
                        Button {
                            filterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(Color.primary.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(width: 220)

                Spacer()

                Toggle("Details", isOn: $verboseAll)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                Button("Clear") {
                    Task { await vm.clearActivity() }
                }
                .controlSize(.small)
                .disabled(vm.activity.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if vm.activity.isEmpty {
                ContentUnavailableView {
                    Label("No Requests Yet", systemImage: "waveform.path.ecg")
                } description: {
                    Text(vm.baseEndpointUrl)
                        .font(.system(size: 12, design: .monospaced))
                }
            } else if filteredActivity.isEmpty {
                ContentUnavailableView.search(text: filterText)
            } else {
                List(filteredActivity) { item in
                    let isOpen = verboseAll || expandedIds.contains(item.id)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(Fmt.clock(item.ts))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 58, alignment: .leading)

                            Text("\(item.status)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(item.status >= 200 && item.status < 300 ? Color.green : Color.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background((item.status >= 200 && item.status < 300 ? Color.green : Color.orange).opacity(0.12))
                                .clipShape(Capsule())

                            Text(item.model ?? "\(item.method) \(item.path)")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .lineLimit(1)

                            Spacer()

                            if let keyName = item.keyName {
                                Text(keyName)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }

                            if item.totalTokens > 0 {
                                Text("\(Fmt.compact(item.totalTokens)) tok")
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 56, alignment: .trailing)
                            }

                            if let cost = item.costUsd, cost > 0 {
                                Text(Fmt.usd(cost))
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .frame(width: 52, alignment: .trailing)
                            }

                            Text("\(item.durationMs)ms")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 50, alignment: .trailing)
                        }

                        if isOpen {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(Fmt.shortProvider(item.provider ?? "—")) · \(item.method) \(item.path) → \(item.upstreamUrl ?? "local")")
                                if item.totalTokens > 0 {
                                    Text("\(Fmt.exact(item.inputTokens)) in + \(Fmt.exact(item.outputTokens)) out = \(Fmt.exact(item.totalTokens)) tokens")
                                }
                                if let err = item.error {
                                    Text(err)
                                        .foregroundStyle(.orange)
                                }
                            }
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 66)
                            .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if expandedIds.contains(item.id) {
                            expandedIds.remove(item.id)
                        } else {
                            expandedIds.insert(item.id)
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}

// MARK: - Pane 4: About

struct AboutPaneView: View {
    @ObservedObject private var updater = UpdateChecker.shared

    var body: some View {
        VStack(spacing: 14) {
            Spacer()

            BrandEmblemView(size: 64)

            VStack(spacing: 4) {
                Text(AppMeta.name)
                    .font(.system(size: 19, weight: .semibold))
                Text("Version \(updater.currentVersion)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            updateSection

            VStack(spacing: 10) {
                Text(AppMeta.author)
                    .font(.system(size: 13.5, weight: .medium))

                HStack(spacing: 10) {
                    Button {
                        NSWorkspace.shared.open(AppMeta.websiteURL)
                    } label: {
                        Label(AppMeta.websiteDisplay, systemImage: "globe")
                    }
                    .controlSize(.regular)

                    Button {
                        NSWorkspace.shared.open(AppMeta.handleURL)
                    } label: {
                        Label(AppMeta.handleDisplay, systemImage: "at")
                    }
                    .controlSize(.regular)
                }
            }
            .padding(.top, 2)

            Text(AppMeta.copyright)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var updateSection: some View {
        VStack(spacing: 6) {
            switch updater.state {
            case .idle:
                Button("Check for Updates") {
                    updater.checkForUpdates(userInitiated: true)
                }
                .controlSize(.small)

            case .checking:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking GitHub Releases…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

            case .upToDate:
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 12))
                    Text("Up to date")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Button("Check Again") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .controlSize(.mini)
                }

            case .available(let info):
                HStack(spacing: 8) {
                    Button("Update to v\(info.version) & Relaunch") {
                        updater.downloadAndInstall(info)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)

                    Button("Release Notes") {
                        NSWorkspace.shared.open(info.releaseURL)
                    }
                    .controlSize(.small)
                }

            case .downloading(let progress):
                VStack(spacing: 4) {
                    ProgressView(value: progress)
                        .controlSize(.small)
                        .frame(width: 200)
                    Text("Downloading update… \(Int(progress * 100))%")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

            case .verifying:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Verifying checksum & signature…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

            case .installing:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Installing & relaunching…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

            case .error(let msg):
                VStack(spacing: 4) {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                    Button("Retry") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .controlSize(.mini)
                }
            }

            Toggle("Check for updates automatically", isOn: $updater.autoCheckEnabled)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - AppDelegate (Menu Bar + Fixed-Size Native Preference-Toolbar Window)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate, NSToolbarDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var configWindow: NSWindow?
    private let vm = CompanionViewModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(running: false)

        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: MenuBarDropdownView(vm: vm))

        vm.onRunningChanged = { [weak self] running in
            self?.updateStatusIcon(running: running)
        }

        vm.onOpenPanelRequested = { [weak self] pane in
            self?.showConfigWindow(pane: pane)
        }

        Task {
            await vm.refresh()
            UpdateChecker.shared.scheduleAutomaticCheckIfNeeded()
            if CommandLine.arguments.contains("--login") && !vm.proxyRunning {
                await vm.toggleProxy()
            }
            if CommandLine.arguments.contains("--panel") {
                showConfigWindow(pane: .keys)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showConfigWindow(pane: nil)
        return true
    }

    private func updateStatusIcon(running: Bool) {
        guard let button = statusItem.button else { return }
        button.image = GatewayIcon.menuBarImage(running: running)
        button.toolTip = running ? "Local LLM Proxy" : "Local LLM Proxy (Stopped)"
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
        } else if let button = statusItem.button {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            vm.surfaceOpened()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        vm.surfaceClosed()
    }

    @objc func showConfigWindowAction(_ sender: AnyObject?) {
        showConfigWindow(pane: .keys)
    }

    @objc func showAboutAction(_ sender: AnyObject?) {
        showConfigWindow(pane: .about)
    }

    @objc func checkForUpdatesAction(_ sender: AnyObject?) {
        showConfigWindow(pane: .about)
        UpdateChecker.shared.checkForUpdates(userInitiated: true)
    }

    @objc func switchPaneKeys(_ sender: AnyObject?) { showConfigWindow(pane: .keys) }
    @objc func switchPaneProviders(_ sender: AnyObject?) { showConfigWindow(pane: .providers) }
    @objc func switchPaneLog(_ sender: AnyObject?) { showConfigWindow(pane: .log) }
    @objc func switchPaneAbout(_ sender: AnyObject?) { showConfigWindow(pane: .about) }

    @objc func toggleProxyAction(_ sender: AnyObject?) {
        Task { await vm.toggleProxy() }
    }

    @objc private func selectToolbarPane(_ sender: NSToolbarItem) {
        guard let pane = ConfigPane.from(toolbarID: sender.itemIdentifier) else { return }
        vm.selectedPane = pane
        configWindow?.title = pane.rawValue
        configWindow?.toolbar?.selectedItemIdentifier = pane.toolbarID
    }

    func showConfigWindow(pane: ConfigPane?) {
        if popover.isShown {
            popover.performClose(nil)
        }
        if let pane {
            vm.selectedPane = pane
        }

        NSApp.setActivationPolicy(.regular)

        if configWindow == nil {
            let hosting = NSHostingController(rootView: ConfigPanelWindowView(vm: vm))
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 450),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            win.title = vm.selectedPane.rawValue
            win.contentViewController = hosting
            win.isReleasedWhenClosed = false
            win.delegate = self

            let toolbar = NSToolbar(identifier: "llmp.settings.toolbar")
            toolbar.delegate = self
            toolbar.displayMode = .iconAndLabel
            toolbar.allowsUserCustomization = false
            toolbar.selectedItemIdentifier = vm.selectedPane.toolbarID
            win.toolbar = toolbar
            win.toolbarStyle = .preference

            win.center()
            configWindow = win
            vm.surfaceOpened()
        } else {
            configWindow?.title = vm.selectedPane.rawValue
            configWindow?.toolbar?.selectedItemIdentifier = vm.selectedPane.toolbarID
            if !(configWindow?.isVisible ?? false) {
                vm.surfaceOpened()
            }
        }

        configWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        vm.surfaceClosed()
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ConfigPane.allCases.map(\.toolbarID)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ConfigPane.allCases.map(\.toolbarID)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ConfigPane.allCases.map(\.toolbarID)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = ConfigPane.from(toolbarID: itemIdentifier) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = pane.rawValue
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.rawValue)
        item.target = self
        item.action = #selector(selectToolbarPane(_:))
        return item
    }

    // MARK: - Standard macOS Menus

    private func installMenus() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: AppMeta.name)
        appMenu.addItem(withTitle: "About \(AppMeta.name)", action: #selector(showAboutAction(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdatesAction(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showConfigWindowAction(_:)), keyEquivalent: ",")
        appMenu.addItem(withTitle: "Start / Stop Proxy", action: #selector(toggleProxyAction(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide \(AppMeta.name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit \(AppMeta.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Keys", action: #selector(switchPaneKeys(_:)), keyEquivalent: "1")
        viewMenu.addItem(withTitle: "Providers", action: #selector(switchPaneProviders(_:)), keyEquivalent: "2")
        viewMenu.addItem(withTitle: "Log", action: #selector(switchPaneLog(_:)), keyEquivalent: "3")
        viewMenu.addItem(withTitle: "About", action: #selector(switchPaneAbout(_:)), keyEquivalent: "4")
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }
}

@main
struct LocalLLMProxyCompanionMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
