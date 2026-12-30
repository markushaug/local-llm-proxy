import AppKit
import Foundation
import SwiftUI

struct PrivacyPaneView: View {
    @ObservedObject var vm: CompanionViewModel
    @State private var showPersonalDataSheet = false
    @State private var showNeuralSheet = false
    @State private var showAliasesSheet = false
    @State private var showTestSheet = false
    @State private var showProxySheet = false

    private var activeDetectorCount: Int {
        let d = vm.privacy.detectors
        return [d.emails, d.ibans, d.creditCards, d.phones, d.ips, d.ssns]
            .filter { $0 != "off" }
            .count
    }

    private var aliasCount: Int {
        (vm.privacy.aliases ?? [:]).count
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    IconTile(
                        symbol: vm.privacy.mode == "off" ? "shield.slash" : "shield.lefthalf.filled",
                        active: vm.privacy.mode != "off",
                        tint: .green,
                        size: 28
                    )

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text("Privacy Shield")
                                .font(.system(size: 13, weight: .semibold))
                            InfoHintButton(
                                title: "Privacy Shield Presets",
                                detail: "• Off: Forwards requests without body scanning or header scrubbing.\n• Standard (~0.18 ms): Deterministic regex & checksum scanner (blocks secrets, masks structured PII & /Users paths, strips SDK headers & image EXIF, rehydrates SSE replies).\n• Strict (~2.5 ms): Standard + free-text Name & Address NER (CoreML Apple Neural Engine if installed, otherwise macOS NaturalLanguage) + zero-retention flags."
                            )
                        }
                        Text("\(Fmt.exact(vm.privacyStats.maskedTotal)) masked · \(Fmt.exact(vm.privacyStats.blockedTotal)) blocked")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Picker("", selection: Binding(
                        get: { ["off", "standard", "strict"].contains(vm.privacy.mode) ? vm.privacy.mode : "standard" },
                        set: { next in
                            Task { await vm.updatePrivacyPatch(["preset": next]) }
                        }
                    )) {
                        Text("Off").tag("off")
                        Text("Standard").tag("standard")
                        Text("Strict").tag("strict")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
                .padding(.vertical, 2)

                HStack(spacing: 6) {
                    Text("API Keys & Passwords")
                    InfoHintButton(
                        title: "Secret & Credential Scanner",
                        detail: "Scans prompts, system instructions, tool arguments, and tool schemas for OpenAI/Anthropic/Google/AWS/GitHub/Slack tokens, PEM private keys, JWTs, database connection URIs (postgres://user:pass@…), and high-entropy (≥ 3.15 bits/char) .env or log assignments (*_KEY=, *_SECRET=, *_PASSWORD=).\n\n• Block Request: Aborts locally with HTTP 400 before any upstream connection opens.\n• Mask: Replaces with irreversible [REDACTED_SECRET_N]."
                    )
                    Spacer()
                    Picker("", selection: Binding(
                        get: { vm.privacy.detectors.secrets },
                        set: { v in
                            Task { await vm.updatePrivacyPatch(["detectors": ["secrets": v]]) }
                        }
                    )) {
                        Text("Block Request").tag("block")
                        Text("Mask").tag("redact")
                        Text("Allow").tag("off")
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }

                HStack(spacing: 6) {
                    Text("Personal & Financial Data")
                    InfoHintButton(
                        title: "Checksum-Validated PII & SSE Rehydration",
                        detail: "Sub-millisecond (<0.2 ms, 99.2% precision) deterministic detectors:\n• Payment Cards: Luhn checksum + issuer IIN prefix validation\n• Bank IBANs: ISO-13616 length + Mod-97-10 arithmetic check\n• Emails, E.164/NANP Phones, IPv4/IPv6/MAC, and US SSNs\n\nReplaces matches with session-consistent surrogates in an ephemeral RAM vault and restores originals across split SSE streaming chunks."
                    )
                    Spacer()
                    Text("\(activeDetectorCount)/6")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Customize…") {
                        showPersonalDataSheet = true
                    }
                    .controlSize(.small)
                    Toggle("", isOn: Binding(
                        get: { activeDetectorCount > 0 },
                        set: { on in
                            let mode = on ? "redact" : "off"
                            Task {
                                await vm.updatePrivacyPatch([
                                    "detectors": [
                                        "emails": mode,
                                        "phones": mode,
                                        "ips": mode,
                                        "creditCards": mode,
                                        "ibans": mode,
                                        "ssns": mode
                                    ]
                                ])
                            }
                        }
                    ))
                    .labelsHidden()
                }

                HStack(spacing: 6) {
                    Text("Names & Street Addresses")
                    InfoHintButton(
                        title: "On-Device Named-Entity Recognition (NER)",
                        detail: "Detects unstructured human names, street addresses, national IDs, and customer/case IDs in free text — 100% locally on your Mac:\n\n• Built-in (0 MB): macOS NaturalLanguage (NLTagger + NSDataDetector) for basic English names & addresses.\n• Neural Engine AI (~241 MB): Native Swift CoreML FP16 Multilingual MiniLM token classifier running on Apple Neural Engine (~2.5 ms, 256-token sliding windows, Marginalized BIO Bayes decoding) across EN, DE, FR, ES, IT, NL & PT."
                    )
                    Spacer()
                    Button {
                        showNeuralSheet = true
                    } label: {
                        if vm.downloadingNeuralModel {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("\(Int(vm.neuralDownloadProgress * 100))%")
                                    .monospacedDigit()
                            }
                        } else if vm.neuralModel.installed {
                            Label("Neural Engine", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Text("Multilingual AI…")
                        }
                    }
                    .controlSize(.small)

                    Toggle("", isOn: Binding(
                        get: { vm.privacy.ner },
                        set: { on in
                            Task { await vm.updatePrivacyPatch(["ner": on]) }
                        }
                    ))
                    .labelsHidden()
                }

                HStack(spacing: 6) {
                    Text("Hide Username in File Paths (/Users/…)")
                    InfoHintButton(
                        title: "Workspace Path Anonymizer",
                        detail: "Rewrites /Users/<your-mac-username>/… and /home/<username>/… to /Users/anon/… across user messages, system prompts (CLAUDE.md / AGENTS.md), nested tool_calls JSON arguments, and tools[].function.description JSON Schemas. Restores real local paths in streamed tool calls and replies so coding agents continue reading/editing local files normally."
                    )
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { vm.privacy.maskLocalPaths },
                        set: { on in
                            Task { await vm.updatePrivacyPatch(["maskLocalPaths": on]) }
                        }
                    ))
                    .labelsHidden()
                }

                HStack(spacing: 6) {
                    Text("Remove App, Device & Photo GPS Tracking")
                    InfoHintButton(
                        title: "Zero-Trust Wire Header & EXIF Scrubber",
                        detail: "• HTTP Header Allowlist: Uses raw node:https sockets forwarding only content-type, accept, and provider auth — dropping x-stainless-*, x-opencode-*, client-id, session-id, traceparent, user-agent, x-title, http-referer, and Undici runtime headers.\n• Body Tracking: Strips top-level user & metadata fields and HMAC-salts prompt_cache_key with an ephemeral local key.\n• Multimodal EXIF: Losslessly strips eXIf/tEXt/iTXt/APP1/COM GPS & device chunks from Base64 PNG & JPEG images without re-encoding pixels."
                    )
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { vm.privacy.stripClientHeaders },
                        set: { on in
                            Task { await vm.updatePrivacyPatch(["stripClientHeaders": on]) }
                        }
                    ))
                    .labelsHidden()
                }

                HStack(spacing: 6) {
                    Text("Ask Providers Not to Train on Prompts")
                    InfoHintButton(
                        title: "Per-Request Zero-Retention Flags",
                        detail: "Injects provider-level opt-out flags into outbound JSON payloads where supported:\n• OpenAI: Sets \"store\": false (disables Stored Completions & eval logging).\n• OpenRouter: Sets \"provider\": { \"data_collection\": \"deny\" } (routes only to zero-retention upstream providers)."
                    )
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { vm.privacy.forceZeroRetention },
                        set: { on in
                            Task { await vm.updatePrivacyPatch(["forceZeroRetention": on]) }
                        }
                    ))
                    .labelsHidden()
                }
            }

            Section {
                HStack(spacing: 6) {
                    Text("Word Replacements")
                    InfoHintButton(
                        title: "Reversible Dictionary Aliases",
                        detail: "Case-insensitive exact term replacements (e.g. AcmeBank → ProjectAtlas) applied across all outbound request fields and automatically reversed back to the real term in streamed SSE & JSON responses."
                    )
                    Spacer()
                    Text(aliasCount == 0 ? "None" : "\(aliasCount) active")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Button("Manage…") {
                        showAliasesSheet = true
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 6) {
                    Text("Outbound IP Proxy")
                    InfoHintButton(
                        title: "Upstream HTTP / SOCKS5 IP Tunnel",
                        detail: "Tunnels all upstream LLM connections through an HTTP CONNECT, HTTPS, or SOCKS5 (remote DNS) proxy stored in macOS Keychain so providers see the proxy's exit IP instead of your home/office IP. Optional Kill Switch (in the ••• menu) blocks cloud calls with HTTP 503 if the tunnel is turned off."
                    )
                    if let ipStatus = vm.outboundProxyTestStatus {
                        Text(verbatim: ipStatus)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                    }
                    Spacer()
                    Text(verbatim: vm.outboundProxy.configured ? (vm.outboundProxy.urlHint ?? "Keychain") : "Direct")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)

                    if vm.outboundProxy.configured {
                        Toggle("", isOn: Binding(
                            get: { vm.outboundProxy.enabled },
                            set: { on in Task { await vm.setOutboundProxyEnabled(on) } }
                        ))
                        .labelsHidden()

                        Menu {
                            Button("Test Exit IP") {
                                Task { await vm.testOutboundProxy() }
                            }
                            Toggle("Kill Switch (Block if Off)", isOn: Binding(
                                get: { vm.privacy.requireOutboundProxy },
                                set: { on in
                                    Task { await vm.updatePrivacyPatch(["requireOutboundProxy": on]) }
                                }
                            ))
                            Divider()
                            Button("Change Proxy…") {
                                showProxySheet = true
                            }
                            Button("Remove Proxy", role: .destructive) {
                                Task { await vm.removeOutboundProxy() }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 22)
                    } else {
                        Button("Configure…") {
                            showProxySheet = true
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 6) {
                    Text("Shield Alerts")
                    InfoHintButton(
                        title: "Floating macOS Shield HUD",
                        detail: "Shows a non-activating top-right macOS HUD banner whenever Privacy Shield blocks a leaked secret or masks sensitive items, without stealing keyboard focus."
                    )
                    Spacer()
                    Button("Test Shield…") {
                        showTestSheet = true
                    }
                    .controlSize(.small)

                    Button("config.yaml…") {
                        vm.openConfigYaml()
                    }
                    .controlSize(.small)

                    Toggle("", isOn: Binding(
                        get: { vm.privacy.effectiveNotifications.onBlocked || vm.privacy.effectiveNotifications.onMasked },
                        set: { on in
                            Task {
                                await vm.updatePrivacyPatch([
                                    "notifications": ["onBlocked": on, "onMasked": on]
                                ])
                            }
                        }
                    ))
                    .labelsHidden()
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showPersonalDataSheet) {
            PersonalDataTypesSheet(vm: vm)
        }
        .sheet(isPresented: $showNeuralSheet) {
            NeuralEngineSheet(vm: vm)
        }
        .sheet(isPresented: $showAliasesSheet) {
            WordReplacementsSheet(vm: vm)
        }
        .sheet(isPresented: $showTestSheet) {
            TestShieldSheet(vm: vm)
        }
        .sheet(isPresented: $showProxySheet) {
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
}
