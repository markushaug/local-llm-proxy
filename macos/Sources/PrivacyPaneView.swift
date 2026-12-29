import AppKit
import Foundation
import SwiftUI

struct PrivacyPaneView: View {
    @ObservedObject var vm: CompanionViewModel
    @State private var addingAlias = false
    @State private var editingProxySheet = false
    @State private var sampleText = ""
    @State private var previewResult: PrivacyPreviewResponse? = nil
    @State private var previewTask: Task<Void, Never>? = nil

    private var piiEnabled: Bool {
        vm.privacy.detectors.emails != "off" ||
        vm.privacy.detectors.ibans != "off" ||
        vm.privacy.detectors.creditCards != "off" ||
        vm.privacy.detectors.phones != "off"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    IconTile(
                        symbol: vm.privacy.mode == "off" ? "shield.slash" : "shield.lefthalf.filled",
                        active: vm.privacy.mode != "off",
                        tint: .green,
                        size: 30
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local Privacy Shield")
                            .font(.system(size: 13, weight: .semibold))
                        Text("\(Fmt.exact(vm.privacyStats.maskedTotal)) masked · \(Fmt.exact(vm.privacyStats.blockedTotal)) blocked")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Picker("", selection: Binding(
                        get: { ["off", "standard", "strict"].contains(vm.privacy.mode) ? vm.privacy.mode : "standard" },
                        set: { next in
                            Task {
                                await vm.updatePrivacyPatch(["preset": next])
                                triggerPreview()
                            }
                        }
                    )) {
                        Text("Off").tag("off")
                        Text("Standard").tag("standard")
                        Text("Strict").tag("strict")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)

                    Button("config.yaml…") {
                        vm.openConfigYaml()
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 2)

                Picker("API Keys & Secrets", selection: Binding(
                    get: { vm.privacy.detectors.secrets },
                    set: { v in
                        Task {
                            await vm.updatePrivacyPatch(["detectors": ["secrets": v]])
                            triggerPreview()
                        }
                    }
                )) {
                    Text("Block Outbound Request").tag("block")
                    Text("Mask Secret").tag("redact")
                    Text("Allow").tag("off")
                }

                Toggle("Mask PII & Rehydrate Responses (Email, IBAN, Card, Phone, IP)", isOn: Binding(
                    get: { piiEnabled },
                    set: { on in
                        let mode = on ? "redact" : "off"
                        Task {
                            await vm.updatePrivacyPatch([
                                "rehydrate": true,
                                "detectors": [
                                    "emails": mode,
                                    "phones": mode,
                                    "ips": mode,
                                    "creditCards": mode,
                                    "ibans": mode,
                                    "ssns": mode
                                ]
                            ])
                            triggerPreview()
                        }
                    }
                ))

                Toggle("Mask Local macOS Paths (/Users/…)", isOn: Binding(
                    get: { vm.privacy.maskLocalPaths },
                    set: { on in
                        Task {
                            await vm.updatePrivacyPatch(["maskLocalPaths": on])
                            triggerPreview()
                        }
                    }
                ))

                Toggle("On-Device Name & Address NER (Apple NaturalLanguage)", isOn: Binding(
                    get: { vm.privacy.ner },
                    set: { on in
                        Task {
                            await vm.updatePrivacyPatch(["ner": on])
                            triggerPreview()
                        }
                    }
                ))

                Toggle("Scrub SDK Fingerprint Headers & Request Zero-Retention", isOn: Binding(
                    get: { vm.privacy.stripClientHeaders || vm.privacy.forceZeroRetention },
                    set: { on in
                        Task {
                            await vm.updatePrivacyPatch(["stripClientHeaders": on, "forceZeroRetention": on])
                        }
                    }
                ))
            }

            Section {
                Toggle("Notify when a secret is blocked", isOn: Binding(
                    get: { vm.privacy.effectiveNotifications.onBlocked },
                    set: { on in
                        Task { await vm.updatePrivacyPatch(["notifications": ["onBlocked": on]]) }
                    }
                ))

                Toggle("Notify when PII is masked", isOn: Binding(
                    get: { vm.privacy.effectiveNotifications.onMasked },
                    set: { on in
                        Task { await vm.updatePrivacyPatch(["notifications": ["onMasked": on]]) }
                    }
                ))

                HStack {
                    Toggle("Play sound", isOn: Binding(
                        get: { vm.privacy.effectiveNotifications.sound },
                        set: { on in
                            Task { await vm.updatePrivacyPatch(["notifications": ["sound": on]]) }
                        }
                    ))
                    Spacer()
                    Button("Preview Shield") {
                        ShieldNotifier.shared.show(
                            kind: .masked,
                            title: "Shield Masked 3 Items",
                            detail: "cursor → Gemini (email, path, iban)",
                            playSound: vm.privacy.effectiveNotifications.sound
                        ) {
                            vm.openPanel(.log)
                        }
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("Shield Notifications")
            }

            Section {
                HStack(spacing: 10) {
                    IconTile(symbol: "network", active: vm.outboundProxy.enabled, size: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Outbound IP Proxy")
                                .font(.system(size: 13, weight: .medium))
                            if let ipStatus = vm.outboundProxyTestStatus {
                                Text(verbatim: ipStatus)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.06))
                                    .clipShape(Capsule())
                            }
                        }
                        Text(verbatim: vm.outboundProxy.configured ? (vm.outboundProxy.urlHint ?? "Saved in Keychain") : "Direct connection")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if vm.outboundProxy.configured {
                        Toggle("", isOn: Binding(
                            get: { vm.outboundProxy.enabled },
                            set: { on in Task { await vm.setOutboundProxyEnabled(on) } }
                        ))
                        .labelsHidden()
                        .controlSize(.small)

                        Menu {
                            Button("Test Exit IP") {
                                Task { await vm.testOutboundProxy() }
                            }
                            Button("Change Proxy…") {
                                editingProxySheet = true
                            }
                            Button("Paste from Clipboard") {
                                let clip = NSPasteboard.general.string(forType: .string) ?? ""
                                Task { await vm.saveOutboundProxy(rawUrl: clip) }
                            }
                            Divider()
                            Button("Remove Proxy", role: .destructive) {
                                Task { await vm.removeOutboundProxy() }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 24)
                    } else {
                        Button("Paste") {
                            let clip = NSPasteboard.general.string(forType: .string) ?? ""
                            Task { await vm.saveOutboundProxy(rawUrl: clip) }
                        }
                        .controlSize(.small)

                        Button("Configure…") {
                            editingProxySheet = true
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)

                if vm.outboundProxy.configured {
                    Toggle("Kill Switch (block cloud calls if IP proxy is off)", isOn: Binding(
                        get: { vm.privacy.requireOutboundProxy },
                        set: { on in
                            Task { await vm.updatePrivacyPatch(["requireOutboundProxy": on]) }
                        }
                    ))
                }
            } header: {
                Text("IP Tunneling")
            }

            Section {
                let aliasPairs = (vm.privacy.aliases ?? [:]).sorted(by: { $0.key < $1.key })
                if aliasPairs.isEmpty {
                    HStack {
                        Text("No custom replacement terms")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Add Alias…") { addingAlias = true }
                            .controlSize(.small)
                    }
                } else {
                    ForEach(aliasPairs, id: \.key) { realTerm, safeAlias in
                        HStack(spacing: 8) {
                            Text(verbatim: realTerm)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            Text(verbatim: safeAlias)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                var next = vm.privacy.aliases ?? [:]
                                next.removeValue(forKey: realTerm)
                                Task {
                                    await vm.updatePrivacyPatch(["aliases": next])
                                    triggerPreview()
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Custom Aliases (Reversible)")
                    Spacer()
                    if !(vm.privacy.aliases ?? [:]).isEmpty {
                        Button("Add Alias…") { addingAlias = true }
                            .controlSize(.small)
                    }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField(
                            "Paste any prompt to test PII & secret masking locally…",
                            text: $sampleText
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .onChange(of: sampleText) { _, _ in
                            triggerPreview()
                        }

                        Button("Sample") {
                            let user = NSUserName()
                            let demoKey = ["sk", "proj", "8f92kL4mN9pQ2xR7vT5wY1zA3bC6"].joined(separator: "-")
                            let demoIban = ["DE89", "3704", "0044", "0532", "0130", "00"].joined()
                            sampleText = "Email \(user)@client.de from /Users/\(user)/acme using \(demoKey) (IBAN \(demoIban))"
                        }
                        .controlSize(.small)
                    }

                    if let res = previewResult, !sampleText.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("\(res.totalDetected) detected")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(res.totalDetected > 0 ? Color.green : Color.secondary)
                                Text(String(format: "%.2fms", res.durationMs))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                if res.wouldBlock, let cat = res.blockedCategory {
                                    Text("Would Block (\(cat))")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.orange)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.orange.opacity(0.12))
                                        .clipShape(Capsule())
                                }
                                Spacer()
                            }

                            Text(verbatim: res.sanitized)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(3)
                        }
                        .padding(8)
                        .background(Color.primary.opacity(0.045))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            } header: {
                Text("Live Local Test")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $addingAlias) {
            AddAliasSheet(vm: vm) {
                triggerPreview()
            }
        }
        .sheet(isPresented: $editingProxySheet) {
            SecretEntrySheet(
                title: "Outbound IP Proxy",
                label: "Proxy URL:",
                placeholder: "http://user:pass@ip:port or socks5://ip:port",
                isSecure: false
            ) { value in
                await vm.saveOutboundProxy(rawUrl: value)
            }
        }
    }

    private func triggerPreview() {
        previewTask?.cancel()
        let text = sampleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            previewResult = nil
            return
        }
        previewTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled else { return }
            previewResult = await vm.previewPrivacy(text: text)
        }
    }
}

struct AddAliasSheet: View {
    @ObservedObject var vm: CompanionViewModel
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var realTerm = ""
    @State private var safeAlias = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New Custom Alias")
                .font(.headline)

            Form {
                TextField("Sensitive Term:", text: $realTerm, prompt: Text("AcmeBank, acme.internal"))
                TextField("Outbound Alias:", text: $safeAlias, prompt: Text("ProjectAtlas, atlas.example"))
            }
            .formStyle(.columns)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Alias") {
                    let r = realTerm.trimmingCharacters(in: .whitespacesAndNewlines)
                    let s = safeAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                    var next = vm.privacy.aliases ?? [:]
                    next[r] = s
                    Task {
                        await vm.updatePrivacyPatch(["aliases": next])
                        onSaved()
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(
                    realTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    safeAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
