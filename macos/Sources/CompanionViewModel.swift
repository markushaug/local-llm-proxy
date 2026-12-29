import AppKit
import CryptoKit
import Foundation
import SwiftUI

@MainActor
final class CompanionViewModel: ObservableObject {
    @Published var proxyRunning = false
    @Published var proxyPort = 8787
    @Published var proxyPid: Int? = nil
    @Published var providers: [ProviderItem] = []
    @Published var providerCatalog: [CatalogProviderItem] = CompanionViewModel.offlineCatalog
    @Published var loadingCatalog = false
    @Published var outboundProxy = OutboundProxyInfo(enabled: false, configured: false, urlHint: nil, updatedAt: nil)
    @Published var outboundProxyTestStatus: String? = nil
    @Published var privacy: PrivacyConfig = .standard
    @Published var privacyStats = PrivacyStats(maskedTotal: 0, blockedTotal: 0, byCategory: [:])
    @Published var deepInspect = DeepInspectStatus(active: false, expiresAt: nil, remainingSeconds: 0)
    @Published var configYamlPath: String? = nil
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
        .appendingPathComponent("Library/LaunchAgents/com.haugmarkus.local-llm-proxy.plist")
    private let legacyLaunchAgentURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/local.llmp.companion.plist")
    private var pollTimer: Timer?
    private var sseTask: Task<Void, Never>?
    private var activeSurfaces = 0

    init() {
        if FileManager.default.fileExists(atPath: legacyLaunchAgentURL.path) {
            try? FileManager.default.removeItem(at: legacyLaunchAgentURL)
            setStartAtLogin(true)
        } else {
            startAtLogin = FileManager.default.fileExists(atPath: launchAgentURL.path)
        }
    }

