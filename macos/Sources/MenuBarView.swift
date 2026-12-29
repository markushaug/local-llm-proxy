import AppKit
import SwiftUI

struct MenuBarDropdownView: View {
    @ObservedObject var vm: CompanionViewModel
    @ObservedObject private var updater = UpdateChecker.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                StatusDot(active: vm.proxyRunning)

                VStack(alignment: .leading, spacing: 3) {
                    Text(AppMeta.name)
                        .font(.system(size: 13, weight: .semibold))
                    EndpointCopyPill(vm: vm)
                }

                Spacer()

                if vm.proxyRunning {
                    Button("Stop") {
                        Task { await vm.toggleProxy() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(vm.isBusy)
                } else {
                    Button("Start") {
                        Task { await vm.toggleProxy() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(vm.isBusy)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            HStack(spacing: 0) {
                metricColumn(value: Fmt.exact(vm.totalRequests), label: "Requests")
                Divider().frame(height: 28)
                metricColumn(value: Fmt.compact(vm.totalTokens), label: "Tokens")
                Divider().frame(height: 28)
                metricColumn(value: Fmt.usd(vm.totalCostUsd), label: "Cost")
            }
            .padding(.vertical, 11)

            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(vm.providers) { p in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(p.configured ? Color.green : Color.secondary.opacity(0.28))
                                    .frame(width: 5.5, height: 5.5)
                                Text(p.label)
                                    .font(.system(size: 11, weight: p.configured ? .medium : .regular))
                                    .foregroundStyle(p.configured ? .primary : .tertiary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 4)
                if vm.privacy.mode != "off" {
                    Button {
                        vm.openPanel(.privacy)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 9.5))
                            Text("Shield")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(.green)
                    }
                    .buttonStyle(.plain)
                }
                if vm.outboundProxy.enabled {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.swap")
                            .font(.system(size: 9.5))
                        Text("Tunneled")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            if !vm.virtualKeys.isEmpty {
                Divider()
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(vm.virtualKeys) { key in
                            MenuBarKeyRow(key: key) {
                                vm.openPanel(.keys)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 168)
            }

            Divider()

            HStack(spacing: 4) {
                MenuFooterButton(title: "Settings…", shortcut: "⌘,") {
                    vm.openPanel(.keys)
                }
                if let update = updater.availableUpdate {
                    MenuFooterButton(title: "Update v\(update.version)") {
                        vm.openPanel(.about)
                    }
                }
                Spacer()
                MenuFooterButton(title: "Quit", shortcut: "⌘Q") {
                    NSApplication.shared.terminate(nil)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(width: 320)
    }

    private func metricColumn(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct MenuBarKeyRow: View {
    let key: VirtualKeyItem
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(key.revoked ? Color.secondary.opacity(0.35) : Color.green)
                        .frame(width: 6, height: 6)
                    Text(key.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(key.revoked ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Fmt.exact(key.usage.requests)) req · \(Fmt.usd(key.usage.costUsd ?? 0))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if let maxReq = key.quota.maxRequests, maxReq > 0 {
                    ProgressView(value: min(1.0, Double(key.usage.requests) / Double(maxReq)))
                        .controlSize(.small)
                } else if let maxTok = key.quota.maxTokens, maxTok > 0 {
                    ProgressView(value: min(1.0, Double(key.usage.totalTokens) / Double(maxTok)))
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.07) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct MenuFooterButton: View {
    let title: String
    var shortcut: String? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12))
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.08) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
