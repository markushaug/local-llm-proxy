import AppKit
import CryptoKit
import Foundation

struct AppUpdateInfo: Equatable, Sendable {
    let version: String
    let tagName: String
    let title: String
    let releaseNotes: String
    let releaseURL: URL
    let zipDownloadURL: URL?
    let zipFileName: String?
    let checksumsURL: URL?
}

enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case available(AppUpdateInfo)
    case downloading(progress: Double)
    case verifying
    case installing
    case error(String)
}

enum UpdateVersionHelper {
    static func isNewer(candidate: String, than current: String) -> Bool {
        let a = parseComponents(candidate)
        let b = parseComponents(current)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }

    static func normalizedVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let dash = s.firstIndex(of: "-") {
            s = String(s[..<dash])
        }
        return s
    }

    private static func parseComponents(_ raw: String) -> [Int] {
        normalizedVersion(raw)
            .split(separator: ".")
            .map { Int($0.filter(\.isNumber)) ?? 0 }
    }

    static var currentArchSuffix: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    static func parseGitHubReleaseJSON(_ data: Data) -> AppUpdateInfo? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = obj["tag_name"] as? String,
              let htmlURLStr = obj["html_url"] as? String,
              let releaseURL = URL(string: htmlURLStr) else {
            return nil
        }

        if (obj["draft"] as? Bool) == true || (obj["prerelease"] as? Bool) == true {
            return nil
        }

        let version = normalizedVersion(tagName)
        guard !version.isEmpty else { return nil }

        let title = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (obj["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var zipURL: URL?
        var zipName: String?
        var fallbackZipURL: URL?
        var fallbackZipName: String?
        var checksumsURL: URL?

        if let assets = obj["assets"] as? [[String: Any]] {
            for asset in assets {
                guard let name = asset["name"] as? String,
                      let dlStr = asset["browser_download_url"] as? String,
                      let url = URL(string: dlStr),
                      isAllowedGitHubDownloadURL(url) else {
                    continue
                }
                let lower = name.lowercased()
                if lower.hasSuffix(".zip") && lower.contains("macos") {
                    if lower.contains(currentArchSuffix) && zipURL == nil {
                        zipURL = url
                        zipName = name
                    } else if fallbackZipURL == nil {
                        fallbackZipURL = url
                        fallbackZipName = name
                    }
                } else if (lower.contains("sha256") || lower.contains("checksum")) && lower.hasSuffix(".txt") && checksumsURL == nil {
                    checksumsURL = url
                }
            }
        }

        return AppUpdateInfo(
            version: version,
            tagName: tagName,
            title: (title?.isEmpty == false) ? title! : "Local LLM Proxy v\(version)",
            releaseNotes: body,
            releaseURL: releaseURL,
            zipDownloadURL: zipURL ?? fallbackZipURL,
            zipFileName: zipName ?? fallbackZipName,
            checksumsURL: checksumsURL
        )
    }

    static func expectedSHA256(forFileName fileName: String, in checksumsText: String) -> String? {
        let targetLower = fileName.lowercased()
        for rawLine in checksumsText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            var name = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("*") { name.removeFirst() }
            if name.hasPrefix("./") { name = String(name.dropFirst(2)) }
            if hash.count == 64 && hash.allSatisfy(\.isHexDigit) && name.lowercased() == targetLower {
                return hash
            }
        }
        return nil
    }

    static func isAllowedGitHubDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "github.com"
            || host == "api.github.com"
            || host == "objects.githubusercontent.com"
            || host == "release-assets.githubusercontent.com"
            || host == "codeload.github.com"
    }

    static func extractTeamIdentifier(fromCodesignOutput output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("TeamIdentifier=") {
                let value = String(line.dropFirst("TeamIdentifier=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if value.count == 10 && value != "not set" && value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                    return value
                }
            }
        }
        return nil
    }
}

@MainActor
final class UpdateChecker: NSObject, ObservableObject {
    static let shared = UpdateChecker()

    nonisolated static let repoOwner = "markushaug"
    nonisolated static let repoName = "local-llm-proxy"
    nonisolated static let expectedBundleID = "com.haugmarkus.local-llm-proxy"
    nonisolated static let expectedDeveloperTeamID = "UQRGU2BFFE"
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!
    static let releasesPageURL = URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!

    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var lastCheckedAt: Date?
    @Published var autoCheckEnabled: Bool {
        didSet {
            defaults.set(autoCheckEnabled, forKey: autoCheckKey)
        }
    }

