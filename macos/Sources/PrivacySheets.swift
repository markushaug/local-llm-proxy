import AppKit
import Foundation
import SwiftUI

// MARK: - Technical Info `(i)` Popover Button

struct InfoHintButton: View {
    let title: String
    let detail: String
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .popover(isPresented: $open, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(width: 330, alignment: .leading)
        }
    }
}

// MARK: - Apple Neural Engine Multilingual AI Sheet

struct NeuralEngineSheet: View {
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconTile(symbol: "cpu", active: vm.neuralModel.installed, tint: .green, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("On-Device Multilingual Name & Address AI")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text("Runs 100% offline on your Mac's Apple Neural Engine (~2.5 ms)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                comparisonRow(
                    badge: vm.neuralModel.installed ? "Fallback" : "Current",
                    badgeActive: !vm.neuralModel.installed,
                    title: "Built-in macOS Detection (0 MB)",
                    desc: "Uses Apple NaturalLanguage (NLTagger + NSDataDetector). Catches basic capitalized English names and standard street addresses."
                )

                Divider()

                comparisonRow(
                    badge: vm.neuralModel.installed ? "Active" : "Upgrade",
                    badgeActive: vm.neuralModel.installed,
                    title: "Apple Neural Engine CoreML Model (~241 MB)",
                    desc: "Downloads an FP16 multilingual MiniLM token classifier (BSD-3-Clause) into ~/.local-llm-proxy/models/ and compiles it locally for the Apple Neural Engine. Detects names, street addresses, national/tax IDs, and customer/case numbers across English, German, French, Spanish, Italian, Dutch & Portuguese."
                )
            }
            .padding(12)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            if vm.downloadingNeuralModel {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: vm.neuralDownloadProgress, total: 1.0)
                    HStack {
                        Text(vm.neuralDownloadStatus.isEmpty ? "Downloading…" : vm.neuralDownloadStatus)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(vm.neuralDownloadProgress * 100))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let err = vm.neuralDownloadError {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }

            HStack {
                if vm.neuralModel.installed {
                    Button("Show in Finder") {
                        vm.revealNeuralModelInFinder()
                    }
                    .controlSize(.small)

                    Button("Remove Model", role: .destructive) {
                        vm.removeNeuralModel()
                    }
                    .controlSize(.small)
                }

                Spacer()

                Button(vm.neuralModel.installed ? "Done" : "Close") {
                    dismiss()
                }
                .keyboardShortcut(vm.neuralModel.installed ? .defaultAction : .cancelAction)

                if !vm.neuralModel.installed {
                    Button(vm.downloadingNeuralModel ? "Downloading…" : "Download & Enable (~241 MB)") {
                        Task { await vm.downloadNeuralModel() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.downloadingNeuralModel)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            vm.refreshNeuralModelFromDisk()
        }
    }

    private func comparisonRow(badge: String, badgeActive: Bool, title: String, desc: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(badgeActive ? Color.green : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background((badgeActive ? Color.green : Color.primary).opacity(0.11))
                    .clipShape(Capsule())
            }
            Text(desc)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Personal & Financial Data Drill-Down Sheet

struct PersonalDataTypesSheet: View {
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Personal & Financial Data")
                .font(.headline)

            Form {
                typeRow("Email Addresses", key: "emails", current: vm.privacy.detectors.emails)
                typeRow("Bank IBANs", key: "ibans", current: vm.privacy.detectors.ibans)
                typeRow("Credit & Debit Cards", key: "creditCards", current: vm.privacy.detectors.creditCards)
                typeRow("Phone Numbers", key: "phones", current: vm.privacy.detectors.phones)
                typeRow("IP & MAC Addresses", key: "ips", current: vm.privacy.detectors.ips)
                typeRow("SSNs & Government IDs", key: "ssns", current: vm.privacy.detectors.ssns)

                Section {
                    Toggle("Restore Real Values in AI Replies", isOn: Binding(
                        get: { vm.privacy.rehydrate },
                        set: { on in
                            Task { await vm.updatePrivacyPatch(["rehydrate": on]) }
                        }
                    ))
                }
            }
            .formStyle(.grouped)
            .frame(height: 290)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 400)
    }

    private func typeRow(_ label: String, key: String, current: String) -> some View {
        Toggle(label, isOn: Binding(
            get: { current != "off" },
            set: { on in
                let next = on ? "redact" : "off"
                Task { await vm.updatePrivacyPatch(["detectors": [key: next]]) }
            }
        ))
    }
}

// MARK: - Custom Word Replacements Sheet

struct WordReplacementsSheet: View {
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var realTerm = ""
    @State private var safeAlias = ""

