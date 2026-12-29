import AppKit
import SwiftUI

struct ConfigPanelWindowView: View {
    @ObservedObject var vm: CompanionViewModel

    var body: some View {
        Group {
            switch vm.selectedPane {
            case .keys:
                KeysPaneView(vm: vm)
            case .providers:
                ProvidersPaneView(vm: vm)
            case .privacy:
                PrivacyPaneView(vm: vm)
            case .log:
                LogPaneView(vm: vm)
            case .about:
                AboutPaneView()
            }
        }
        .frame(width: 860, height: 580)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate, NSToolbarDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var configWindow: NSWindow?
    private let vm = CompanionViewModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(running: false)

        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: MenuBarDropdownView(vm: vm))

        vm.onRunningChanged = { [weak self] running in
            self?.updateStatusIcon(running: running)
        }

        vm.onOpenPanelRequested = { [weak self] pane in
            self?.showConfigWindow(pane: pane)
        }

        Task {
            await vm.refresh()
            vm.startBackgroundEventStream()
            UpdateChecker.shared.scheduleAutomaticCheckIfNeeded()
            if CommandLine.arguments.contains("--login") && !vm.proxyRunning {
                await vm.toggleProxy()
            }
            if CommandLine.arguments.contains("--panel") {
                showConfigWindow(pane: .keys)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showConfigWindow(pane: nil)
        return true
    }

    private func updateStatusIcon(running: Bool) {
        guard let button = statusItem.button else { return }
        button.image = GatewayIcon.menuBarImage(running: running)
        button.toolTip = running ? "Local LLM Proxy" : "Local LLM Proxy (Stopped)"
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
        } else if let button = statusItem.button {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            vm.surfaceOpened()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        vm.surfaceClosed()
    }

    @objc func showConfigWindowAction(_ sender: AnyObject?) { showConfigWindow(pane: .keys) }
    @objc func showAboutAction(_ sender: AnyObject?) { showConfigWindow(pane: .about) }

    @objc func checkForUpdatesAction(_ sender: AnyObject?) {
        showConfigWindow(pane: .about)
        UpdateChecker.shared.checkForUpdates(userInitiated: true)
    }

    @objc func switchPaneKeys(_ sender: AnyObject?) { showConfigWindow(pane: .keys) }
    @objc func switchPaneProviders(_ sender: AnyObject?) { showConfigWindow(pane: .providers) }
    @objc func switchPanePrivacy(_ sender: AnyObject?) { showConfigWindow(pane: .privacy) }
    @objc func switchPaneLog(_ sender: AnyObject?) { showConfigWindow(pane: .log) }
    @objc func switchPaneAbout(_ sender: AnyObject?) { showConfigWindow(pane: .about) }

    @objc func toggleProxyAction(_ sender: AnyObject?) {
        Task { await vm.toggleProxy() }
    }

    @objc private func selectToolbarPane(_ sender: NSToolbarItem) {
        guard let pane = ConfigPane.from(toolbarID: sender.itemIdentifier) else { return }
        vm.selectedPane = pane
        configWindow?.title = pane.rawValue
        configWindow?.toolbar?.selectedItemIdentifier = pane.toolbarID
    }

    func showConfigWindow(pane: ConfigPane?) {
        if popover.isShown {
            popover.performClose(nil)
        }
        if let pane {
            vm.selectedPane = pane
        }

        NSApp.setActivationPolicy(.regular)

        if configWindow == nil {
            let hosting = NSHostingController(rootView: ConfigPanelWindowView(vm: vm))
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            win.title = vm.selectedPane.rawValue
            win.contentViewController = hosting
            win.isReleasedWhenClosed = false
            win.delegate = self

            let toolbar = NSToolbar(identifier: "llmp.settings.toolbar")
            toolbar.delegate = self
            toolbar.displayMode = .iconAndLabel
            toolbar.allowsUserCustomization = false
            toolbar.selectedItemIdentifier = vm.selectedPane.toolbarID
            win.toolbar = toolbar
            win.toolbarStyle = .preference

            win.center()
            configWindow = win
            vm.surfaceOpened()
        } else {
            configWindow?.title = vm.selectedPane.rawValue
            configWindow?.toolbar?.selectedItemIdentifier = vm.selectedPane.toolbarID
            if !(configWindow?.isVisible ?? false) {
                vm.surfaceOpened()
            }
        }

        configWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        vm.surfaceClosed()
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ConfigPane.allCases.map(\.toolbarID)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ConfigPane.allCases.map(\.toolbarID)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ConfigPane.allCases.map(\.toolbarID)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = ConfigPane.from(toolbarID: itemIdentifier) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = pane.rawValue
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.rawValue)
        item.target = self
        item.action = #selector(selectToolbarPane(_:))
        return item
    }

    private func installMenus() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: AppMeta.name)
        appMenu.addItem(withTitle: "About \(AppMeta.name)", action: #selector(showAboutAction(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdatesAction(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showConfigWindowAction(_:)), keyEquivalent: ",")
        appMenu.addItem(withTitle: "Start / Stop Proxy", action: #selector(toggleProxyAction(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide \(AppMeta.name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit \(AppMeta.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Keys", action: #selector(switchPaneKeys(_:)), keyEquivalent: "1")
        viewMenu.addItem(withTitle: "Providers", action: #selector(switchPaneProviders(_:)), keyEquivalent: "2")
        viewMenu.addItem(withTitle: "Privacy", action: #selector(switchPanePrivacy(_:)), keyEquivalent: "3")
        viewMenu.addItem(withTitle: "Log", action: #selector(switchPaneLog(_:)), keyEquivalent: "4")
        viewMenu.addItem(withTitle: "About", action: #selector(switchPaneAbout(_:)), keyEquivalent: "5")
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }
}

@main
struct LocalLLMProxyCompanionMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