    static let offlineCatalog: [CatalogProviderItem] = [
        CatalogProviderItem(id: "chatgpt", label: "ChatGPT (Plus / Pro)", baseUrl: "https://chatgpt.com/backend-api/codex", protocolType: "chatgpt", category: "core", authType: "oauth", builtIn: false, modelCount: nil, description: "Sign in with your ChatGPT Plus or Pro subscription"),
        CatalogProviderItem(id: "kilo", label: "Kilo Gateway", baseUrl: "https://api.kilo.ai/api/gateway", protocolType: "openai", category: "gateway", authType: "api", builtIn: false, modelCount: 470, description: "470+ models via Kilo Code Gateway"),
        CatalogProviderItem(id: "openrouter", label: "OpenRouter", baseUrl: "https://openrouter.ai/api/v1", protocolType: "openai", category: "gateway", builtIn: false, modelCount: 380, description: "380+ models behind one API"),
        CatalogProviderItem(id: "opencode", label: "OpenCode", baseUrl: "https://opencode.ai/inference/openai/v1", protocolType: "openai", category: "gateway", builtIn: false, modelCount: 160, description: "OpenCode Zen inference gateway"),
        CatalogProviderItem(id: "nano-gpt", label: "NanoGPT", baseUrl: "https://nano-gpt.com/api/v1", protocolType: "openai", category: "gateway", builtIn: false, modelCount: 500, description: "Pay-per-prompt multi-model gateway"),
        CatalogProviderItem(id: "requesty", label: "Requesty", baseUrl: "https://router.requesty.ai/v1", protocolType: "openai", category: "gateway", builtIn: false, modelCount: 200, description: "Unified LLM routing gateway"),
        CatalogProviderItem(id: "helicone", label: "Helicone", baseUrl: "https://ai-gateway.helicone.ai/v1", protocolType: "openai", category: "gateway", builtIn: false, modelCount: 89, description: "Helicone AI Gateway"),
        CatalogProviderItem(id: "groq", label: "Groq", baseUrl: "https://api.groq.com/openai/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Ultra-fast LPU inference"),
        CatalogProviderItem(id: "deepseek", label: "DeepSeek", baseUrl: "https://api.deepseek.com", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "DeepSeek Chat & Reasoner"),
        CatalogProviderItem(id: "xai", label: "xAI (Grok)", baseUrl: "https://api.x.ai/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Grok models by xAI"),
        CatalogProviderItem(id: "mistral", label: "Mistral", baseUrl: "https://api.mistral.ai/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Mistral Large, Small & Codestral"),
        CatalogProviderItem(id: "together", label: "Together AI", baseUrl: "https://api.together.xyz/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Open-weight model cloud"),
        CatalogProviderItem(id: "fireworks", label: "Fireworks AI", baseUrl: "https://api.fireworks.ai/inference/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Low-latency serverless inference"),
        CatalogProviderItem(id: "cerebras", label: "Cerebras", baseUrl: "https://api.cerebras.ai/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Wafer-scale fast inference"),
        CatalogProviderItem(id: "perplexity", label: "Perplexity", baseUrl: "https://api.perplexity.ai", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Sonar search-grounded models"),
        CatalogProviderItem(id: "huggingface", label: "Hugging Face", baseUrl: "https://router.huggingface.co/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "HF Inference Providers router"),
        CatalogProviderItem(id: "moonshot", label: "Moonshot (Kimi)", baseUrl: "https://api.moonshot.ai/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Kimi long-context models"),
        CatalogProviderItem(id: "minimax", label: "MiniMax", baseUrl: "https://api.minimax.io/anthropic/v1", protocolType: "anthropic", category: "cloud", builtIn: false, modelCount: nil, description: "Anthropic-compatible API"),
        CatalogProviderItem(id: "zai", label: "Z.AI (GLM)", baseUrl: "https://api.z.ai/api/paas/v4", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Zhipu GLM international API"),
        CatalogProviderItem(id: "deepinfra", label: "DeepInfra", baseUrl: "https://api.deepinfra.com/v1/openai", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Serverless open-weight GPUs"),
        CatalogProviderItem(id: "cohere", label: "Cohere", baseUrl: "https://api.cohere.ai/compatibility/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Command A & Rerank models"),
        CatalogProviderItem(id: "venice", label: "Venice AI", baseUrl: "https://api.venice.ai/api/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Private zero-retention inference"),
        CatalogProviderItem(id: "nvidia", label: "NVIDIA NIM", baseUrl: "https://integrate.api.nvidia.com/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "NVIDIA hosted NIM endpoints"),
        CatalogProviderItem(id: "alibaba", label: "Alibaba (Qwen)", baseUrl: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Qwen DashScope international"),
        CatalogProviderItem(id: "nebius", label: "Nebius", baseUrl: "https://api.tokenfactory.nebius.com/v1", protocolType: "openai", category: "cloud", builtIn: false, modelCount: nil, description: "Nebius AI Token Factory"),
        CatalogProviderItem(id: "sap-ai-core", label: "SAP AI Core", baseUrl: "https://api.ai.prod.eu-central-1.aws.ml.hana.ondemand.com", protocolType: "sap-ai-core", category: "cloud", authType: "service-key", builtIn: false, modelCount: nil, description: "SAP BTP AI Core service key & live deployments"),
        CatalogProviderItem(id: "ollama", label: "Ollama", baseUrl: "http://127.0.0.1:11434/v1", protocolType: "openai", category: "local", builtIn: false, modelCount: nil, description: "Local models on :11434"),
        CatalogProviderItem(id: "lmstudio", label: "LM Studio", baseUrl: "http://127.0.0.1:1234/v1", protocolType: "openai", category: "local", builtIn: false, modelCount: nil, description: "Local server on :1234"),
        CatalogProviderItem(id: "vllm", label: "vLLM", baseUrl: "http://127.0.0.1:8000/v1", protocolType: "openai", category: "local", builtIn: false, modelCount: nil, description: "Local vLLM engine on :8000"),
        CatalogProviderItem(id: "llamacpp", label: "llama.cpp", baseUrl: "http://127.0.0.1:8080/v1", protocolType: "openai", category: "local", builtIn: false, modelCount: nil, description: "Local llama-server on :8080")
    ]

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
              <string>com.haugmarkus.local-llm-proxy</string>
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
            try? FileManager.default.removeItem(at: legacyLaunchAgentURL)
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

    func startBackgroundEventStream() {
        guard sseTask == nil else { return }
        sseTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let port = self.detectPort()
                guard let token = self.readAdminToken(),
                      let url = URL(string: "http://127.0.0.1:\(port)/_llmp/events") else {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    continue
                }

                var req = URLRequest(url: url)
                req.setValue(token, forHTTPHeaderField: "x-llmp-admin")
                req.timeoutInterval = 3600

                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        continue
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        guard line.hasPrefix("data:") else { continue }
                        let raw = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let data = raw.data(using: .utf8),
                              let item = try? JSONDecoder().decode(ActivityItem.self, from: data) else {
                            continue
                        }
                        if !self.activity.contains(where: { $0.id == item.id }) {
                            self.activity.insert(item, at: 0)
                            if self.activity.count > 100 {
                                self.activity = Array(self.activity.prefix(100))
                            }
                        }
                        ShieldNotifier.shared.handleActivity(item, privacy: self.privacy) { [weak self] in
                            self?.openPanel(.log)
                        }
                    }
                } catch {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                }
            }
        }
    }

    func loadProviderCatalog(forceRefresh: Bool = false) async {
        guard proxyRunning else {
            providerCatalog = CompanionViewModel.offlineCatalog
            return
        }
        loadingCatalog = true
        defer { loadingCatalog = false }
        let suffix = forceRefresh ? "?refresh=1" : ""
        if let (code, data) = try? await ipcRequest(path: "/_llmp/provider-catalog\(suffix)", method: "GET", timeout: 6.0),
           code == 200,
           let decoded = try? JSONDecoder().decode(CatalogResponse.self, from: data),
           !decoded.items.isEmpty {
            providerCatalog = decoded.items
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
            if let op = decoded.outboundProxy { outboundProxy = op }
            if let priv = decoded.privacy { privacy = priv }
            if let pstats = decoded.privacyStats { privacyStats = pstats }
            if let di = decoded.deepInspect { deepInspect = di }
            if let yp = decoded.configYamlPath { configYamlPath = yp }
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
            return DiskState(version: 1, providers: defaultMap, outboundProxy: nil, privacy: .standard, privacyStats: nil, virtualKeys: [])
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
        if let priv = disk.privacy { privacy = priv }
        if let pstats = disk.privacyStats { privacyStats = pstats }
        configYamlPath = dataDir.appendingPathComponent("config.yaml").path
        let opConfigured = KeychainCLI.hasSecret(provider: "outbound-proxy")
        outboundProxy = OutboundProxyInfo(
            enabled: opConfigured && (disk.outboundProxy?.enabled ?? false),
            configured: opConfigured,
            urlHint: opConfigured ? disk.outboundProxy?.urlHint : nil,
            updatedAt: disk.outboundProxy?.updatedAt
        )

        let actURL = dataDir.appendingPathComponent("activity.jsonl")
        if let raw = try? String(contentsOf: actURL, encoding: .utf8) {
            let actItems = raw
                .split(separator: "\n")
                .suffix(50)
                .compactMap { line -> ActivityItem? in
                    guard let d = line.data(using: .utf8) else { return nil }
                    return try? JSONDecoder().decode(ActivityItem.self, from: d)
                }
            activity = Array(actItems.reversed())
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

    func startChatGptOAuth() async -> String? {
        guard proxyRunning else {
            return "Start the local proxy first to sign in with ChatGPT."
        }
        guard let (code, data) = try? await ipcRequest(path: "/_llmp/oauth/chatgpt/start", method: "POST", timeout: 5.0) else {
            return "Could not start ChatGPT OAuth flow."
        }
        if code == 200,
           let resp = try? JSONDecoder().decode(OAuthStartResponse.self, from: data),
           let urlStr = resp.authorizeUrl,
           let url = URL(string: urlStr) {
            NSWorkspace.shared.open(url)
            return nil
        }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? String {
            return err
        }
        return "Failed to start ChatGPT sign-in."
    }

    func pollChatGptOAuthStatus() async -> OAuthStatusResponse? {
        guard proxyRunning else { return nil }
        if let (code, data) = try? await ipcRequest(path: "/_llmp/oauth/chatgpt/status", method: "GET", timeout: 3.0),
           code == 200,
           let decoded = try? JSONDecoder().decode(OAuthStatusResponse.self, from: data) {
            if decoded.status == "completed" {
                await refresh()
            }
            return decoded
        }
        return nil
    }

    func importCodexSession() async -> String? {
        guard proxyRunning else {
            return "Start the local proxy first."
        }
        guard let (code, data) = try? await ipcRequest(path: "/_llmp/oauth/chatgpt/import-codex", method: "POST", timeout: 5.0) else {
            return "Failed to contact proxy."
        }
        if code == 200 {
            await refresh()
            return nil
        }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? String {
            return err
        }
        return "No ~/.codex/auth.json session found."
    }

    func saveSapAiCore(serviceKeyJson: String, resourceGroup: String) async -> String? {
        let trimmed = serviceKeyJson.trimmingCharacters(in: .whitespacesAndNewlines)
        let rg = resourceGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Paste or select your aicore-service-key.json file" }

        if proxyRunning {
            var payload: [String: Any] = [
                "protocol": "sap-ai-core",
                "label": "SAP AI Core",
                "serviceKeyJson": trimmed
            ]
            if !rg.isEmpty { payload["resourceGroup"] = rg }
            if let (code, data) = try? await ipcRequest(path: "/_llmp/providers/sap-ai-core", method: "PUT", body: payload, timeout: 5.0) {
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

        // Offline Keychain save fallback
        guard let jsonData = trimmed.data(using: .utf8),
              var obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let serviceUrls = obj["serviceurls"] as? [String: Any],
              let aiApiUrl = serviceUrls["AI_API_URL"] as? String,
              obj["url"] as? String != nil,
              obj["clientid"] as? String != nil,
              obj["clientsecret"] as? String != nil else {
            return "Invalid SAP AI Core service key JSON"
        }

        let finalRg = rg.isEmpty ? "default" : rg
        obj["resourceGroup"] = finalRg
        guard let normalizedData = try? JSONSerialization.data(withJSONObject: obj),
              let normalizedStr = String(data: normalizedData, encoding: .utf8) else {
            return "Could not encode service key"
        }

        do {
            try KeychainCLI.setSecret(provider: "sap-ai-core", secret: normalizedStr)
            let iz = obj["identityzone"] as? String
            let hint = iz.map { "\($0) (\(finalRg))" } ?? "SAP AI Core (\(finalRg))"
            var disk = loadDiskStateStruct()
            let prev = disk.providers["sap-ai-core"]
            disk.providers["sap-ai-core"] = DiskProviderRecord(
                id: "sap-ai-core",
                label: "SAP AI Core",
                baseUrl: aiApiUrl.replacingOccurrences(of: "/+$", with: "", options: .regularExpression),
                protocolType: "sap-ai-core",
                builtIn: false,
                keyHint: hint,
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

    func openConfigYaml() {
        let yamlURL = dataDir.appendingPathComponent("config.yaml")
        if !FileManager.default.fileExists(atPath: yamlURL.path) {
            try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let defaultYaml = """
            # Local LLM Proxy — Declarative Config
            version: 1
            privacy:
              mode: \(privacy.mode)
              rehydrate: \(privacy.rehydrate)
              maskLocalPaths: \(privacy.maskLocalPaths)
              ner: \(privacy.ner)
            """
            try? defaultYaml.write(to: yamlURL, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(yamlURL)
    }

    func updatePrivacyPatch(_ payload: [String: Any]) async {
        if proxyRunning,
           let (code, _) = try? await ipcRequest(path: "/_llmp/privacy", method: "PATCH", body: payload),
           code == 200 {
            await refresh()
            return
        }
        var disk = loadDiskStateStruct()
        var cur = disk.privacy ?? privacy
        if let preset = payload["preset"] as? String {
            cur.mode = preset
            if preset == "off" {
                cur.ner = false
                cur.maskLocalPaths = false
                cur.stripClientHeaders = false
                cur.forceZeroRetention = false
            } else if preset == "standard" {
                cur = PrivacyConfig(
                    mode: "standard",
                    rehydrate: true,
                    stripClientHeaders: true,
                    forceZeroRetention: false,
                    requireOutboundProxy: false,
                    maskLocalPaths: true,
                    ner: false,
                    detectors: .standard,
                    aliases: cur.aliases,
                    scopes: cur.scopes
                )
            } else if preset == "strict" {
                cur = PrivacyConfig(
                    mode: "strict",
                    rehydrate: true,
                    stripClientHeaders: true,
                    forceZeroRetention: true,
                    requireOutboundProxy: false,
                    maskLocalPaths: true,
                    ner: true,
                    detectors: .standard,
                    aliases: cur.aliases,
                    scopes: cur.scopes
                )
            }
        }
        if let r = payload["rehydrate"] as? Bool { cur.rehydrate = r }
        if let m = payload["maskLocalPaths"] as? Bool { cur.maskLocalPaths = m }
        if let n = payload["ner"] as? Bool { cur.ner = n }
        if let s = payload["stripClientHeaders"] as? Bool { cur.stripClientHeaders = s }
        if let z = payload["forceZeroRetention"] as? Bool { cur.forceZeroRetention = z }
        if let q = payload["requireOutboundProxy"] as? Bool { cur.requireOutboundProxy = q }
        if let det = payload["detectors"] as? [String: String] {
            if let v = det["secrets"] { cur.detectors.secrets = v }
            if let v = det["emails"] { cur.detectors.emails = v }
            if let v = det["phones"] { cur.detectors.phones = v }
            if let v = det["ips"] { cur.detectors.ips = v }
            if let v = det["creditCards"] { cur.detectors.creditCards = v }
            if let v = det["ibans"] { cur.detectors.ibans = v }
            if let v = det["ssns"] { cur.detectors.ssns = v }
        }
        if let notif = payload["notifications"] as? [String: Bool] {
            var n = cur.effectiveNotifications
            if let v = notif["onBlocked"] { n.onBlocked = v }
            if let v = notif["onMasked"] { n.onMasked = v }
            if let v = notif["sound"] { n.sound = v }
            cur.notifications = n
        }
        if let al = payload["aliases"] as? [String: String] {
            cur.aliases = al
        }
        disk.privacy = cur
        try? saveDiskStateStruct(disk)
        privacy = cur
    }

    func providerPrivacyMode(_ providerId: String) -> String {
        if let ov = privacy.scopes?.providers?[providerId]?.mode {
            return ov
        }
        return "inherit"
    }

    func setProviderPrivacyMode(providerId: String, mode: String) async {
        var provScopes = privacy.scopes?.providers ?? [:]
        if mode == "inherit" {
            provScopes.removeValue(forKey: providerId)
        } else {
            var entry = provScopes[providerId] ?? PrivacyScopeOverride(mode: nil, requireOutboundProxy: nil)
            entry.mode = mode
            provScopes[providerId] = entry
        }
        var encodedScopes: [String: [String: Any]] = [:]
        for (pid, ov) in provScopes {
            var d: [String: Any] = [:]
            if let m = ov.mode { d["mode"] = m }
            if let r = ov.requireOutboundProxy { d["requireOutboundProxy"] = r }
            encodedScopes[pid] = d
        }
        await updatePrivacyPatch(["scopes": ["providers": encodedScopes]])
    }

    func previewPrivacy(text: String) async -> PrivacyPreviewResponse? {
        guard proxyRunning else { return nil }
        if let (code, data) = try? await ipcRequest(
            path: "/_llmp/privacy/preview",
            method: "POST",
            body: ["text": text],
            timeout: 3.0
        ),
        code == 200,
        let decoded = try? JSONDecoder().decode(PrivacyPreviewResponse.self, from: data) {
            return decoded
        }
        return nil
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

    func setDeepInspect(minutes: Int) async {
        guard proxyRunning else { return }
        if let (code, data) = try? await ipcRequest(
            path: "/_llmp/debug-inspect",
            method: "POST",
            body: ["minutes": minutes]
        ),
        code == 200,
        let decoded = try? JSONDecoder().decode(DeepInspectStatus.self, from: data) {
            deepInspect = decoded
            await refresh()
        }
    }

    func deleteActivity(id: String) async {
        if proxyRunning,
           let (code, _) = try? await ipcRequest(path: "/_llmp/activity/\(id)", method: "DELETE"),
           code == 200 {
            activity.removeAll(where: { $0.id == id })
            return
        }
        activity.removeAll(where: { $0.id == id })
        let actURL = dataDir.appendingPathComponent("activity.jsonl")
        if activity.isEmpty {
            try? FileManager.default.removeItem(at: actURL)
        } else if let raw = try? String(contentsOf: actURL, encoding: .utf8) {
            let kept = raw
                .split(separator: "\n")
                .filter { !$0.contains("\"\(id)\"") }
                .joined(separator: "\n")
            try? (kept.isEmpty ? "" : "\(kept)\n").write(to: actURL, atomically: true, encoding: .utf8)
        }
    }

    func clearActivity() async {
        if proxyRunning {
            _ = try? await ipcRequest(path: "/_llmp/activity", method: "DELETE")
        }
        let actURL = dataDir.appendingPathComponent("activity.jsonl")
        try? FileManager.default.removeItem(at: actURL)
        activity = []
    }

    @discardableResult
    func mintKey(name: String, allowedProviders: [String], maxRequests: Int?, maxTokens: Int?) async -> IPCMintResponse? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }
        let provs = allowedProviders.isEmpty ? providers.map(\.id) : allowedProviders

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
                return minted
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
        return IPCMintResponse(token: token, key: item)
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
