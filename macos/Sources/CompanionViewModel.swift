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
    @Published var neuralModel = NeuralModelStatus(installed: false, compiled: false, modelId: nil, license: nil)
    @Published var downloadingNeuralModel = false
    @Published var neuralDownloadProgress: Double = 0
    @Published var neuralDownloadStatus: String = ""
    @Published var neuralDownloadError: String? = nil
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
        refreshNeuralModelFromDisk()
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

    func readAdminToken() -> String? {
        let tokenURL = dataDir.appendingPathComponent("admin.token")
        guard let raw = try? String(contentsOf: tokenURL, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func detectPort() -> Int {
        let pidURL = dataDir.appendingPathComponent("proxy.pid")
        if let data = try? Data(contentsOf: pidURL),
           let info = try? JSONDecoder().decode(PidInfo.self, from: data),
           info.port > 0 {
            return info.port
        }
        return 8787
    }

    func ipcRequest(path: String, method: String = "GET", body: [String: Any]? = nil, timeout: TimeInterval = 2.0) async throws -> (Int, Data) {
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
            if let nm = decoded.neuralModel {
                neuralModel = nm
            } else {
                refreshNeuralModelFromDisk()
            }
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
        refreshNeuralModelFromDisk()
    }

    func setRunning(_ running: Bool, pid: Int?) {
        let changed = (proxyRunning != running)
        proxyRunning = running
        proxyPid = pid
        if changed {
            onRunningChanged?(running)
        }
    }

    func sortProviders(_ list: [ProviderItem]) -> [ProviderItem] {
        let builtIns = CompanionViewModel.providerOrder.compactMap { id in
            list.first(where: { $0.id == id })
        }
        let customs = list
            .filter { !CompanionViewModel.providerOrder.contains($0.id) }
            .sorted { $0.id < $1.id }
        return builtIns + customs
    }

    // MARK: - Offline Disk Fallback

    func loadDiskStateStruct() -> DiskState {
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

    func saveDiskStateStruct(_ disk: DiskState) throws {
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stateURL = dataDir.appendingPathComponent("state.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(disk)
        try data.write(to: stateURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
    }

    func loadOfflineDiskState() {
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

}
