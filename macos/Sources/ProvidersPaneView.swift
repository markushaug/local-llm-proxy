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

// MARK: - Searchable 300+ Provider Catalog Browser

struct ProviderCatalogSheet: View {
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var selectedCategory = "all"
    @State private var pickedProvider: CatalogProviderItem? = nil
    @State private var showCustomForm = false

    private var filteredCatalog: [CatalogProviderItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = vm.providerCatalog.filter { $0.builtIn != true }
        let byCategory = selectedCategory == "all"
            ? base
            : base.filter { ($0.category ?? "cloud") == selectedCategory }
        guard !q.isEmpty else { return Array(byCategory.prefix(80)) }
        return byCategory.filter {
            $0.id.lowercased().contains(q) ||
            $0.label.lowercased().contains(q) ||
            ($0.description?.lowercased().contains(q) ?? false) ||
            $0.baseUrl.lowercased().contains(q)
        }
    }

    var body: some View {
        if let picked = pickedProvider {
            if picked.id == "chatgpt" || picked.protocolType == "chatgpt" {
                ChatGptSignInSheet(vm: vm) { dismiss() }
            } else if picked.id == "sap-ai-core" || picked.protocolType == "sap-ai-core" {
                SapAiCoreSheet(vm: vm) { dismiss() }
            } else {
                CustomProviderSheet(vm: vm, existing: nil, preset: picked) { dismiss() }
            }
        } else if showCustomForm {
            CustomProviderSheet(vm: vm, existing: nil, preset: nil) { dismiss() }
        } else {
            browserView
        }
    }

    private var browserView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Add Provider")
                    .font(.headline)
                if vm.loadingCatalog {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(verbatim: String(vm.providerCatalog.count))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search Kilo, OpenRouter, Groq…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(Color.primary.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(width: 225)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            HStack(spacing: 6) {
                ForEach([
                    ("all", "All"),
                    ("gateway", "Gateways"),
                    ("cloud", "Cloud"),
                    ("local", "Local")
                ], id: \.0) { key, title in
                    SelectableChip(title: title, selected: selectedCategory == key) {
                        selectedCategory = key
                    }
                }
                Spacer()
                Button("Custom URL…") {
                    showCustomForm = true
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            Divider()

            if filteredCatalog.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Provider", systemImage: "magnifyingglass")
                } actions: {
                    Button("Add Custom Endpoint…") {
                        showCustomForm = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                List(filteredCatalog) { item in
                    let alreadyAdded = vm.providers.contains(where: { $0.id == item.id && $0.configured })
                    HStack(spacing: 10) {
                        ProviderLogoTile(providerId: item.id, active: alreadyAdded, size: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.label)
                                    .font(.system(size: 13, weight: .medium))
                                if item.authType == "oauth" {
                                    Text("OAuth")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.12))
                                        .clipShape(Capsule())
                                } else if item.authType == "service-key" {
                                    Text("Service Key")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06))
                                        .clipShape(Capsule())
                                } else if let count = item.modelCount, count > 0 {
                                    Text(verbatim: "\(count) models")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06))
                                        .clipShape(Capsule())
                                }
                                if alreadyAdded {
                                    Text("Connected")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1)
                                        .background(Color.green.opacity(0.12))
                                        .clipShape(Capsule())
                                }
                            }
                            Text(verbatim: item.description ?? item.baseUrl)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Button(alreadyAdded ? "Manage" : (item.authType == "oauth" ? "Sign In" : "Add")) {
                            pickedProvider = item
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 3)
                }
                .listStyle(.inset)
            }

            Divider()

            HStack {
                Button("Sync models.dev") {
                    Task { await vm.loadProviderCatalog(forceRefresh: true) }
                }
                .controlSize(.small)
                .disabled(vm.loadingCatalog)

                Spacer()

                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 540, height: 440)
        .task {
            await vm.loadProviderCatalog(forceRefresh: false)
        }
    }
}

struct CustomProviderSheet: View {
    @ObservedObject var vm: CompanionViewModel
    let existing: ProviderItem?
    var preset: CatalogProviderItem? = nil
    var onFinished: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var label = ""
    @State private var slug = ""
    @State private var slugEditedManually = false
    @State private var protocolType = "openai"
    @State private var baseUrl = ""
    @State private var apiKey = ""
    @State private var errorMsg: String? = nil

