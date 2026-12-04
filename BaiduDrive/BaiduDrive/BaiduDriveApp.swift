import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let model = AppModel()
    private var statusItem: NSStatusItem?
    private var mainWindow: NSWindow?

    private var statusMenuItem: NSMenuItem!
    private var openFinderMenuItem: NSMenuItem!
    private var refreshFinderMenuItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenuBar()
        showMainWindow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "externaldrive.badge.icloud", accessibilityDescription: "BaiduDrive")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "BaiduDrive"
        }

        let menu = NSMenu()
        menu.delegate = self

        statusMenuItem = NSMenuItem(title: "状态检查中...", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        menu.addItem(.separator())

        let openWin = NSMenuItem(title: "打开主窗口", action: #selector(handleOpenWindow), keyEquivalent: "o")
        openWin.target = self
        menu.addItem(openWin)

        openFinderMenuItem = NSMenuItem(title: "在 Finder 中打开网盘", action: #selector(handleOpenFinder), keyEquivalent: "")
        openFinderMenuItem.target = self
        menu.addItem(openFinderMenuItem)

        refreshFinderMenuItem = NSMenuItem(title: "刷新 Finder 目录", action: #selector(handleRefreshFinder), keyEquivalent: "r")
        refreshFinderMenuItem.target = self
        menu.addItem(refreshFinderMenuItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 BaiduDrive", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        if model.loggedIn, let state = model.loginState {
            let name = (state.username?.isEmpty == false ? state.username! : "UK \(state.uk)")
            let mountDesc = model.domainMounted ? "已挂载" : "未挂载"
            statusMenuItem.title = "已登录: \(name) (\(mountDesc))"
        } else {
            statusMenuItem.title = "未登录百度网盘"
        }
        openFinderMenuItem.isEnabled = model.domainMounted
        refreshFinderMenuItem.isEnabled = model.domainMounted
    }

    // MARK: - Window Management

    @objc func showMainWindow() {
        NSApp.setActivationPolicy(.regular)

        if mainWindow == nil {
            let hosting = NSHostingController(rootView: ContentView(model: model))
            let win = NSWindow(contentViewController: hosting)
            win.title = "BaiduDrive"
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.setContentSize(NSSize(width: 720, height: 500))
            win.center()
            win.isReleasedWhenClosed = false
            win.delegate = self
            mainWindow = win
        }

        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        // Hide from Dock immediately when the window closes, leaving only the menu bar icon.
        DispatchQueue.main.async {
            let anyVisible = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
            if !anyVisible {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    // MARK: - Actions

    @objc private func handleOpenWindow() {
        showMainWindow()
    }

    @objc private func handleOpenFinder() {
        model.openInFinder()
    }

    @objc private func handleRefreshFinder() {
        model.refreshFinder()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}

@main
struct BaiduDriveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
