import AppKit
import Foundation

enum AppMeta {
    static let name = "Local LLM Proxy"
    static let version: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.2.0"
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
        case "chatgpt": return "ChatGPT"
        case "sap-ai-core": return "SAP AI Core"
        case "kilo": return "Kilo Gateway"
        case "openrouter": return "OpenRouter"
        case "opencode": return "OpenCode"
        case "xai": return "xAI"
        default: return id
        }
    }

    static func providerSymbol(_ id: String) -> String {
        switch id {
        case "gemini": return "sparkles"
        case "anthropic": return "text.bubble"
        case "openai": return "circle.hexagongrid"
        case "kilo", "openrouter", "opencode", "nano-gpt", "requesty", "helicone", "poe":
            return "arrow.triangle.branch"
        case "ollama", "lmstudio", "vllm", "llamacpp":
            return "desktopcomputer"
        default:
            return "cloud"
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

struct CatalogProviderItem: Identifiable, Codable {
    let id: String
    var label: String
    var baseUrl: String
    var protocolType: String?
    var category: String?
    var authType: String?
    var builtIn: Bool?
    var modelCount: Int?
    var description: String?
    var source: String?

    enum CodingKeys: String, CodingKey {
        case id, label, baseUrl, category, authType, builtIn, modelCount, description, source
        case protocolType = "protocol"
    }
}

struct OAuthStartResponse: Codable {
    var ok: Bool?
    var authorizeUrl: String?
    var error: String?
}

struct OAuthStatusResponse: Codable {
    var status: String
    var configured: Bool?
    var email: String?
    var error: String?
}

struct CatalogResponse: Codable {
    var count: Int
    var items: [CatalogProviderItem]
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

struct InspectionDetail: Codable, Hashable {
    var category: String
    var action: String
    var original: String
    var replacement: String
}

struct DeepInspectStatus: Codable, Equatable {
    var active: Bool
    var expiresAt: String?
    var remainingSeconds: Int
}

struct HttpTraceInfo: Codable, Equatable {
    var incomingHeaders: [String: String]?
    var strippedHeaders: [String]?
    var outboundHeaders: [String: String]?
    var outboundPayload: String?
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
    var privacyMasked: Int?
    var privacyBlocked: String?
    var privacyCategories: [String]?
    var inspection: [InspectionDetail]?
    var httpTrace: HttpTraceInfo?
    var quotaRequests: String?
    var quotaTokens: String?
    var error: String?
}

struct PrivacyDetectors: Codable, Equatable {
    var secrets: String
    var emails: String
    var phones: String
    var ips: String
    var creditCards: String
    var ibans: String
    var ssns: String

    static let standard = PrivacyDetectors(
        secrets: "block",
        emails: "redact",
        phones: "redact",
        ips: "redact",
        creditCards: "redact",
        ibans: "redact",
        ssns: "redact"
    )
}

struct PrivacyNotifications: Codable, Equatable {
    var onBlocked: Bool
    var onMasked: Bool
    var sound: Bool

    static let `default` = PrivacyNotifications(onBlocked: true, onMasked: true, sound: false)
}

struct PrivacyScopeOverride: Codable, Equatable {
    var mode: String?
    var requireOutboundProxy: Bool?
}

struct PrivacyScopes: Codable, Equatable {
    var providers: [String: PrivacyScopeOverride]?
}

struct PrivacyConfig: Codable, Equatable {
    var mode: String
    var rehydrate: Bool
    var stripClientHeaders: Bool
    var forceZeroRetention: Bool
    var requireOutboundProxy: Bool
    var maskLocalPaths: Bool
    var ner: Bool
    var detectors: PrivacyDetectors
    var notifications: PrivacyNotifications?
    var aliases: [String: String]?
    var scopes: PrivacyScopes?

    var effectiveNotifications: PrivacyNotifications {
        notifications ?? .default
    }

    static let standard = PrivacyConfig(
        mode: "standard",
        rehydrate: true,
        stripClientHeaders: true,
        forceZeroRetention: false,
        requireOutboundProxy: false,
        maskLocalPaths: true,
        ner: false,
        detectors: .standard,
        notifications: .default,
        aliases: [:],
        scopes: PrivacyScopes(providers: ["ollama": PrivacyScopeOverride(mode: "off", requireOutboundProxy: nil)])
    )
}

struct PrivacyStats: Codable, Equatable {
    var maskedTotal: Int
    var blockedTotal: Int
    var byCategory: [String: Int]?

    var totalProtected: Int {
        maskedTotal + blockedTotal
    }
}

struct PrivacyPreviewResponse: Codable {
    var sanitized: String
    var counts: [String: Int]?
    var totalDetected: Int
    var wouldBlock: Bool
    var blockedCategory: String?
    var durationMs: Double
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
    var privacy: PrivacyConfig?
    var privacyStats: PrivacyStats?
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

struct NeuralModelStatus: Codable, Equatable {
    var installed: Bool
    var compiled: Bool
    var modelId: String?
    var license: String?
}

struct IPCStateResponse: Codable {
    var pid: Int?
    var configYamlPath: String?
    var providers: [ProviderItem]
    var outboundProxy: OutboundProxyInfo?
    var privacy: PrivacyConfig?
    var privacyStats: PrivacyStats?
    var neuralModel: NeuralModelStatus?
    var deepInspect: DeepInspectStatus?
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
    case privacy = "Privacy"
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
        case .privacy: return "shield.lefthalf.filled"
        case .log: return "waveform.path.ecg"
        case .about: return "info.circle"
        }
    }

    static func from(toolbarID: NSToolbarItem.Identifier) -> ConfigPane? {
        allCases.first { $0.toolbarID == toolbarID }
    }
}