    private var aliasPairs: [(key: String, value: String)] {
        (vm.privacy.aliases ?? [:]).sorted { $0.key < $1.key }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Word Replacements")
                .font(.headline)

            HStack(spacing: 8) {
                TextField("Real word (e.g. Acme)", text: $realTerm)
                    .textFieldStyle(.roundedBorder)
                Image(systemName: "arrow.right")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("Replacement (e.g. ProjectX)", text: $safeAlias)
                    .textFieldStyle(.roundedBorder)
                Button("Add") {
                    let r = realTerm.trimmingCharacters(in: .whitespacesAndNewlines)
                    let s = safeAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !r.isEmpty, !s.isEmpty else { return }
                    var next = vm.privacy.aliases ?? [:]
                    next[r] = s
                    realTerm = ""
                    safeAlias = ""
                    Task { await vm.updatePrivacyPatch(["aliases": next]) }
                }
                .disabled(
                    realTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    safeAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            if aliasPairs.isEmpty {
                Text("No custom replacements configured yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                List {
                    ForEach(aliasPairs, id: \.key) { realWord, replacement in
                        HStack {
                            Text(verbatim: realWord)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            Text(verbatim: replacement)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                var next = vm.privacy.aliases ?? [:]
                                next.removeValue(forKey: realWord)
                                Task { await vm.updatePrivacyPatch(["aliases": next]) }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listStyle(.inset)
                .frame(height: 150)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 450)
    }
}

// MARK: - Live Shield Test Sheet

struct TestShieldSheet: View {
    @ObservedObject var vm: CompanionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var sampleText = ""
    @State private var previewResult: PrivacyPreviewResponse? = nil
    @State private var previewTask: Task<Void, Never>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Test Privacy Shield")
                    .font(.headline)
                Spacer()
                Button("Insert Sample") {
                    let user = NSUserName()
                    let demoKey = ["sk", "proj", "8f92kL4mN9pQ2xR7vT5wY1zA3bC6"].joined(separator: "-")
                    let demoIban = ["DE89", "3704", "0044", "0532", "0130", "00"].joined()
                    sampleText = "Email \(user)@client.de from /Users/\(user)/acme using \(demoKey) (IBAN \(demoIban))"
                }
                .controlSize(.small)
            }

            TextField("Type or paste text to see what the AI provider receives…", text: $sampleText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .onChange(of: sampleText) { _, _ in
                    triggerPreview()
                }

            VStack(alignment: .leading, spacing: 6) {
                if let res = previewResult, !sampleText.isEmpty {
                    HStack(spacing: 8) {
                        Text("\(res.totalDetected) protected")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(res.totalDetected > 0 ? Color.green : Color.secondary)
                        Text(String(format: "%.2f ms", res.durationMs))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if res.wouldBlock, let cat = res.blockedCategory {
                            Text("Would Block (\(cat))")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.orange)
                        }
                        Spacer()
                    }
                    Text(verbatim: res.sanitized)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } else {
                    Text("Nothing leaves your Mac during this test.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .background(Color.primary.opacity(0.045))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 480)
    }

    private func triggerPreview() {
        previewTask?.cancel()
        let text = sampleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            previewResult = nil
            return
        }
        previewTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            previewResult = await vm.previewPrivacy(text: text)
        }
    }
}
