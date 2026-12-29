import SwiftUI

struct KeysPaneView: View {
    @ObservedObject var vm: CompanionViewModel
    @State private var showMintSheet = false
    @State private var editingQuotaKey: VirtualKeyItem? = nil

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    StatusDot(active: vm.proxyRunning, size: 9)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(vm.proxyRunning ? "Proxy Running" : "Proxy Stopped")
                            .font(.system(size: 13, weight: .semibold))
                        HStack(spacing: 6) {
                            EndpointCopyPill(vm: vm)
                            Button {
                                vm.openPanel(.privacy)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: vm.privacy.mode == "off" ? "shield.slash" : "shield.lefthalf.filled")
                                        .font(.system(size: 9.5))
                                    Text(vm.privacy.mode == "off" ? "Shield Off" : "Shield: \(vm.privacy.mode.capitalized)")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .foregroundStyle(vm.privacy.mode == "off" ? Color.secondary : Color.green)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background((vm.privacy.mode == "off" ? Color.primary : Color.green).opacity(0.08))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)

                            if vm.outboundProxy.enabled {
                                Button {
                                    vm.openPanel(.privacy)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.triangle.swap")
                                            .font(.system(size: 9.5))
                                        Text("Tunneled")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Color.primary.opacity(0.055))
                                    .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Spacer()

                    if vm.proxyRunning {
                        Button("Stop") {
                            Task { await vm.toggleProxy() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(vm.isBusy)
                    } else {
                        Button("Start") {
                            Task { await vm.toggleProxy() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(vm.isBusy)
                    }
                }
                .padding(.vertical, 2)

                HStack(spacing: 0) {
                    summaryMetric(value: Fmt.exact(vm.totalRequests), label: "Requests")
                    Divider().frame(height: 30)
                    summaryMetric(value: Fmt.compact(vm.totalTokens), label: "Tokens")
                    Divider().frame(height: 30)
                    summaryMetric(value: Fmt.exact(vm.privacyStats.totalProtected), label: "Protected")
                    Divider().frame(height: 30)
                    summaryMetric(value: Fmt.usd(vm.totalCostUsd), label: "Total Cost")
                }
                .padding(.vertical, 4)

                Toggle("Start at Login", isOn: Binding(
                    get: { vm.startAtLogin },
                    set: { vm.setStartAtLogin($0) }
                ))
            }

            Section {
                if vm.virtualKeys.isEmpty {
                    HStack {
                        Label("No virtual keys", systemImage: "key.horizontal")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("New Key…") { showMintSheet = true }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(vm.virtualKeys) { item in
                        KeyRowView(
                            key: item,
                            vm: vm,
                            onEditQuota: { editingQuotaKey = item }
                        )
                    }
                }
            } header: {
                HStack {
                    Text("Virtual Keys")
                    Spacer()
                    if !vm.virtualKeys.isEmpty {
                        Button("New Key…") { showMintSheet = true }
                            .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showMintSheet) {
            MintKeySheet(vm: vm)
        }
        .sheet(item: $editingQuotaKey) { key in
            EditQuotaSheet(key: key, vm: vm)
        }
    }

    private func summaryMetric(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct KeyRowView: View {
    let key: VirtualKeyItem
    @ObservedObject var vm: CompanionViewModel
    let onEditQuota: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                IconTile(symbol: "key.fill", active: !key.revoked, size: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(key.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(key.revoked ? .secondary : .primary)
                        if key.revoked {
                            Text("Paused")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.primary.opacity(0.06))
                                .clipShape(Capsule())
                        }
                    }
                    Text(key.allowedProviders.map { vm.providerDisplayName($0) }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(Fmt.usd(key.usage.costUsd ?? 0))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("\(Fmt.exact(key.usage.requests)) req · \(Fmt.compact(key.usage.totalTokens)) tok")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Menu {
                    Button("Edit Quota & Providers…", action: onEditQuota)
                    Button("Reset Usage") {
                        Task { await vm.updateKey(id: key.id, resetUsage: true) }
                    }
                    Button(key.revoked ? "Enable Key" : "Pause Key") {
                        Task { await vm.updateKey(id: key.id, revoked: !key.revoked) }
                    }
                    Divider()
                    Button("Delete Key", role: .destructive) {
                        Task { await vm.deleteKey(id: key.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
            }

            if key.quota.maxRequests != nil || key.quota.maxTokens != nil {
                HStack(spacing: 14) {
                    if let maxReq = key.quota.maxRequests, maxReq > 0 {
                        HStack(spacing: 6) {
                            ProgressView(value: min(1.0, Double(key.usage.requests) / Double(maxReq)))
                                .controlSize(.small)
                            Text("\(Fmt.exact(key.usage.requests))/\(Fmt.exact(maxReq)) req")
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let maxTok = key.quota.maxTokens, maxTok > 0 {
                        HStack(spacing: 6) {
                            ProgressView(value: min(1.0, Double(key.usage.totalTokens) / Double(maxTok)))
                                .controlSize(.small)
                            Text("\(Fmt.compact(key.usage.totalTokens))/\(Fmt.compact(maxTok)) tok")
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, 38)
            }
        }
        .padding(.vertical, 2)
    }
}

struct MintKeySheet: View {
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var scopeAll = true
    @State private var selectedProviders: Set<String> = []
    @State private var useLimits = false
    @State private var maxReq = ""
    @State private var maxTok = ""

    @State private var createdToken: String? = nil
    @State private var copiedKind: String? = nil

    private let suggestedNames = ["Cursor", "Claude Code", "OpenCode", "Postman"]
    private let chipColumns = [GridItem(.adaptive(minimum: 105), spacing: 6, alignment: .leading)]

    var body: some View {
        if let token = createdToken {
            tokenReadyView(token: token)
        } else {
            createFormView
        }
    }

    private var createFormView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                IconTile(symbol: "key.fill", active: true, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("New Virtual Key")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Scoped local token backed by macOS Keychain")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Name")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("e.g. Cursor, Claude Code, Script", text: $name)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 6) {
                    ForEach(suggestedNames, id: \.self) { preset in
                        SelectableChip(title: preset, selected: name == preset) {
                            name = preset
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Providers")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $scopeAll) {
                        Text("All").tag(true)
                        Text("Select").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 140)
                }

                if !scopeAll {
                    ProviderScopePicker(providers: vm.providers, selected: $selectedProviders)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Quota")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $useLimits) {
                        Text("Unlimited").tag(false)
                        Text("Custom").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 160)
                }

                if useLimits {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Max Requests")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("e.g. 500", text: $maxReq)
                                .textFieldStyle(.roundedBorder)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Max Tokens")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("e.g. 1000000", text: $maxTok)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Key") {
                    let mr = useLimits ? Int(maxReq.trimmingCharacters(in: .whitespaces)) : nil
                    let mt = useLimits ? Int(maxTok.trimmingCharacters(in: .whitespaces)) : nil
                    let ordered = scopeAll
                        ? vm.providers.map(\.id)
                        : vm.providers.map(\.id).filter { selectedProviders.contains($0) }
                    Task {
                        if let res = await vm.mintKey(
                            name: name,
                            allowedProviders: ordered,
                            maxRequests: mr,
                            maxTokens: mt
                        ) {
                            createdToken = res.token
                            copiedKind = "token"
                        } else {
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            let configured = vm.providers.filter(\.configured).map(\.id)
            selectedProviders = Set(configured.isEmpty ? vm.providers.map(\.id) : configured)
        }
    }

    private func tokenReadyView(token: String) -> some View {
        let baseUrl = vm.baseEndpointUrl
        let curlSnippet = "curl \(baseUrl)/models -H \"Authorization: Bearer \(token)\""

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                IconTile(symbol: "checkmark.seal.fill", active: true, tint: .green, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Virtual Key Created")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Copied to clipboard — shown only once")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("API Token")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(verbatim: token)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Spacer()
                    Button(copiedKind == "token" ? "Copied" : "Copy") {
                        vm.copyToClipboard(token)
                        copiedKind = "token"
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.primary.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Base URL")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(verbatim: baseUrl)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button(copiedKind == "url" ? "Copied" : "Copy") {
                        vm.copyToClipboard(baseUrl)
                        copiedKind = "url"
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.primary.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                Button(copiedKind == "curl" ? "Copied curl" : "Copy curl Test") {
                    vm.copyToClipboard(curlSnippet)
                    copiedKind = "curl"
                }
                .controlSize(.small)

                Spacer()

                Button("Done") {
                    vm.mintedToken = nil
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

struct EditQuotaSheet: View {
    let key: VirtualKeyItem
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProviders: Set<String> = []
    @State private var maxReq = ""
    @State private var maxTok = ""

    private let chipColumns = [GridItem(.adaptive(minimum: 105), spacing: 6, alignment: .leading)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit Key — \(key.name)")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Text("Allowed Providers")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                ProviderScopePicker(providers: vm.providers, selected: $selectedProviders)
            }

            Divider()

            Form {
                TextField("Max Requests:", text: $maxReq, prompt: Text("Unlimited"))
                TextField("Max Tokens:", text: $maxTok, prompt: Text("Unlimited"))
            }
            .formStyle(.columns)

            HStack {
                Button("Clear Limits") {
                    maxReq = ""
                    maxTok = ""
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let mrStr = maxReq.trimmingCharacters(in: .whitespaces)
                    let mtStr = maxTok.trimmingCharacters(in: .whitespaces)
                    let mr: Int? = mrStr.isEmpty ? nil : Int(mrStr)
                    let mt: Int? = mtStr.isEmpty ? nil : Int(mtStr)
                    let ordered = vm.providers.map(\.id).filter { selectedProviders.contains($0) }
                    Task {
                        await vm.updateKey(
                            id: key.id,
                            allowedProviders: ordered.isEmpty ? nil : ordered,
                            maxRequests: .some(mr),
                            maxTokens: .some(mt)
                        )
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            selectedProviders = Set(key.allowedProviders)
            maxReq = key.quota.maxRequests.map(String.init) ?? ""
            maxTok = key.quota.maxTokens.map(String.init) ?? ""
        }
    }
}

/// Searchable provider selector with `models.dev` logos for scoping virtual keys.
struct ProviderScopePicker: View {
    let providers: [ProviderItem]
    @Binding var selected: Set<String>
    @State private var searchText = ""

    private var filtered: [ProviderItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return providers }
        return providers.filter {
            $0.label.lowercased().contains(q) || $0.id.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    TextField("Search providers", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                Button("Connected") {
                    let conn = providers.filter(\.configured).map(\.id)
                    if !conn.isEmpty { selected = Set(conn) }
                }
                .controlSize(.mini)

                Button("All") {
                    selected = Set(providers.map(\.id))
                }
                .controlSize(.mini)
            }

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(filtered) { p in
                        let isOn = selected.contains(p.id)
                        Button {
                            if isOn {
                                if selected.count > 1 { selected.remove(p.id) }
                            } else {
                                selected.insert(p.id)
                            }
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 13))
                                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)

                                ProviderLogoTile(providerId: p.id, active: p.configured, size: 22)

                                Text(p.label)
                                    .font(.system(size: 12, weight: isOn ? .medium : .regular))
                                    .foregroundStyle(.primary)

                                Spacer()

                                if p.configured {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 6, height: 6)
                                    Text("Connected")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Not set")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(isOn ? Color.accentColor.opacity(0.08) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
            }
            .frame(height: 132)
            .background(Color.primary.opacity(0.035))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}
