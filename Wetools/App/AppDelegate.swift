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
    private var clipboardPresentationTask: Task<Void, Never>?
    private var clipboardPasteTargetApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        requestNotificationAuthorization()
        configureMenuBar()
        configureHotKeys()
        clipboardManager.startMonitoring()
    }

    func applicationWillTerminate(_ notification: Notification) {
        clipboardPresentationTask?.cancel()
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
        item.button?.image = NSImage(systemSymbolName: "bolt.circle", accessibilityDescription: "Wetools")
        item.button?.toolTip = "Wetools"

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
        guard clipboardPresentationTask == nil, clipboardHistoryPanel?.isVisible != true else { return }
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        clipboardPasteTargetApp = frontmostApp
        clipboardManager.refreshPasteboard()
        let pointer = NSEvent.mouseLocation
        let screens = NSScreen.screens
        guard let primaryTop = screens.first?.frame.maxY else { return }
        let pid = frontmostApp?.processIdentifier
        hotKeyManager.setClipboardEscapeEnabled(true)

        let focusLookup = Task.detached(priority: .userInitiated) {
            pid.flatMap { ClipboardHistoryPlacement.focusedFrame(processID: $0, primaryTop: primaryTop) }
        }
        clipboardPresentationTask = Task { @MainActor [weak self] in
            let focusedFrame = await focusLookup.value
            guard let self, !Task.isCancelled else { return }
            clipboardPresentationTask = nil
            let frame = ClipboardHistoryPlacement.frame(
                visibleFrames: screens.map(\.visibleFrame),
                focusedFrame: focusedFrame,
                pointer: pointer
            )
            let panel = clipboardHistoryPanel ?? makeClipboardHistoryPanel()
            panel.setFrame(frame, display: false)
            panel.makeKeyAndOrderFront(nil)
        }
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
        panel.contentView = hostingView
        clipboardHistoryPanel = panel
        return panel
    }

    private func dismissClipboardHistory() {
        clipboardPresentationTask?.cancel()
        clipboardPresentationTask = nil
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
