import AppKit
import SwiftUI

/// Sleek non-activating floating top-right macOS Shield HUD banner.
/// Appears cleanly when Privacy Shield blocks a leaked secret or masks PII
/// without stealing keyboard focus (works even during Focus / Do Not Disturb).
@MainActor
final class ShieldNotifier {
    static let shared = ShieldNotifier()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private var lastShownIds: Set<String> = []

    private init() {}

    func handleActivity(_ item: ActivityItem, privacy: PrivacyConfig, onTap: @escaping () -> Void) {
        guard !lastShownIds.contains(item.id) else { return }
        lastShownIds.insert(item.id)
        if lastShownIds.count > 200 {
            lastShownIds.removeAll()
            lastShownIds.insert(item.id)
        }

        let prefs = privacy.effectiveNotifications

        if let blocked = item.privacyBlocked, prefs.onBlocked {
            let keyPart = item.keyName.map { "\($0) · " } ?? ""
            let provPart = item.provider.map { Fmt.shortProvider($0) } ?? "proxy"
            show(
                kind: .blocked,
                title: "Privacy Shield Blocked Secret",
                detail: "\(keyPart)\(provPart) — \(blocked.replacingOccurrences(of: "_", with: " ")) prevented from leaving Mac",
                playSound: prefs.sound,
                onTap: onTap
            )
            return
        }

        if let masked = item.privacyMasked, masked > 0, prefs.onMasked {
            let cats = (item.privacyCategories ?? []).prefix(3).joined(separator: ", ")
            let catSuffix = cats.isEmpty ? "" : " (\(cats))"
            let keyPart = item.keyName.map { "\($0) → " } ?? ""
            let provPart = item.provider.map { Fmt.shortProvider($0) } ?? "upstream"
            show(
                kind: .masked,
                title: "Shield Masked \(masked) \(masked == 1 ? "Item" : "Items")",
                detail: "\(keyPart)\(provPart)\(catSuffix)",
                playSound: prefs.sound,
                onTap: onTap
            )
        }
    }

    enum Kind {
        case masked
        case blocked
    }

    func show(kind: Kind, title: String, detail: String, playSound: Bool = false, onTap: (() -> Void)? = nil) {
        dismissTask?.cancel()

        if playSound {
            let soundName = kind == .blocked ? "Basso" : "Pop"
            NSSound(named: NSSound.Name(soundName))?.play()
        }

        let card = ShieldHUDCard(
            kind: kind,
            title: title,
            detail: detail,
            onTap: { [weak self] in
                self?.dismiss()
                onTap?()
            },
            onClose: { [weak self] in
                self?.dismiss()
            }
        )

        let width: CGFloat = 330
        let hosting = NSHostingView(rootView: card)
        let height = max(62, min(104, hosting.fittingSize.height))
        let size = NSSize(width: width, height: height)

        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: visible.maxX - size.width - 14, y: visible.maxY - size.height - 12)
        let targetFrame = NSRect(origin: origin, size: size)

        let activePanel: NSPanel
        if let existing = panel {
            activePanel = existing
            activePanel.contentView = hosting
            activePanel.setFrame(targetFrame, display: true)
        } else {
            let p = NSPanel(
                contentRect: targetFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.contentView = hosting
            self.panel = p
            activePanel = p
        }

        activePanel.alphaValue = 0.0
        activePanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            activePanel.animator().alphaValue = 1.0
        }

        dismissTask = Task { @MainActor [weak self] in
            let holdNs: UInt64 = kind == .blocked ? 4_800_000_000 : 3_200_000_000
            try? await Task.sleep(nanoseconds: holdNs)
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        guard let activePanel = panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.20
            activePanel.animator().alphaValue = 0.0
        }, completionHandler: { [weak activePanel] in
            activePanel?.orderOut(nil)
        })
    }
}

private struct ShieldHUDCard: View {
    let kind: ShieldNotifier.Kind
    let title: String
    let detail: String
    let onTap: () -> Void
    let onClose: () -> Void

    @State private var hovering = false

    private var accent: Color {
        kind == .blocked ? .orange : .green
    }

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accent.opacity(0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: kind == .blocked ? "shield.slash.fill" : "shield.lefthalf.filled")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            if hovering {
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { onTap() }
    }
}
