import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ProvidersPaneView: View {
    @ObservedObject var vm: CompanionViewModel
    @State private var showCatalogSheet = false
    @State private var showChatGptSheet = false

    private var configuredProviders: [ProviderItem] {
        vm.providers.filter(\.configured)
    }

    private var unconfiguredProviders: [ProviderItem] {
        vm.providers.filter { !$0.configured }
    }

    private var hasChatGpt: Bool {
        vm.providers.contains(where: { $0.id == "chatgpt" && $0.configured })
    }

    var body: some View {
        Form {
            if !configuredProviders.isEmpty {
                Section {
                    ForEach(configuredProviders) { provider in
                        ProviderCleanRow(provider: provider, vm: vm)
                    }
                } header: {
                    HStack {
                        Text("Connected (macOS Keychain)")
                        Spacer()
                        Button("Add Provider…") {
                            showCatalogSheet = true
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            if !unconfiguredProviders.isEmpty {
                Section {
                    ForEach(unconfiguredProviders) { provider in
                        ProviderCleanRow(provider: provider, vm: vm)
                    }
                } header: {
                    HStack {
                        Text(configuredProviders.isEmpty ? "Providers (macOS Keychain)" : "API Keys")
                        Spacer()
                        if configuredProviders.isEmpty {
                            Button("Add Provider…") {
                                showCatalogSheet = true
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }

            Section("Subscriptions & Catalog") {
                if !hasChatGpt {
                    HStack(spacing: 10) {
                        ProviderLogoTile(providerId: "chatgpt", active: false, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ChatGPT (Plus / Pro)")
                                .font(.system(size: 13, weight: .medium))
                            Text("Sign in with OAuth — tokens saved in macOS Keychain")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Sign In…") {
                            showChatGptSheet = true
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }

                HStack(spacing: 10) {
                    IconTile(symbol: "square.grid.2x2", active: true, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("300+ Providers via models.dev")
                            .font(.system(size: 13, weight: .medium))
                        Text("Kilo Gateway, OpenRouter, OpenCode, Groq, DeepSeek, Ollama & custom URLs")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Browse…") {
                        showCatalogSheet = true
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 2)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showCatalogSheet) {
            ProviderCatalogSheet(vm: vm)
        }
        .sheet(isPresented: $showChatGptSheet) {
            ChatGptSignInSheet(vm: vm)
        }
    }
}

struct ProviderCleanRow: View {
    let provider: ProviderItem
    @ObservedObject var vm: CompanionViewModel
    @State private var showKeySheet = false
    @State private var showEditSheet = false
    @State private var showChatGptSheet = false
    @State private var showSapSheet = false
    @State private var showModelsSheet = false

    private var isChatGpt: Bool {
        provider.id == "chatgpt" || provider.protocolType == "chatgpt"
    }

    private var isSapAiCore: Bool {
        provider.id == "sap-ai-core" || provider.protocolType == "sap-ai-core"
    }

    var body: some View {
        HStack(spacing: 10) {
            ProviderLogoTile(providerId: provider.id, active: provider.configured, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(provider.label)
                        .font(.system(size: 13, weight: .medium))
                    if !provider.isBuiltIn {
                        Text(verbatim: "/\(provider.id)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    if provider.configured {
                        Text(verbatim: provider.keyHint ?? "Keychain")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    let scopeMode = vm.providerPrivacyMode(provider.id)
                    if scopeMode != "inherit" {
                        Text("Shield: \(scopeMode.capitalized)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(scopeMode == "off" ? Color.secondary : Color.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background((scopeMode == "off" ? Color.primary : Color.green).opacity(0.08))
                            .clipShape(Capsule())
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
                    Text(verbatim: provider.isBuiltIn ? "Not connected" : provider.baseUrl)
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
                    Menu("Privacy Shield") {
                        let curScope = vm.providerPrivacyMode(provider.id)
                        ForEach([
                            ("inherit", "Inherit Global (\(vm.privacy.mode.capitalized))"),
                            ("strict", "Strict (NER + Zero-Retention)"),
                            ("standard", "Standard (Secrets + PII)"),
                            ("off", "Off (Bypass Masking)")
                        ], id: \.0) { code, title in
                            Button {
                                Task { await vm.setProviderPrivacyMode(providerId: provider.id, mode: code) }
                            } label: {
                                if curScope == code {
                                    Label(title, systemImage: "checkmark")
                                } else {
                                    Text(title)
                                }
                            }
                        }
                    }
                    Divider()
                    if isChatGpt {
                        Button("Re-sign in with ChatGPT…") {
                            showChatGptSheet = true
                        }
                    } else if isSapAiCore {
                        Button("Update Service Key…") {
                            showSapSheet = true
                        }
                    } else {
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
                    }
                    Divider()
                    Button(provider.isBuiltIn ? "Remove from Keychain" : "Disconnect Provider", role: .destructive) {
                        Task { await vm.removeProviderKey(id: provider.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
            } else if isChatGpt {
                Button("Sign In…") {
                    showChatGptSheet = true
                }
                .controlSize(.small)
            } else if isSapAiCore {
                Button("Connect…") {
                    showSapSheet = true
                }
                .controlSize(.small)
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
        .sheet(isPresented: $showChatGptSheet) {
            ChatGptSignInSheet(vm: vm)
        }
        .sheet(isPresented: $showSapSheet) {
            SapAiCoreSheet(vm: vm)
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
                    let clip = NSPasteboard.general.string(forType: .string) ?? ""
                    self.value = clip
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
