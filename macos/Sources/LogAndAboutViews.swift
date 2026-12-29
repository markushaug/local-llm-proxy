import AppKit
import SwiftUI

struct LogPaneView: View {
    @ObservedObject var vm: CompanionViewModel
    @State private var filterText = ""
    @State private var selectedKeyFilter = "__all__"
    @State private var selectedProviderFilter = "__all__"
    @State private var selectedKind = "all" // all | shielded | errors
    @State private var expandedIds: Set<String> = []
    @State private var detailTabs: [String: String] = [:] // item.id -> "summary" | "headers" | "payload"
    @State private var copiedId: String? = nil

    private var availableKeyNames: [String] {
        var names = Set(vm.virtualKeys.map(\.name))
        for item in vm.activity {
            if let kn = item.keyName, !kn.isEmpty { names.insert(kn) }
        }
        return names.sorted()
    }

    private var availableProviders: [String] {
        var ids = Set(vm.providers.filter(\.configured).map(\.id))
        for item in vm.activity {
            if let p = item.provider, !p.isEmpty { ids.insert(p) }
        }
        return ids.sorted()
    }

    private var filteredActivity: [ActivityItem] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return vm.activity.filter { item in
            if selectedKeyFilter != "__all__" && item.keyName != selectedKeyFilter {
                return false
            }
            if selectedProviderFilter != "__all__" && item.provider != selectedProviderFilter {
                return false
            }
            if selectedKind == "shielded" {
                let hasShield = (item.privacyMasked ?? 0) > 0 || item.privacyBlocked != nil
                if !hasShield { return false }
            } else if selectedKind == "errors" {
                if item.status < 400 { return false }
            }
            if !q.isEmpty {
                let hit =
                    (item.model?.lowercased().contains(q) ?? false) ||
                    (item.keyName?.lowercased().contains(q) ?? false) ||
                    (item.provider?.lowercased().contains(q) ?? false) ||
                    (item.error?.lowercased().contains(q) ?? false) ||
                    item.path.lowercased().contains(q)
                if !hit { return false }
            }
            return true
        }
    }

    private func formatRemaining(_ sec: Int) -> String {
        let m = sec / 60
        let s = sec % 60
        if m > 0 { return "\(m)m \(s)s" }
        return "\(s)s"
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Browsable Filter Bar
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Search model or path", text: $filterText)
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
                .padding(.vertical, 4.5)
                .background(Color.primary.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(width: 170)

                Picker("Key", selection: $selectedKeyFilter) {
                    Text("All Keys").tag("__all__")
                    ForEach(availableKeyNames, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 108)

                Picker("Provider", selection: $selectedProviderFilter) {
                    Text("All Providers").tag("__all__")
                    ForEach(availableProviders, id: \.self) { pid in
                        Text(vm.providerDisplayName(pid)).tag(pid)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 114)

                Picker("", selection: $selectedKind) {
                    Text("All").tag("all")
                    Text("Shielded").tag("shielded")
                    Text("Errors").tag("errors")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 162)

                Spacer(minLength: 4)

                Menu {
                    if vm.deepInspect.active {
                        Button("Stop Deep Inspect (Purge RAM)") {
                            Task { await vm.setDeepInspect(minutes: 0) }
                        }
                        Divider()
                    }
                    Button("Deep Inspect for 5 min (RAM only)") {
                        Task { await vm.setDeepInspect(minutes: 5) }
                    }
                    Button("Deep Inspect for 15 min (RAM only)") {
                        Task { await vm.setDeepInspect(minutes: 15) }
                    }
                    Button("Deep Inspect for 30 min (RAM only)") {
                        Task { await vm.setDeepInspect(minutes: 30) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: vm.deepInspect.active ? "eye.fill" : "eye")
                            .font(.system(size: 11))
                        Text(verbatim: vm.deepInspect.active ? "Deep Inspect · \(formatRemaining(vm.deepInspect.remainingSeconds))" : "Deep Inspect")
                            .font(.system(size: 11.5, weight: vm.deepInspect.active ? .semibold : .regular))
                            .monospacedDigit()
                    }
                    .foregroundStyle(vm.deepInspect.active ? Color.orange : Color.secondary)
                }
                .controlSize(.small)
                .fixedSize()
                .help("Temporarily capture HTTP headers, outbound payload, and masked values in RAM only (never written to disk)")

                Button("Clear") {
                    Task { await vm.clearActivity() }
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(vm.activity.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if vm.activity.isEmpty {
                ContentUnavailableView {
                    Label("No Requests Yet", systemImage: "waveform.path.ecg")
                } description: {
                    Text(verbatim: vm.baseEndpointUrl)
                        .font(.system(size: 12, design: .monospaced))
                }
            } else if filteredActivity.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Requests", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Reset Filters") {
                        filterText = ""
                        selectedKeyFilter = "__all__"
                        selectedProviderFilter = "__all__"
                        selectedKind = "all"
                    }
                    .controlSize(.small)
                }
            } else {
                List(filteredActivity) { item in
                    let isOpen = expandedIds.contains(item.id)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .frame(width: 10)

                            Text(verbatim: Fmt.clock(item.ts))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 56, alignment: .leading)

                            Text(verbatim: String(item.status))
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(item.status >= 200 && item.status < 300 ? Color.green : Color.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background((item.status >= 200 && item.status < 300 ? Color.green : Color.orange).opacity(0.12))
                                .clipShape(Capsule())

                            Text(verbatim: item.model ?? "\(item.method) \(item.path)")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .lineLimit(1)

                            Spacer()

                            if let blocked = item.privacyBlocked {
                                Text("blocked: \(blocked)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.12))
                                    .clipShape(Capsule())
                            } else if let masked = item.privacyMasked, masked > 0 {
                                Text("\(masked) masked")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.12))
                                    .clipShape(Capsule())
                            }

                            if let keyName = item.keyName {
                                Text(keyName)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.055))
                                    .clipShape(Capsule())
                            }

                            if item.totalTokens > 0 {
                                Text("\(Fmt.compact(item.totalTokens)) tok")
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 54, alignment: .trailing)
                            }

                            if let cost = item.costUsd, cost > 0 {
                                Text(Fmt.usd(cost))
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .frame(width: 50, alignment: .trailing)
                            }

                            Text(verbatim: "\(item.durationMs)ms")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 50, alignment: .trailing)
                        }

                        if isOpen {
                            let activeTab = detailTabs[item.id] ?? "summary"
                            VStack(alignment: .leading, spacing: 7) {
                                HStack(spacing: 8) {
                                    Text(verbatim: "\(vm.providerDisplayName(item.provider ?? "—")) · \(item.method) \(item.path)")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .lineLimit(1)

                                    Spacer()

                                    if item.httpTrace != nil {
                                        Picker("", selection: Binding(
                                            get: { activeTab },
                                            set: { detailTabs[item.id] = $0 }
                                        )) {
                                            Text("Summary").tag("summary")
                                            Text("Headers").tag("headers")
                                            Text("Payload").tag("payload")
                                        }
                                        .pickerStyle(.segmented)
                                        .labelsHidden()
                                        .controlSize(.mini)
                                        .frame(width: 195)
                                    }

                                    let copyKey = "\(item.id):\(activeTab)"
                                    let copyLabel: String = {
                                        if copiedId == copyKey { return "Copied" }
                                        switch activeTab {
                                        case "headers": return "Copy Headers"
                                        case "payload": return "Copy Payload"
                                        default: return "Copy Summary"
                                        }
                                    }()

                                    Button(copyLabel) {
                                        let out: String
                                        switch activeTab {
                                        case "headers":
                                            out = formatFullHeaders(item)
                                        case "payload":
                                            out = item.httpTrace?.outboundPayload ?? ""
                                        default:
                                            out = formatFullSummary(item)
                                        }
                                        vm.copyToClipboard(out)
                                        copiedId = copyKey
                                    }
                                    .controlSize(.mini)

                                    if item.httpTrace != nil {
                                        Button(copiedId == "\(item.id):all" ? "Copied All" : "Copy All") {
                                            vm.copyToClipboard(formatFullReport(item))
                                            copiedId = "\(item.id):all"
                                        }
                                        .controlSize(.mini)
                                    }

                                    Button(role: .destructive) {
                                        expandedIds.remove(item.id)
                                        Task { await vm.deleteActivity(id: item.id) }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10.5))
                                    }
                                    .controlSize(.mini)
                                    .help("Delete this log entry from disk")
                                }

                                if activeTab == "headers", let trace = item.httpTrace {
                                    httpHeadersInspectView(trace)
                                } else if activeTab == "payload", let trace = item.httpTrace {
                                    httpPayloadInspectView(trace)
                                } else {
                                    if let up = item.upstreamUrl {
                                        Text(verbatim: "Upstream: \(up)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }

                                    HStack(spacing: 12) {
                                        if item.totalTokens > 0 {
                                            Text("Tokens: \(Fmt.exact(item.inputTokens)) in · \(Fmt.exact(item.outputTokens)) out")
                                        }
                                        if let cats = item.privacyCategories, !cats.isEmpty {
                                            Text("Shield: \(cats.joined(separator: ", "))")
                                                .foregroundStyle(item.privacyBlocked != nil ? Color.orange : Color.green)
                                        }
                                        if item.stream == true {
                                            Text("SSE Stream")
                                        }
                                    }
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)

                                    if let details = item.inspection, !details.isEmpty {
                                        Divider()
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("Deep Inspect — Masked & Blocked (RAM only)")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(.orange)
                                            ForEach(details, id: \.self) { d in
                                                HStack(spacing: 6) {
                                                    Text(d.category)
                                                        .font(.system(size: 9.5, weight: .semibold))
                                                        .foregroundStyle(d.action == "block" ? Color.orange : Color.green)
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 1)
                                                        .background((d.action == "block" ? Color.orange : Color.green).opacity(0.12))
                                                        .clipShape(Capsule())
                                                    Text(verbatim: d.original)
                                                        .font(.system(size: 10.5, design: .monospaced))
                                                        .textSelection(.enabled)
                                                        .lineLimit(1)
                                                    Image(systemName: "arrow.right")
                                                        .font(.system(size: 9))
                                                        .foregroundStyle(.tertiary)
                                                    Text(verbatim: d.replacement)
                                                        .font(.system(size: 10.5, design: .monospaced))
                                                        .foregroundStyle(.secondary)
                                                        .textSelection(.enabled)
                                                        .lineLimit(1)
                                                    Spacer(minLength: 0)
                                                }
                                            }
                                        }
                                    }

                                    if let err = item.error {
                                        Text(verbatim: err)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.orange)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                            .padding(9)
                            .background(Color.primary.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .padding(.leading, 18)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if expandedIds.contains(item.id) {
                            expandedIds.remove(item.id)
                        } else {
                            expandedIds.insert(item.id)
                        }
                    }
                    .contextMenu {
                        Button("Copy Summary") {
                            vm.copyToClipboard(formatFullSummary(item))
                        }
                        if item.httpTrace != nil {
                            Button("Copy Headers") {
                                vm.copyToClipboard(formatFullHeaders(item))
                            }
                            if let p = item.httpTrace?.outboundPayload, !p.isEmpty {
                                Button("Copy Full Payload") {
                                    vm.copyToClipboard(p)
                                }
                            }
                            Button("Copy All (Summary + Headers + Payload)") {
                                vm.copyToClipboard(formatFullReport(item))
                            }
                        }
                        Divider()
                        Button("Delete Entry", role: .destructive) {
                            expandedIds.remove(item.id)
                            Task { await vm.deleteActivity(id: item.id) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder
    private func httpHeadersInspectView(_ trace: HttpTraceInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let stripped = trace.strippedHeaders, !stripped.isEmpty {
                HStack(spacing: 6) {
                    Text("Scrubbed:")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.green)
                    Text(verbatim: stripped.joined(separator: ", "))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                headerColumn(title: "Incoming (Client)", headers: trace.incomingHeaders ?? [:])
                Divider()
                headerColumn(title: "Outbound (Upstream)", headers: trace.outboundHeaders ?? [:])
            }
        }
    }

    private func headerColumn(title: String, headers: [String: String]) -> some View {
        let sorted = headers.sorted(by: { $0.key < $1.key })
        return VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            ForEach(sorted, id: \.key) { k, v in
                HStack(alignment: .top, spacing: 4) {
                    Text(verbatim: "\(k):")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                    Text(verbatim: v)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func httpPayloadInspectView(_ trace: HttpTraceInfo) -> some View {
        if let payload = trace.outboundPayload, !payload.isEmpty {
            let maxVisualChars = 32_000
            let isVisualPreviewTrimmed = payload.count > maxVisualChars
            let visualText = isVisualPreviewTrimmed
                ? String(payload.prefix(maxVisualChars)) + "\n\n… (\(Fmt.exact(payload.count)) chars total — click Copy Payload for full uncropped JSON)"
                : payload

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Sanitized Outbound Payload (\(Fmt.exact(payload.count)) chars · RAM only)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                ScrollView {
                    Text(verbatim: visualText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
                .padding(6)
                .background(Color.primary.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        } else {
            Text("No request body (GET request)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private func formatFullSummary(_ item: ActivityItem) -> String {
        var lines: [String] = []
        lines.append("Timestamp:  \(item.ts)")
        lines.append("Status:     \(item.status) (\(item.durationMs)ms\(item.stream == true ? ", SSE stream" : ""))")
        lines.append("Request:    \(item.method) \(item.path)")
        lines.append("Provider:   \(vm.providerDisplayName(item.provider ?? "—")) (\(item.provider ?? "—"))")
        if let model = item.model { lines.append("Model:      \(model)") }
        if let key = item.keyName { lines.append("VirtualKey: \(key)") }
        if let up = item.upstreamUrl { lines.append("Upstream:   \(up)") }
        lines.append("Tokens:     \(item.inputTokens) in + \(item.outputTokens) out = \(item.totalTokens) total")
        lines.append("Cost:       \(Fmt.usd(item.costUsd ?? 0))")
        if let blocked = item.privacyBlocked {
            lines.append("Shield:     BLOCKED (\(blocked))")
        } else if let masked = item.privacyMasked, masked > 0 {
            let cats = (item.privacyCategories ?? []).joined(separator: ", ")
            lines.append("Shield:     \(masked) masked\(cats.isEmpty ? "" : " (\(cats))")")
        }
        if let err = item.error {
            lines.append("Error:      \(err)")
        }
        if let details = item.inspection, !details.isEmpty {
            lines.append("")
            lines.append("Masked & Blocked Items:")
            for d in details {
                lines.append("  [\(d.category) · \(d.action)] \(d.original) -> \(d.replacement)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func formatFullHeaders(_ item: ActivityItem) -> String {
        guard let trace = item.httpTrace else { return "No header trace captured (enable Deep Inspect first)." }
        var lines: [String] = []
        if let stripped = trace.strippedHeaders, !stripped.isEmpty {
            lines.append("Scrubbed Headers (\(stripped.count)):")
            for h in stripped.sorted() {
                lines.append("  - \(h)")
            }
            lines.append("")
        }
        lines.append("Incoming Headers (Client -> Local Proxy):")
        for (k, v) in (trace.incomingHeaders ?? [:]).sorted(by: { $0.key < $1.key }) {
            lines.append("  \(k): \(v)")
        }
        lines.append("")
        lines.append("Outbound Headers (Local Proxy -> Upstream):")
        for (k, v) in (trace.outboundHeaders ?? [:]).sorted(by: { $0.key < $1.key }) {
            lines.append("  \(k): \(v)")
        }
        return lines.joined(separator: "\n")
    }

    private func formatFullReport(_ item: ActivityItem) -> String {
        var sections: [String] = [
            "=== SUMMARY ===\n\(formatFullSummary(item))"
        ]
        if item.httpTrace != nil {
            sections.append("=== HEADERS ===\n\(formatFullHeaders(item))")
        }
        if let payload = item.httpTrace?.outboundPayload, !payload.isEmpty {
            sections.append("=== OUTBOUND PAYLOAD ===\n\(payload)")
        }
        return sections.joined(separator: "\n\n")
    }
}

struct AboutPaneView: View {
    @ObservedObject private var updater = UpdateChecker.shared

    var body: some View {
        VStack(spacing: 14) {
            Spacer()

            BrandEmblemView(size: 64)

            VStack(spacing: 4) {
                Text(AppMeta.name)
                    .font(.system(size: 19, weight: .semibold))
                Text(verbatim: "Version \(updater.currentVersion)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            updateSection

            VStack(spacing: 10) {
                Text(AppMeta.author)
                    .font(.system(size: 13.5, weight: .medium))

                HStack(spacing: 10) {
                    Button {
                        NSWorkspace.shared.open(AppMeta.websiteURL)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "globe")
                                .font(.system(size: 12))
                            Text(AppMeta.websiteDisplay)
                        }
                    }
                    .controlSize(.regular)

                    Button {
                        NSWorkspace.shared.open(AppMeta.handleURL)
                    } label: {
                        HStack(spacing: 6) {
                            XLogoView(size: 11)
                            Text(AppMeta.handleDisplay)
                        }
                    }
                    .controlSize(.regular)
                }
            }
            .padding(.top, 2)

            Text(AppMeta.copyright)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var updateSection: some View {
        VStack(spacing: 6) {
            switch updater.state {
            case .idle:
                Button("Check for Updates") {
                    updater.checkForUpdates(userInitiated: true)
                }
                .controlSize(.small)

            case .checking:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking GitHub Releases…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

            case .upToDate:
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 12))
                    Text("Up to date")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Button("Check Again") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .controlSize(.mini)
                }

            case .available(let info):
                HStack(spacing: 8) {
                    Button("Update to v\(info.version) & Relaunch") {
                        updater.downloadAndInstall(info)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)

                    Button("Release Notes") {
                        NSWorkspace.shared.open(info.releaseURL)
                    }
                    .controlSize(.small)
                }

            case .downloading(let progress):
                VStack(spacing: 4) {
                    ProgressView(value: progress)
                        .controlSize(.small)
                        .frame(width: 200)
                    Text("Downloading update… \(Int(progress * 100))%")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

            case .verifying:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Verifying checksum & signature…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

            case .installing:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Installing & relaunching…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

            case .error(let msg):
                VStack(spacing: 4) {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                    Button("Retry") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .controlSize(.mini)
                }
            }

            Toggle("Check for updates automatically", isOn: $updater.autoCheckEnabled)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
