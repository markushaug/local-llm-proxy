import AppKit
import Foundation

@MainActor
extension CompanionViewModel {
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

}