    private let defaults = UserDefaults.standard
    private let lastCheckKey = "llmp_lastUpdateCheckTimestamp_v1"
    private let autoCheckKey = "llmp_autoCheckUpdates_v1"
    private let autoCheckInterval: TimeInterval = 24 * 60 * 60
    private var activeTask: Task<Void, Never>?

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? AppMeta.version
    }

    var availableUpdate: AppUpdateInfo? {
        if case let .available(info) = state { return info }
        return nil
    }

    private override init() {
        let hasSavedPref = UserDefaults.standard.object(forKey: "llmp_autoCheckUpdates_v1") != nil
        self.autoCheckEnabled = hasSavedPref ? UserDefaults.standard.bool(forKey: "llmp_autoCheckUpdates_v1") : true
        super.init()
        let ts = defaults.double(forKey: lastCheckKey)
        if ts > 0 {
            lastCheckedAt = Date(timeIntervalSince1970: ts)
        }
    }

    func scheduleAutomaticCheckIfNeeded() {
        guard autoCheckEnabled else { return }
        if let last = lastCheckedAt, Date().timeIntervalSince(last) < autoCheckInterval {
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, self.autoCheckEnabled else { return }
            self.checkForUpdates(userInitiated: false)
        }
    }

    func checkForUpdates(userInitiated: Bool) {
        if case .checking = state { return }
        if case .downloading = state { return }
        if case .verifying = state { return }
        if case .installing = state { return }

        state = .checking

        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var req = URLRequest(url: Self.latestReleaseAPIURL)
                req.timeoutInterval = 12
                req.cachePolicy = .reloadIgnoringLocalCacheData
                req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                req.setValue("LocalLLMProxy/\(self.currentVersion)", forHTTPHeaderField: "User-Agent")

                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw UpdateError.network("Unexpected response from GitHub.")
                }

                if http.statusCode == 404 {
                    self.recordCheckTimestamp()
                    self.state = userInitiated ? .upToDate(currentVersion: self.currentVersion) : .idle
                    return
                }
                guard (200...299).contains(http.statusCode) else {
                    throw UpdateError.network("GitHub returned HTTP \(http.statusCode).")
                }

                guard let release = UpdateVersionHelper.parseGitHubReleaseJSON(data) else {
                    self.recordCheckTimestamp()
                    self.state = userInitiated ? .upToDate(currentVersion: self.currentVersion) : .idle
                    return
                }

                self.recordCheckTimestamp()
                if UpdateVersionHelper.isNewer(candidate: release.version, than: self.currentVersion) {
                    self.state = .available(release)
                } else {
                    self.state = userInitiated ? .upToDate(currentVersion: self.currentVersion) : .idle
                }
            } catch is CancellationError {
                self.state = .idle
            } catch {
                self.state = userInitiated ? .error(error.localizedDescription) : .idle
            }
        }
    }

    func downloadAndInstall(_ update: AppUpdateInfo) {
        guard let zipURL = update.zipDownloadURL,
              UpdateVersionHelper.isAllowedGitHubDownloadURL(zipURL) else {
            NSWorkspace.shared.open(update.releaseURL)
            return
        }

        state = .downloading(progress: 0.02)
        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let tempDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("LocalLLMProxyUpdate-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(
                    at: tempDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )

                let fileName = update.zipFileName ?? "LocalLLMProxy-v\(update.version)-macos-arm64.zip"
                let zipDest = tempDir.appendingPathComponent(fileName)

                // 1. Download release ZIP with HTTPS GitHub host pinning
                try await self.downloadFile(from: zipURL, to: zipDest) { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        self?.state = .downloading(progress: fraction)
                    }
                }
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: zipDest.path)

                // 2. Verify SHA-256 against SHA256SUMS.txt
                self.state = .verifying
                if let checksumsURL = update.checksumsURL {
                    guard UpdateVersionHelper.isAllowedGitHubDownloadURL(checksumsURL) else {
                        try? FileManager.default.removeItem(at: tempDir)
                        throw UpdateError.verification("Refused untrusted checksums URL.")
                    }
                    let csData = try await self.fetchPinnedGitHubData(from: checksumsURL)
                    guard let csText = String(data: csData, encoding: .utf8),
                          let expected = UpdateVersionHelper.expectedSHA256(forFileName: fileName, in: csText) else {
                        try? FileManager.default.removeItem(at: tempDir)
                        throw UpdateError.verification("Missing SHA-256 checksum for \(fileName).")
                    }
                    let actual = try await Task.detached(priority: .userInitiated) {
                        try Self.sha256Hex(ofFileAt: zipDest)
                    }.value
                    guard actual == expected else {
                        try? FileManager.default.removeItem(at: tempDir)
                        throw UpdateError.verification("SHA-256 checksum mismatch.")
                    }
                }

                // 3. Extract ZIP & verify bundle identifier + code signature
                let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
                try FileManager.default.createDirectory(
                    at: extractDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )

                let extractOK = await Task.detached(priority: .userInitiated) {
                    Self.runProcess("/usr/bin/ditto", ["-x", "-k", zipDest.path, extractDir.path]) == 0
                }.value

                guard extractOK else {
                    try? FileManager.default.removeItem(at: tempDir)
                    throw UpdateError.verification("Could not extract downloaded archive.")
                }

                let extractedApp = extractDir.appendingPathComponent("LocalLLMProxy.app")
                guard FileManager.default.fileExists(atPath: extractedApp.path) else {
                    try? FileManager.default.removeItem(at: tempDir)
                    throw UpdateError.verification("Archive did not contain LocalLLMProxy.app.")
                }

                let bundleID = Bundle(url: extractedApp)?.bundleIdentifier
                guard bundleID == Self.expectedBundleID else {
                    try? FileManager.default.removeItem(at: tempDir)
                    throw UpdateError.verification("Unexpected bundle identifier in update.")
                }

                // Enforce strict Developer ID + notarization check whenever current app is Developer ID signed
                // (never allow downgrading a signed install to an unsigned build)
                let currentTeam = Self.bundleTeamIdentifier(at: Bundle.main.bundleURL)
                let extractedTeam = Self.bundleTeamIdentifier(at: extractedApp)
                let requireDeveloperID = (currentTeam != nil) || (extractedTeam != nil)
                let expectedTeam = currentTeam ?? Self.expectedDeveloperTeamID

                let verificationError: String? = await Task.detached(priority: .userInitiated) {
                    if requireDeveloperID {
                        let requirement = "anchor apple generic and identifier \"\(Self.expectedBundleID)\" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.13] and certificate leaf[subject.OU] = \"\(expectedTeam)\""
                        guard Self.runProcess("/usr/bin/codesign", [
                            "--verify", "--deep", "--strict", "-R", requirement, extractedApp.path
                        ]) == 0 else {
                            return "Developer ID signature verification failed."
                        }
                        guard Self.runProcess("/usr/sbin/spctl", [
                            "--assess", "--type", "execute", extractedApp.path
                        ]) == 0 else {
                            return "Apple notarization verification failed."
                        }
                    } else {
                        guard Self.runProcess("/usr/bin/codesign", [
                            "--verify", "--deep", "--strict", extractedApp.path
                        ]) == 0 else {
                            return "Code signature verification failed."
                        }
                    }
                    return nil
                }.value

                if let verificationError {
                    try? FileManager.default.removeItem(at: tempDir)
                    throw UpdateError.verification(verificationError)
                }

                // 4. Determine writable target .app path
                let currentBundleURL = Bundle.main.bundleURL
                guard currentBundleURL.pathExtension == "app",
                      FileManager.default.isWritableFile(atPath: currentBundleURL.deletingLastPathComponent().path) else {
                    NSWorkspace.shared.activateFileViewerSelecting([extractedApp])
                    self.state = .available(update)
                    return
                }

                // 5. Detached atomic swap + relaunch helper
                self.state = .installing
                let scriptURL = tempDir.appendingPathComponent("apply-update.sh")
                let pid = ProcessInfo.processInfo.processIdentifier
                let script = """
                #!/bin/sh
                set -e
                PID="$1"
                SRC_APP="$2"
                DST_APP="$3"
                TEMP_DIR="$4"

                i=0
                while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 150 ]; do
                  sleep 0.1
                  i=$((i + 1))
                done

                STAGE_APP="${DST_APP}.updating"
                BACKUP_APP="${DST_APP}.backup"
                rm -rf "$STAGE_APP" "$BACKUP_APP"
                /usr/bin/ditto "$SRC_APP" "$STAGE_APP"
                /usr/bin/xattr -dr com.apple.quarantine "$STAGE_APP" 2>/dev/null || true

                if [ -d "$DST_APP" ]; then
                  mv "$DST_APP" "$BACKUP_APP"
                fi
                if mv "$STAGE_APP" "$DST_APP"; then
                  rm -rf "$BACKUP_APP"
                else
                  [ -d "$BACKUP_APP" ] && mv "$BACKUP_APP" "$DST_APP"
                fi

                rm -rf "$TEMP_DIR" 2>/dev/null || true
                open "$DST_APP"
                """
                try script.write(to: scriptURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

                let helper = Process()
                helper.executableURL = URL(fileURLWithPath: "/bin/sh")
                helper.arguments = [
                    scriptURL.path,
                    "\(pid)",
                    extractedApp.path,
                    currentBundleURL.path,
                    tempDir.path
                ]
                helper.standardOutput = FileHandle.nullDevice
                helper.standardError = FileHandle.nullDevice
                try helper.run()

                NSApp.terminate(nil)
            } catch is CancellationError {
                self.state = .available(update)
            } catch {
                self.state = .error(error.localizedDescription)
            }
        }
    }

    private func recordCheckTimestamp() {
        let now = Date()
        lastCheckedAt = now
        defaults.set(now.timeIntervalSince1970, forKey: lastCheckKey)
    }

    private func fetchPinnedGitHubData(from url: URL) async throws -> Data {
        final class RedirectGuardDelegate: NSObject, URLSessionTaskDelegate, Sendable {
            func urlSession(
                _ session: URLSession,
                task: URLSessionTask,
                willPerformHTTPRedirection response: HTTPURLResponse,
                newRequest request: URLRequest,
                completionHandler: @escaping (URLRequest?) -> Void
            ) {
                if let target = request.url, UpdateVersionHelper.isAllowedGitHubDownloadURL(target) {
                    completionHandler(request)
                } else {
                    completionHandler(nil)
                }
            }
        }

        let delegate = RedirectGuardDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("LocalLLMProxy/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw UpdateError.network("Failed to fetch release checksums from GitHub.")
        }
        return data
    }

    private func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
            let onProgress: @Sendable (Double) -> Void
            var continuation: CheckedContinuation<URL, Error>?
            let destination: URL

            init(destination: URL, onProgress: @escaping @Sendable (Double) -> Void) {
                self.destination = destination
                self.onProgress = onProgress
            }

            func urlSession(
                _ session: URLSession,
                task: URLSessionTask,
                willPerformHTTPRedirection response: HTTPURLResponse,
                newRequest request: URLRequest,
                completionHandler: @escaping (URLRequest?) -> Void
            ) {
                if let target = request.url, UpdateVersionHelper.isAllowedGitHubDownloadURL(target) {
                    completionHandler(request)
                } else {
                    completionHandler(nil)
                }
            }

            func urlSession(
                _ session: URLSession,
                downloadTask: URLSessionDownloadTask,
                didWriteData bytesWritten: Int64,
                totalBytesWritten: Int64,
                totalBytesExpectedToWrite: Int64
            ) {
                guard totalBytesExpectedToWrite > 0 else { return }
                let fraction = min(1.0, max(0.02, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
                onProgress(fraction)
            }

            func urlSession(
                _ session: URLSession,
                downloadTask: URLSessionDownloadTask,
                didFinishDownloadingTo location: URL
            ) {
                do {
                    if let http = downloadTask.response as? HTTPURLResponse,
                       !(200...299).contains(http.statusCode) {
                        throw UpdateError.network("Download failed with HTTP \(http.statusCode).")
                    }
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: location, to: destination)
                    continuation?.resume(returning: destination)
                    continuation = nil
                } catch {
                    continuation?.resume(throwing: error)
                    continuation = nil
                }
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
                if let error, let cont = continuation {
                    cont.resume(throwing: error)
                    continuation = nil
                }
            }
        }

        let delegate = ProgressDelegate(destination: destination, onProgress: onProgress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        _ = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            delegate.continuation = cont
            var req = URLRequest(url: url)
            req.setValue("LocalLLMProxy/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            session.downloadTask(with: req).resume()
        }
    }

    nonisolated private static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 65_536)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func bundleTeamIdentifier(at bundleURL: URL) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-dv", bundleURL.path]
        let pipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let errData = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let text = String(data: errData, encoding: .utf8) else { return nil }
            return UpdateVersionHelper.extractTeamIdentifier(fromCodesignOutput: text)
        } catch {
            return nil
        }
    }

    @discardableResult
    nonisolated private static func runProcess(_ path: String, _ args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }
}

private enum UpdateError: LocalizedError {
    case network(String)
    case verification(String)

    var errorDescription: String? {
        switch self {
        case .network(let msg): return msg
        case .verification(let msg): return msg
        }
    }
}
