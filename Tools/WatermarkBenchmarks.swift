import AppKit
import Carbon
import Foundation
import SwiftUI

@main
@MainActor
private final class WatermarkBenchmarkApp: NSObject, NSApplicationDelegate {
    private var runner: Task<Void, Never>?

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let delegate = WatermarkBenchmarkApp()
        NSApp.delegate = delegate
        NSApp.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        runner = Task {
            let output = URL(fileURLWithPath: CommandLine.arguments.last!)
            do {
                let report = try await run(output: output)
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: output.appendingPathComponent("results.json"), options: .atomic)
                exit(EXIT_SUCCESS)
            } catch {
                let report = ["failure": String(describing: error)]
                try? JSONSerialization.data(withJSONObject: report).write(to: output.appendingPathComponent("results.json"))
                exit(EXIT_FAILURE)
            }
        }
    }

    private struct Failure: Error { let reason: String }

    private func run(output: URL) async throws -> [String: Any] {
        func check(_ value: @autoclosure () -> Bool, _ reason: String) throws {
            if !value() { throw Failure(reason: reason) }
        }
        func field(in view: NSView) -> NSTextField? {
            if let input = view as? NSTextField, input.isEditable { return input }
            for child in view.subviews {
                if let input = field(in: child) { return input }
            }
            return nil
        }
        func stats(_ samples: [Double]) -> [String: Double] {
            let sorted = samples.sorted()
            return ["median": sorted[sorted.count / 2],
                    "p95": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))],
                    "samples": Double(sorted.count)]
        }
        func snapshot(_ view: NSView, name: String) throws {
            view.layoutSubtreeIfNeeded()
            if let window = view.window,
               let image = CGWindowListCreateImage(
                .null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                [.boundsIgnoreFraming, .bestResolution]
               ) {
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: output.appendingPathComponent(name))
                return
            }
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw Failure(reason: "Unable to render \(name)")
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name))
        }
        func waitForWindow(_ panel: NSWindow) async throws {
            let deadline = ContinuousClock.now + .seconds(1)
            while ContinuousClock.now < deadline {
                let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
                if windows.contains(where: { ($0[kCGWindowNumber as String] as? Int) == panel.windowNumber }) { return }
                await Task.yield()
                try await Task.sleep(for: .milliseconds(1))
            }
            throw Failure(reason: "Window \(panel.windowNumber) not visible to WindowServer; AppKit visible=\(panel.isVisible)")
        }
        let localization = LocalizationManager(initialLanguage: .english)
        let bounds = NSScreen.main!.visibleFrame
        let parent = WatermarkBenchmarkParent(
            contentRect: CGRect(x: bounds.midX - 260, y: bounds.midY - 170, width: 520, height: 340),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        parent.isReleasedWhenClosed = false
        parent.level = .screenSaver
        parent.backgroundColor = .windowBackgroundColor
        // ScreenshotManager activates the editor before the watermark button is
        // available. Match that context, not activation from a background app.
        NSApp.activate(ignoringOtherApps: true)
        parent.makeKeyAndOrderFront(nil)
        defer { parent.close() }
        let activationDeadline = ContinuousClock.now + .seconds(2)
        while (!NSApp.isActive || !parent.isKeyWindow) && ContinuousClock.now < activationDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try check(NSApp.isActive && parent.isKeyWindow, "The screenshot-editor fixture did not become active")
        var readySamples: [Double] = []
        var visibleSamples: [Double] = []

        #if LEGACY_WATERMARK
        for _ in 0..<24 {
            let start = ProcessInfo.processInfo.systemUptime
            let panel = WatermarkEditorPanel(
                contentRect: CGRect(x: 0, y: 0, width: 440, height: 178),
                styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false
            )
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            let host = NSHostingView(rootView: WatermarkEditorPanelView(
                localization: localization, text: .constant("Mactools"), opacity: .constant(0.35),
                onCommit: {}, onCancel: {}
            ))
            host.layoutSubtreeIfNeeded()
            panel.contentView = host
            panel.setContentSize(host.fittingSize)
            panel.setFrameOrigin(CGPoint(x: parent.frame.midX - panel.frame.width / 2, y: parent.frame.midY - panel.frame.height / 2))
            parent.addChildWindow(panel, ordered: .above)
            panel.makeKeyAndOrderFront(nil)
            host.layoutSubtreeIfNeeded()
            if field(in: host) == nil { await Task.yield(); host.layoutSubtreeIfNeeded() }
            guard let input = field(in: host) else { throw Failure(reason: "Legacy input field not created") }
            panel.makeFirstResponder(input)
            input.selectText(nil)
            try check(panel.isKeyWindow && input.currentEditor() === panel.firstResponder, "Legacy input not ready")
            readySamples.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            try await waitForWindow(panel)
            visibleSamples.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            parent.removeChildWindow(panel)
            panel.close()
            await Task.yield()
        }
        return ["implementation": "legacy-create-each-time", "inputReadyMS": stats(readySamples),
                "windowServerVisibleMS": stats(visibleSamples)]
        #else
        let prepareStart = ProcessInfo.processInfo.systemUptime
        let editor = WatermarkEditorController(localization: localization)
        let preparation = (ProcessInfo.processInfo.systemUptime - prepareStart) * 1_000
        try check(!editor.panel.isVisible && !editor.panel.isKeyWindow, "Prewarming activated the panel")
        var windowNumber: Int?
        for _ in 0..<24 {
            let start = ProcessInfo.processInfo.systemUptime
            editor.present(relativeTo: parent, text: "Mactools", opacity: 0.35,
                           onPreview: { _, _ in }, onCommit: { _, _ in }, onCancel: {})
            try check(editor.isReadyForInput, "Native input not ready when present returns")
            readySamples.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            if let windowNumber { try check(windowNumber == editor.panel.windowNumber, "Window was recreated") }
            windowNumber = editor.panel.windowNumber
            try await waitForWindow(editor.panel)
            visibleSamples.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            editor.dismiss()
            await Task.yield()
        }

        var previewValues: [String] = []
        var committedText: String?
        var commitOpacity: Double?
        var cancellations = 0
        editor.present(
            relativeTo: parent, text: "First", opacity: 0.35,
            onPreview: { text, _ in previewValues.append(text) },
            onCommit: { text, opacity in committedText = text; commitOpacity = opacity },
            onCancel: { cancellations += 1 }
        )
        try check(previewValues.isEmpty, "Canvas preview ran before the input could appear")
        guard let input = field(in: editor.panel.contentView!), let textEditor = input.currentEditor() else {
            throw Failure(reason: "No native field editor")
        }
        for i in 0..<20 {
            textEditor.string = "Typing \(i)"
            editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input))
        }
        try await Task.sleep(for: .milliseconds(60))
        try check(previewValues == ["Typing 19"], "Preview was not coalesced or used stale text")
        try snapshot(editor.panel.contentView!, name: "watermark-native-english.png")
        let button = editor.panel.defaultButtonCell?.controlView as! NSButton
        _ = button.sendAction(button.action, to: button.target)
        try check(committedText == "Typing 19" && commitOpacity == 0.35 && !editor.panel.isVisible,
                  "Commit did not use the current native text")
        try await Task.sleep(for: .milliseconds(40))
        try check(previewValues.count == 1, "Hidden preview callback fired")

        editor.present(relativeTo: parent, text: "Immediate", opacity: 0.5,
                       onPreview: { _, _ in throwAwayPreview() },
                       onCommit: { text, _ in committedText = text }, onCancel: { cancellations += 1 })
        _ = button.sendAction(button.action, to: button.target)
        try check(committedText == "Immediate", "Commit before the first preview lost text")

        editor.present(relativeTo: parent, text: "Cancel", opacity: 0.35,
                       onPreview: { _, _ in }, onCommit: { _, _ in }, onCancel: { cancellations += 1 })
        editor.panel.cancelOperation(nil)
        try check(cancellations == 1 && !editor.panel.isVisible, "Escape did not cancel")
        editor.present(relativeTo: parent, text: "Close", opacity: 0.35,
                       onPreview: { _, _ in }, onCommit: { _, _ in }, onCancel: { cancellations += 1 })
        editor.panel.performClose(nil)
        try check(cancellations == 2 && !editor.panel.isVisible, "Close button did not cancel")
        editor.present(relativeTo: parent, text: "Again", opacity: 0.35,
                       onPreview: { _, _ in }, onCommit: { _, _ in }, onCancel: {})
        try check(editor.isReadyForInput && editor.panel.windowNumber == windowNumber, "Reopen lost focus or rebuilt the window")
        editor.dismiss()

        let chinese = WatermarkEditorController(localization: LocalizationManager(initialLanguage: .simplifiedChinese))
        chinese.present(relativeTo: parent, text: "Mactools", opacity: 0.35,
                        onPreview: { _, _ in }, onCommit: { _, _ in }, onCancel: {})
        try await waitForWindow(chinese.panel)
        try await Task.sleep(for: .milliseconds(20))
        try snapshot(chinese.panel.contentView!, name: "watermark-native-chinese.png")
        chinese.dismiss()
        return [
            "implementation": "prewarmed-native-window", "oneTimePreparationMS": preparation,
            "inputReadyMS": stats(readySamples), "windowServerVisibleMS": stats(visibleSamples),
            "passed": ["24 reopens reuse one window and focus synchronously",
                       "typing preview coalesces", "current text and opacity commit",
                       "immediate commit before preview", "cancel and Escape", "close and reopen",
                       "hidden preview callbacks cancelled", "English and Chinese layouts"]
        ]
        #endif
    }
}

private func throwAwayPreview() {}

private final class WatermarkBenchmarkParent: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
