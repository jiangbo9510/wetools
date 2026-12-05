import AppKit
import Carbon
import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settingsStore = JSONFileStore<AppSettings.Snapshot>(fileName: "settings.json")
    private lazy var settings = AppSettings(store: settingsStore)
    private lazy var localization = LocalizationManager(initialLanguage: settings.appLanguage)
    private lazy var providerStore = LLMProviderStore()
    private lazy var clipboardManager = ClipboardManager(settings: settings)
    private lazy var screenshotManager = ScreenshotManager(settings: settings, localization: localization, providerStore: providerStore)
    private let permissionManager = PermissionManager()
    private lazy var hotKeyManager = HotKeyManager(settings: settings)

    private var statusItem: NSStatusItem?
    private var settingsWindowController: NSWindowController?
    private var clipboardHistoryPanel: ClipboardHistoryPanel?
    private var clipboardPasteTargetApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        requestNotificationAuthorization()
        configureMenuBar()
        configureHotKeys()
        clipboardManager.startMonitoring()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let panel = self.clipboardHistoryPanel ?? self.makeClipboardHistoryPanel()
            panel.contentView?.layoutSubtreeIfNeeded()
            _ = self.screenshotManager
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        clipboardHistoryPanel?.cancelPresentation()
        hotKeyManager.unregisterAll()
        clipboardManager.stopMonitoring()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        clipboardManager.stopMonitoring()
        Task { @MainActor in
            await clipboardManager.flushPendingStorage()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func configureMenuBar() {
        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let symbol = NSImage(systemSymbolName: "m.square", accessibilityDescription: "Mactools")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        symbol?.isTemplate = true
        item.button?.image = symbol
        item.button?.toolTip = "Mactools"

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: localization.string("action.screenshotTool"), action: #selector(openScreenshotTool), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: localization.string("action.clipboardHistory"), action: #selector(triggerClipboardHistory), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: localization.string("settings.title"), action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: localization.string("app.quit"), action: #selector(quit), keyEquivalent: "q"))

        for menuItem in menu.items {
            menuItem.target = self
            let symbol: String?
            switch menuItem.action {
            case #selector(openScreenshotTool): symbol = "viewfinder"
            case #selector(triggerClipboardHistory): symbol = "clipboard"
            case #selector(openSettings): symbol = "gearshape"
            default: symbol = nil
            }
            if let symbol {
                menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
        }

        item.menu = menu
        statusItem = item
    }

    private func configureHotKeys() {
        hotKeyManager.onScreenshot = { [weak self] in self?.triggerScreenshot() }
        hotKeyManager.onClipboardHistory = { [weak self] in self?.triggerClipboardHistory() }
        hotKeyManager.onDismissClipboardHistory = { [weak self] in self?.dismissClipboardHistory() }
        hotKeyManager.registerAll()

        settings.onChange = { [weak self] in
            guard let self else { return }
            localization.language = settings.appLanguage
            configureMenuBar()
            settingsWindowController?.window?.title = localization.string("settings.title")
            hotKeyManager.registerAll()
        }
    }

    @objc private func openSettings() {
        dismissClipboardHistory()
        if settingsWindowController == nil {
            let view = SettingsView(
                settings: settings,
                permissionManager: permissionManager,
                localization: localization
            )
            let hostingController = NSHostingController(rootView: view)
            let window = EscapeClosingWindow(contentViewController: hostingController)
            window.title = localization.string("settings.title")
            window.setContentSize(NSSize(width: 620, height: 490))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            settingsWindowController = NSWindowController(window: window)
        }

        NSApp.activate(ignoringOtherApps: true)
        settingsWindowController?.showWindow(nil)
    }

    @objc private func triggerScreenshot() {
        dismissClipboardHistory()
        screenshotManager.startCaptureTool()
    }

    @objc private func openScreenshotTool() {
        triggerScreenshot()
    }

    @objc private func triggerClipboardHistory() {
        showClipboardHistory()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func requestNotificationAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func showClipboardHistory() {
        if clipboardHistoryPanel?.isVisible == true {
            dismissClipboardHistory()
            return
        }
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        clipboardPasteTargetApp = frontmostApp
        let pointer = NSEvent.mouseLocation
        let screens = NSScreen.screens
        guard let primaryTop = screens.first?.frame.maxY else { return }
        hotKeyManager.setClipboardEscapeEnabled(true)
        let panel = clipboardHistoryPanel ?? makeClipboardHistoryPanel()
        panel.present(
            processID: frontmostApp?.processIdentifier, primaryTop: primaryTop,
            visibleFrames: screens.map(\.visibleFrame), pointer: pointer
        )
        clipboardManager.refreshPasteboard()
    }

    private func makeClipboardHistoryPanel() -> ClipboardHistoryPanel {
        let panel = ClipboardHistoryPanel(
            contentRect: NSRect(origin: .zero, size: ClipboardHistoryPlacement.preferredSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = localization.string("clipboard.history")
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.onHide = { [weak self] in self?.hotKeyManager.setClipboardEscapeEnabled(false) }
        let hostingView = NSHostingView(rootView: ClipboardHistoryPanelView(
            clipboardManager: clipboardManager,
            localization: localization,
            onClose: { [weak self] in self?.dismissClipboardHistory() },
            pasteTargetApplication: { [weak self] in self?.clipboardPasteTargetApp },
            onSettings: { [weak self] in self?.openSettings() }
        ))
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: ClipboardHistoryPlacement.preferredSize)
        panel.contentView = hostingView
        clipboardHistoryPanel = panel
        return panel
    }

    private func dismissClipboardHistory() {
        clipboardHistoryPanel?.cancelPresentation()
        clipboardHistoryPanel?.orderOut(nil)
        hotKeyManager.setClipboardEscapeEnabled(false)
    }
}

private final class EscapeClosingWindow: NSWindow {
    private var localEscapeMonitor: Any?
    private var globalEscapeMonitor: Any?

    override func makeKeyAndOrderFront(_ sender: Any?) {
        super.makeKeyAndOrderFront(sender)
        installEscapeMonitors()
    }

    override func close() {
        removeEscapeMonitors()
        super.close()
    }

    private func installEscapeMonitors() {
        guard localEscapeMonitor == nil, globalEscapeMonitor == nil else { return }
        localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Int(event.keyCode) == kVK_Escape else { return event }
            self?.close()
            return nil
        }
        globalEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Int(event.keyCode) == kVK_Escape else { return }
            DispatchQueue.main.async {
                self?.close()
            }
        }
    }

    private func removeEscapeMonitors() {
        if let localEscapeMonitor {
            NSEvent.removeMonitor(localEscapeMonitor)
            self.localEscapeMonitor = nil
        }
        if let globalEscapeMonitor {
            NSEvent.removeMonitor(globalEscapeMonitor)
            self.globalEscapeMonitor = nil
        }
    }
}
