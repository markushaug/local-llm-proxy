import AppKit
import CoreML
import CryptoKit
import Foundation

@MainActor
extension CompanionViewModel {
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

    var neuralModelDir: URL {
        dataDir.appendingPathComponent("models/pii-ane-256")
    }

    func refreshNeuralModelFromDisk() {
        let dir = neuralModelDir
        let fm = FileManager.default
        let tokOk = fm.fileExists(atPath: dir.appendingPathComponent("tokenizer.json").path)
        let cfgOk = fm.fileExists(atPath: dir.appendingPathComponent("config.json").path)
        let compiledOk = fm.fileExists(atPath: dir.appendingPathComponent("pilot_ane_256.mlmodelc").path)
        let weightOk = fm.fileExists(atPath: dir.appendingPathComponent("pilot_ane_256.mlpackage/Data/com.apple.CoreML/weights/weight.bin").path)
        neuralModel = NeuralModelStatus(
            installed: tokOk && cfgOk && (compiledOk || weightOk),
            compiled: compiledOk,
            modelId: "crp4222/privaite-pii-minilm",
            license: "BSD-3-Clause"
        )
    }

    func revealNeuralModelInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([neuralModelDir])
    }

    func removeNeuralModel() {
        try? FileManager.default.removeItem(at: neuralModelDir)
        refreshNeuralModelFromDisk()
    }

    func downloadNeuralModel() async {
        guard !downloadingNeuralModel else { return }
        downloadingNeuralModel = true
        neuralDownloadError = nil
        neuralDownloadProgress = 0.01
        neuralDownloadStatus = "Preparing download…"
        defer { downloadingNeuralModel = false }

        let base = "https://huggingface.co/crp4222/privaite-pii-minilm/resolve/e7ea9dd38cd6d03198aeba57174a1d6d3a95618d"
        let smallFiles: [(remote: String, local: String, label: String)] = [
            ("LICENSE", "LICENSE", "License"),
            ("NOTICE", "NOTICE", "Attribution"),
            ("config.json", "config.json", "Model config"),
            ("tokenizer.json", "tokenizer.json", "Multilingual tokenizer"),
            ("coreml/pilot_ane_256.mlpackage/Manifest.json", "pilot_ane_256.mlpackage/Manifest.json", "CoreML manifest"),
            ("coreml/pilot_ane_256.mlpackage/Data/com.apple.CoreML/model.mlmodel", "pilot_ane_256.mlpackage/Data/com.apple.CoreML/model.mlmodel", "CoreML graph")
        ]
        let weightRemote = "coreml/pilot_ane_256.mlpackage/Data/com.apple.CoreML/weights/weight.bin"
        let weightLocal = "pilot_ane_256.mlpackage/Data/com.apple.CoreML/weights/weight.bin"

        let envToken = ProcessInfo.processInfo.environment["HF_TOKEN"]
            ?? ProcessInfo.processInfo.environment["HUGGING_FACE_HUB_TOKEN"]
        let authToken = (envToken?.isEmpty == false) ? envToken : nil

        let dir = neuralModelDir
        let fm = FileManager.default

        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)

            var alreadyBytes: Int64 = 0
            for f in smallFiles {
                let dest = dir.appendingPathComponent(f.local)
                if let sz = (try? fm.attributesOfItem(atPath: dest.path))?[.size] as? Int64, sz > 0 {
                    alreadyBytes += sz
                }
            }
            let weightDest = dir.appendingPathComponent(weightLocal)
            if let sz = (try? fm.attributesOfItem(atPath: weightDest.path))?[.size] as? Int64, sz > 200_000_000 {
                alreadyBytes += sz
            }

            let tracker = NeuralProgressTracker(alreadyOnDisk: alreadyBytes)

            // 1. Download metadata, CoreML graph & gzip-compressed tokenizer (16.3 MB -> 3.8 MB wire transfer)
            for f in smallFiles {
                let dest = dir.appendingPathComponent(f.local)
                if fm.fileExists(atPath: dest.path),
                   let sz = (try? fm.attributesOfItem(atPath: dest.path))?[.size] as? Int64,
                   sz > 0 {
                    continue
                }
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard let url = URL(string: "\(base)/\(f.remote)") else {
                    throw NeuralDownloadError.invalidURL("\(base)/\(f.remote)")
                }
                neuralDownloadStatus = "Downloading \(f.label)…"
                let partURL = dest.appendingPathExtension("part")
                let key = "small-\(f.local)"
                let finalBytes = try await NeuralModelDownloader.streamWithRetry(
                    urlProvider: { _ in url },
                    partURL: partURL,
                    range: nil,
                    authToken: authToken,
                    onProgress: { [weak self] curBytes in
                        let box = self
                        Task { @MainActor in
                            let snap = await tracker.updateChunk(key: key, bytes: curBytes)
                            if snap.shouldEmit {
                                box?.neuralDownloadProgress = min(0.92, Double(snap.total) / NeuralModelDownloader.expectedTotalBytes)
                            }
                        }
                    }
                )
                try? fm.removeItem(at: dest)
                try fm.moveItem(at: partURL, to: dest)
                await tracker.commitChunk(key: key, finalBytes: finalBytes)
                let snap = await tracker.updateChunk(key: "noop", bytes: 0, force: true)
                await tracker.commitChunk(key: "noop", finalBytes: 0)
                neuralDownloadProgress = min(0.92, Double(snap.total) / NeuralModelDownloader.expectedTotalBytes)
            }

            // 2. Download 224 MB FP16 Neural Engine weights via 6 parallel 16 MB resumable Range streams
            let existingWeightSize = ((try? fm.attributesOfItem(atPath: weightDest.path))?[.size] as? Int64) ?? 0
            if existingWeightSize < 200_000_000 {
                guard let weightURL = URL(string: "\(base)/\(weightRemote)") else {
                    throw NeuralDownloadError.invalidURL("\(base)/\(weightRemote)")
                }
                neuralDownloadStatus = "Downloading FP16 Neural Engine weights…"
                try await NeuralModelDownloader.downloadSegmented(
                    sourceURL: weightURL,
                    dest: weightDest,
                    label: "Neural Engine weights",
                    authToken: authToken,
                    tracker: tracker,
                    onStatus: { [weak self] frac, status in
                        let box = self
                        Task { @MainActor in
                            box?.neuralDownloadProgress = frac
                            box?.neuralDownloadStatus = status
                        }
                    }
                )
            }

            // 3. Compile `.mlpackage` -> `.mlmodelc` natively for this Mac's Apple Neural Engine
            let compiledDest = dir.appendingPathComponent("pilot_ane_256.mlmodelc")
            let pkgURL = dir.appendingPathComponent("pilot_ane_256.mlpackage")
            if !fm.fileExists(atPath: compiledDest.path), fm.fileExists(atPath: pkgURL.path) {
                neuralDownloadProgress = 0.95
                neuralDownloadStatus = "Compiling CoreML model for Apple Neural Engine…"
                let compiledTmp = try await Task.detached(priority: .userInitiated) {
                    try MLModel.compileModel(at: pkgURL)
                }.value
                try? fm.removeItem(at: compiledDest)
                try fm.moveItem(at: compiledTmp, to: compiledDest)
            }

            neuralDownloadProgress = 1.0
            neuralDownloadStatus = "Ready on Apple Neural Engine"
            refreshNeuralModelFromDisk()
            await updatePrivacyPatch(["ner": true])
        } catch {
            neuralDownloadError = "\(error.localizedDescription) — progress saved, click again to resume."
            neuralDownloadStatus = ""
        }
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

    func discoverNodeBinary() -> String? {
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

    func resolveRuntime() -> (node: String, server: String)? {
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