    private var isLocalUrl: Bool {
        guard let host = URL(string: baseUrl.trimmingCharacters(in: .whitespaces))?.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    private static func slugify(_ input: String) -> String {
        let lower = input.lowercased()
        let replaced = lower.replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        let trimmed = replaced.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return String(trimmed.prefix(24))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ProviderLogoTile(providerId: slug.isEmpty ? "custom" : slug, active: true, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(existing != nil ? "Edit \(existing!.label)" : (preset != nil ? "Connect \(preset!.label)" : "Custom Provider"))
                        .font(.system(size: 15, weight: .semibold))
                    Text("API key is saved in macOS Keychain")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            Form {
                TextField("Name:", text: $label, prompt: Text("Kilo Gateway, OpenRouter, vLLM"))
                    .onChange(of: label) { _, newValue in
                        if existing == nil && preset == nil && !slugEditedManually {
                            slug = CustomProviderSheet.slugify(newValue)
                        }
                    }

                if existing == nil && preset == nil {
                    TextField("ID:", text: $slug, prompt: Text("kilo"))
                        .font(.system(size: 12, design: .monospaced))
                } else {
                    LabeledContent("ID:") {
                        Text(verbatim: slug)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                Picker("Format:", selection: $protocolType) {
                    Text("OpenAI Compatible").tag("openai")
                    Text("Anthropic Compatible").tag("anthropic")
                }

                TextField("Base URL:", text: $baseUrl, prompt: Text("https://api.example.com/v1"))
                    .font(.system(size: 12, design: .monospaced))

                SecureField(
                    "API Key:",
                    text: $apiKey,
                    prompt: Text(existing != nil ? "Leave blank to keep existing key" : (isLocalUrl ? "Optional for localhost" : "Saved to macOS Keychain"))
                )
            }
            .formStyle(.columns)

            if let err = errorMsg {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            HStack {
                Button("Paste Key") {
                    let clip = NSPasteboard.general.string(forType: .string) ?? ""
                    self.apiKey = clip
                }
                Spacer()
                Button("Cancel") {
                    if let onFinished { onFinished() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                Button("Save to Keychain") {
                    errorMsg = nil
                    Task {
                        if let err = await vm.saveCustomProvider(
                            id: slug,
                            label: label.isEmpty ? slug : label,
                            baseUrl: baseUrl,
                            protocolType: protocolType,
                            rawKey: apiKey
                        ) {
                            errorMsg = err
                        } else {
                            if let onFinished { onFinished() } else { dismiss() }
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(slug.trimmingCharacters(in: .whitespaces).isEmpty || baseUrl.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 450)
        .onAppear {
            if let ex = existing {
                label = ex.label
                slug = ex.id
                protocolType = ex.protocolType ?? "openai"
                baseUrl = ex.baseUrl
                slugEditedManually = true
            } else if let p = preset {
                label = p.label
                slug = p.id
                protocolType = p.protocolType ?? "openai"
                baseUrl = p.baseUrl
                slugEditedManually = true
            }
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

struct ProviderModelsSheet: View {
    let provider: ProviderItem
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var loading = true
    @State private var errorMessage: String? = nil
    @State private var models: [ProviderModelItem] = []
    @State private var filterText = ""
    @State private var copiedId: String? = nil

    private var filteredModels: [ProviderModelItem] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return models }
        return models.filter {
            $0.id.lowercased().contains(q) ||
            ($0.displayName?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ProviderLogoTile(providerId: provider.id, active: true, size: 24)
                Text("\(provider.label) Models")
                    .font(.headline)
                if !loading && errorMessage == nil {
                    Text(verbatim: String(filteredModels.count))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Filter", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !filterText.isEmpty {
                        Button {
                            filterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(width: 175)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if loading {
                VStack {
                    ProgressView()
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = errorMessage {
                ContentUnavailableView {
                    Label("Unable to Load Models", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(err)
                } actions: {
                    Button("Retry") {
                        Task { await load() }
                    }
                }
            } else if filteredModels.isEmpty {
                ContentUnavailableView.search(text: filterText)
            } else {
                List(filteredModels) { model in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: model.id)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .textSelection(.enabled)
                            if let dn = model.displayName, !dn.isEmpty, dn != model.id {
                                Text(dn)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let ctx = model.inputTokenLimit, ctx > 0 {
                            Text("\(Fmt.compact(ctx)) ctx")
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.05))
                                .clipShape(Capsule())
                        }
                        Button(copiedId == model.id ? "Copied" : "Copy") {
                            vm.copyToClipboard(model.id)
                            copiedId = model.id
                        }
                        .controlSize(.mini)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }

            Divider()

            HStack {
                Button("Refresh") {
                    Task { await load() }
                }
                .controlSize(.small)
                .disabled(loading)

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 510, height: 400)
        .task {
            await load()
        }
    }

    private func load() async {
        loading = true
        errorMessage = nil
        let res = await vm.fetchModels(providerId: provider.id)
        loading = false
        if res.ok {
            models = res.models
        } else {
            errorMessage = res.error ?? "Unable to load models"
        }
    }
}
