import Carbon
import AppKit
import Foundation

@MainActor
final class HotKeyManager {
    enum HotKeyAction: UInt32, CaseIterable {
        case screenshot = 1
        case clipboardHistory = 2
        case dismissClipboardHistory = 3
    }

    var onScreenshot: (() -> Void)?
    var onClipboardHistory: (() -> Void)?
    var onDismissClipboardHistory: (() -> Void)?

    private weak var settings: AppSettings?
    private var registeredRefs: [EventHotKeyRef] = []
    private var clipboardEscapeRef: EventHotKeyRef?
    private var fallbackActions: Set<HotKeyAction> = []
    private var eventHandler: EventHandlerRef?
    private var fallbackGlobalMonitor: Any?
    private var fallbackLocalMonitor: Any?

    init(settings: AppSettings) {
        self.settings = settings
        installEventHandler()
    }

    deinit {
        for ref in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        MainActor.assumeIsolated {
            setClipboardEscapeEnabled(false)
            removeFallbackMonitors()
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }

    func registerAll() {
        guard let settings else { return }
        unregisterConfiguredHotKeys()

        register(settings.screenshotHotKey, action: .screenshot)
        register(settings.clipboardHistoryHotKey, action: .clipboardHistory)
        if !fallbackActions.isEmpty {
            installFallbackMonitors()
        }
    }

    func unregisterAll() {
        unregisterConfiguredHotKeys()
        setClipboardEscapeEnabled(false)
    }

    private func unregisterConfiguredHotKeys() {
        for ref in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        fallbackActions.removeAll()
        removeFallbackMonitors()
    }

    func setClipboardEscapeEnabled(_ enabled: Bool) {
        if enabled, clipboardEscapeRef == nil {
            let id = EventHotKeyID(signature: OSType(UInt32("WTLS".fourCharCode)), id: HotKeyAction.dismissClipboardHistory.rawValue)
            RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &clipboardEscapeRef)
        } else if !enabled, let clipboardEscapeRef {
            UnregisterEventHotKey(clipboardEscapeRef)
            self.clipboardEscapeRef = nil
        }
    }

    private func register(_ hotKey: HotKey, action: HotKeyAction) {
        var hotKeyRef: EventHotKeyRef?
        let signature = OSType(UInt32("WTLS".fourCharCode))
        let id = EventHotKeyID(signature: signature, id: action.rawValue)
        let status = RegisterEventHotKey(hotKey.key.keyCode, hotKey.modifiers.rawValue, id, GetApplicationEventTarget(), 0, &hotKeyRef)

        if status == noErr, let hotKeyRef {
            registeredRefs.append(hotKeyRef)
        } else {
            fallbackActions.insert(action)
            NSLog("Failed to register hot key \(hotKey.displayText), status: \(status)")
        }
    }

    private func installEventHandler() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData else { return noErr }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()

                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )

                guard status == noErr else { return status }
                guard hotKeyID.signature == OSType(UInt32("WTLS".fourCharCode)) else {
                    return OSStatus(eventNotHandledErr)
                }
                if Thread.isMainThread {
                    MainActor.assumeIsolated { manager.handle(actionID: hotKeyID.id) }
                } else {
                    Task { @MainActor in manager.handle(actionID: hotKeyID.id) }
                }
                return noErr
            },
            1,
            &eventType,
            selfPointer,
            &eventHandler
        )
    }

    private func handle(actionID: UInt32) {
        guard let action = HotKeyAction(rawValue: actionID) else { return }

        switch action {
        case .screenshot:
            onScreenshot?()
        case .clipboardHistory:
            onClipboardHistory?()
        case .dismissClipboardHistory:
            onDismissClipboardHistory?()
        }
    }

    private func installFallbackMonitors() {
        removeFallbackMonitors()
        fallbackGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor in
                self?.handleFallback(event: event)
            }
        }
        fallbackLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.handleFallback(event: event) {
                return nil
            }
            return event
        }
    }

    private func removeFallbackMonitors() {
        if let fallbackGlobalMonitor {
            NSEvent.removeMonitor(fallbackGlobalMonitor)
            self.fallbackGlobalMonitor = nil
        }
        if let fallbackLocalMonitor {
            NSEvent.removeMonitor(fallbackLocalMonitor)
            self.fallbackLocalMonitor = nil
        }
    }

    @discardableResult
    private func handleFallback(event: NSEvent) -> Bool {
        guard let settings else { return false }
        if fallbackActions.contains(.screenshot), event.matches(settings.screenshotHotKey) {
            NSLog("Screenshot fallback hot key triggered")
            onScreenshot?()
            return true
        }
        if fallbackActions.contains(.clipboardHistory), event.matches(settings.clipboardHistoryHotKey) {
            NSLog("Clipboard fallback hot key triggered")
            onClipboardHistory?()
            return true
        }
        return false
    }
}

private extension String {
    var fourCharCode: FourCharCode {
        var result: FourCharCode = 0
        for scalar in unicodeScalars.prefix(4) {
            result = (result << 8) + FourCharCode(scalar.value)
        }
        return result
    }
}

private extension NSEvent {
    func matches(_ hotKey: HotKey) -> Bool {
        guard UInt32(keyCode) == hotKey.key.keyCode else { return false }
        let flags = modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.contains(.command) == hotKey.modifiers.contains(.command) &&
            flags.contains(.option) == hotKey.modifiers.contains(.option) &&
            flags.contains(.control) == hotKey.modifiers.contains(.control) &&
            flags.contains(.shift) == hotKey.modifiers.contains(.shift)
    }
}
