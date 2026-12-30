import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - ChatGPT Plus / Pro OAuth Sheet

struct ChatGptSignInSheet: View {
    @ObservedObject var vm: CompanionViewModel
    var onFinished: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var waiting = false
    @State private var errorMsg: String? = nil
    @State private var statusText = "Sign in through your browser using OpenAI's official Codex OAuth flow."
    @State private var pollTask: Task<Void, Never>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ProviderLogoTile(providerId: "chatgpt", active: true, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sign in with ChatGPT")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Use your ChatGPT Plus or Pro subscription via Keychain OAuth")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if waiting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                if let err = errorMsg {
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack {
                Button("Import ~/.codex/auth.json") {
                    errorMsg = nil
                    Task {
                        if let err = await vm.importCodexSession() {
                            errorMsg = err
                        } else {
                            finish()
                        }
                    }
                }
                .controlSize(.small)
                .disabled(waiting)

                Spacer()

                Button("Cancel") {
                    pollTask?.cancel()
                    finish()
                }
                .keyboardShortcut(.cancelAction)

                Button(waiting ? "Waiting for Browser…" : "Sign in with Browser") {
                    startLogin()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(waiting)
            }
        }
        .padding(20)
        .frame(width: 450)
        .onDisappear {
            pollTask?.cancel()
        }
    }

    private func startLogin() {
        errorMsg = nil
        waiting = true
        statusText = "Waiting for sign-in in your browser (localhost:1455)…"

        pollTask?.cancel()
        pollTask = Task { @MainActor in
            if let err = await vm.startChatGptOAuth() {
                errorMsg = err
                waiting = false
                statusText = "Sign-in could not start."
                return
            }

            for _ in 0..<180 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if let st = await vm.pollChatGptOAuthStatus() {
                    if st.status == "completed" {
                        waiting = false
                        finish()
                        return
                    }
                    if st.status == "error" {
                        waiting = false
                        errorMsg = st.error ?? "Sign-in failed."
                        statusText = "Sign-in did not complete."
                        return
                    }
                }
            }

            waiting = false
            errorMsg = "Timed out waiting for browser callback."
        }
    }

    private func finish() {
        if let onFinished { onFinished() } else { dismiss() }
    }
}

// MARK: - SAP AI Core Service Key Sheet

struct SapAiCoreSheet: View {
    @ObservedObject var vm: CompanionViewModel
    var onFinished: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var serviceKeyJson = ""
    @State private var resourceGroup = "default"
    @State private var loadedFileName: String? = nil
    @State private var errorMsg: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ProviderLogoTile(providerId: "sap-ai-core", active: true, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect SAP AI Core")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Service key JSON is stored only in macOS Keychain")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button("Choose aicore-service-key.json…") {
                    pickServiceKeyFile()
                }
                .controlSize(.small)

                Button("Paste JSON") {
                    let clip = NSPasteboard.general.string(forType: .string) ?? ""
                    serviceKeyJson = clip
                    loadedFileName = "From Clipboard"
                }
                .controlSize(.small)

                Spacer()

                if let file = loadedFileName {
                    Label(file, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Service Key JSON")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TextEditor(text: $serviceKeyJson)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(height: 115)
                    .padding(4)
                    .background(Color.primary.opacity(0.045))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Form {
                TextField("Resource Group:", text: $resourceGroup, prompt: Text("default"))
                    .font(.system(size: 12, design: .monospaced))
            }
            .formStyle(.columns)

            if let err = errorMsg {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            HStack {
                Spacer()
                Button("Cancel") { finish() }
                    .keyboardShortcut(.cancelAction)
                Button("Save to Keychain") {
                    errorMsg = nil
                    Task {
                        if let err = await vm.saveSapAiCore(
                            serviceKeyJson: serviceKeyJson,
                            resourceGroup: resourceGroup
                        ) {
                            errorMsg = err
                        } else {
                            finish()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(serviceKeyJson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 470)
    }

    private func pickServiceKeyFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Select your SAP AI Core service key JSON file"
        if panel.runModal() == .OK, let url = panel.url {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                serviceKeyJson = text
                loadedFileName = url.lastPathComponent
                errorMsg = nil
            } else {
                errorMsg = "Could not read selected file."
            }
        }
    }

    private func finish() {
        if let onFinished { onFinished() } else { dismiss() }
    }
}
