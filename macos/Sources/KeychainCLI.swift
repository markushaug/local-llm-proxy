import Foundation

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
