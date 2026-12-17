import AppKit
import Combine
import ServiceManagement
import SwiftUI

let appDisplayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "触摸板快捷操作"

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let service = GestureService.shared
    private lazy var recorder = ShortcutRecorder(service: service)
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var installStatus: AnyCancellable?
    private let permissionGuide = PermissionGuide()
    private lazy var toggleItem = NSMenuItem(title: "", action: #selector(toggle), keyEquivalent: "")
    private lazy var statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "hand.tap", accessibilityDescription: appDisplayName)
        statusItem.button?.toolTip = appDisplayName
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(statusLine)
        menu.addItem(.separator())
        menu.addItem(menuItem("快捷键设置…", #selector(showSettings), ","))
        menu.addItem(menuItem("辅助功能授权引导…", #selector(showPermissionGuide), ""))
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        menu.addItem(menuItem("退出 \(appDisplayName)", #selector(quit), "q"))
        statusItem.menu = menu
        self.statusItem = statusItem

        service.start()
        configureLocalInstall()
        if !UserDefaults.standard.bool(forKey: "hasOpened") {
            UserDefaults.standard.set(true, forKey: "hasOpened")
            showSettings()
        }
    }

    private func configureLocalInstall() {
        let arguments = CommandLine.arguments
        let loginItem = SMAppService.mainApp
        if arguments.contains("--enable-login-item"),
           loginItem.status == .notRegistered || loginItem.status == .notFound {
            do {
                try loginItem.register()
            } catch {
                NSLog("登录项注册失败 %@", String(describing: error))
            }
        }
        guard let index = arguments.firstIndex(of: "--report-install-status"),
              arguments.indices.contains(index + 1) else { return }
        let report = URL(fileURLWithPath: arguments[index + 1])
        let login = loginItem.status
        installStatus = service.$status.removeDuplicates().sink { status in
            let result = "\(ProcessInfo.processInfo.processIdentifier)\n\(status.rawValue)\n\(login.rawValue)\n"
            try? Data(result.utf8).write(to: report, options: .atomic)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { service.stop() }
    func windowWillClose(_ notification: Notification) { recorder.cancel() }
    func windowDidResignKey(_ notification: Notification) { recorder.cancel() }

    func menuWillOpen(_ menu: NSMenu) {
        statusLine.title = service.status.rawValue
        toggleItem.title = service.enabled ? "暂停手势" : "启用手势"
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 570, height: 370),
                styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
            )
            window.title = appDisplayName
            window.contentViewController = NSHostingController(
                rootView: SettingsView(service: service, preferences: service.preferences,
                                       recorder: recorder, showPermissionGuide: { [weak self] in self?.showPermissionGuide() })
            )
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func showPermissionGuide() {
        permissionGuide.show(service: service)
    }

    @objc private func toggle() { service.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }

    private func menuItem(_ title: String, _ action: Selector, _ shortcut: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: shortcut)
        item.target = self
        return item
    }
}

if CommandLine.arguments.contains("--self-test") {
    trackpad_self_test()
    testGestures()
    testTrackpadScroll()
    try testBindings()
    testAppDragPayload()
    testGuidePlacement()
} else if CommandLine.arguments.contains("--probe-trackpad") {
    guard trackpad_watch_changes({}) else {
        fputs("Trackpad hotplug watch failed.\n", stderr)
        exit(1)
    }
    let devices = trackpad_start({ _, _, _, _ in }, 0)
    guard devices > 0 else {
        trackpad_unwatch_changes()
        fputs("Trackpad connection failed (\(devices)).\n", stderr)
        exit(1)
    }
    _ = CFRunLoopRunInMode(.defaultMode, 0.25, false)
    let needsReconnect = trackpad_needs_reconnect()
    trackpad_stop()
    trackpad_unwatch_changes()
    guard !needsReconnect else {
        fputs("Trackpad health check unexpectedly requested reconnect.\n", stderr)
        exit(1)
    }
    print("PASS: native MultitouchSupport started, verified healthy, and stopped \(devices) trackpad(s).")
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
