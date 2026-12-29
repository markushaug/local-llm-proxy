import AppKit
import Foundation
import SwiftUI

/// Fetches and caches monochrome vector SVG logos from `https://models.dev/logos/<slug>.svg`
/// in `~/.local-llm-proxy/logos/`, rendering them as native macOS template `NSImage`s
/// that automatically adapt to Light and Dark appearances.
@MainActor
final class ProviderLogoStore: ObservableObject {
    static let shared = ProviderLogoStore()

    private let memCache = NSCache<NSString, NSImage>()
    private var inFlight: Set<String> = []
    private var failed: Set<String> = []
    private let cacheDir: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local-llm-proxy/logos", isDirectory: true)

    @Published private(set) var revision = 0

    private init() {}

    static func logoSlug(for providerId: String) -> String {
        switch providerId.lowercased() {
        case "gemini", "google": return "google"
        case "claude", "anthropic": return "anthropic"
        case "openai", "chatgpt": return "openai"
        case "together", "togetherai": return "togetherai"
        case "fireworks", "fireworks-ai": return "fireworks-ai"
        case "moonshot", "moonshotai", "kimi": return "moonshotai"
        case "sap", "aicore", "sap-ai-core": return "sap-ai-core"
        case "kilo", "kilocode": return "kilo"
        case "ollama-cloud": return "ollama"
        default: return providerId.lowercased()
        }
    }

    func image(for providerId: String) -> NSImage? {
        let slug = Self.logoSlug(for: providerId)
        if let hit = memCache.object(forKey: slug as NSString) {
            return hit
        }

        // Check disk cache synchronously (tiny <4 KB SVG file)
        let fileURL = cacheDir.appendingPathComponent("\(slug).svg")
        if let data = try? Data(contentsOf: fileURL), let img = Self.decodeTemplateSVG(data) {
            memCache.setObject(img, forKey: slug as NSString)
            return img
        }

        // Trigger background download from models.dev if not already fetched/failed
        if !inFlight.contains(slug) && !failed.contains(slug) {
            inFlight.insert(slug)
            Task { @MainActor [weak self] in
                await self?.fetchLogo(slug: slug, to: fileURL)
            }
        }
        return nil
    }

    private func fetchLogo(slug: String, to fileURL: URL) async {
        defer { inFlight.remove(slug) }
        guard let url = URL(string: "https://models.dev/logos/\(slug).svg") else {
            failed.insert(slug)
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("LocalLLMProxy/\(AppMeta.version)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let img = Self.decodeTemplateSVG(data) else {
                failed.insert(slug)
                return
            }
            try? FileManager.default.createDirectory(
                at: cacheDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? data.write(to: fileURL, options: .atomic)
            memCache.setObject(img, forKey: slug as NSString)
            revision += 1
        } catch {
            failed.insert(slug)
        }
    }

    private static func decodeTemplateSVG(_ data: Data) -> NSImage? {
        guard var svg = String(data: data, encoding: .utf8), svg.contains("<svg") else {
            return nil
        }
        // Ensure `currentColor` fills render solidly so AppKit template masking tints cleanly
        svg = svg.replacingOccurrences(of: "currentColor", with: "#000000")
        guard let normalized = svg.data(using: .utf8),
              let img = NSImage(data: normalized) else {
            return nil
        }
        img.isTemplate = true
        return img
    }
}

struct ProviderLogoTile: View {
    let providerId: String
    let active: Bool
    var size: CGFloat = 28
    @ObservedObject private var logoStore = ProviderLogoStore.shared

    var body: some View {
        let _ = logoStore.revision
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(active ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.06))
                .frame(width: size, height: size)

            if let nsImg = logoStore.image(for: providerId) {
                Image(nsImage: nsImg)
                    .resizable()
                    .renderingMode(.template)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.58, height: size * 0.58)
                    .foregroundStyle(active ? Color.primary : Color.secondary)
            } else {
                Image(systemName: Fmt.providerSymbol(providerId))
                    .font(.system(size: size * 0.45, weight: .medium))
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
            }
        }
    }
}
