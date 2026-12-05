// Composed with the app files by test_interactions.sh. All history is synthetic.
@main
@MainActor
private final class InteractionSmokeApp: NSObject, NSApplicationDelegate {
    private var runner: Task<Void, Never>?
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let delegate = InteractionSmokeApp()
        NSApp.delegate = delegate
        NSApp.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        runner = Task {
            let output = URL(fileURLWithPath: CommandLine.arguments.last!)
            let report: [String: Any]
            do {
                let driver = AppDelegate()
                report = try await driver.testInteractions(output: output)
            } catch {
                report = ["failure": String(describing: error)]
            }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output.appendingPathComponent("results.json"), options: .atomic)
            }
            exit(report["failure"] == nil ? EXIT_SUCCESS : EXIT_FAILURE)
        }
    }
}

fileprivate extension AppDelegate {
    struct InteractionFailure: Error { let message: String }
    func testInteractions(output: URL) async throws -> [String: Any] {
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw InteractionFailure(message: message) }
        }
        func key(_ code: Int, to panel: ClipboardHistoryPanel) throws {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: true, keyCode: UInt16(code)
            )
            panel.sendEvent(try { guard let event else { throw InteractionFailure(message: "No key event") }; return event }())
        }
        func snapshot(_ view: NSView, _ name: String) throws {
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw InteractionFailure(message: "Cannot snapshot \(name)")
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name))
        }

        let fixtures = (0..<1_000).map { index in
            ClipboardItem(
                id: UUID(), kind: .text, preview: "Test clipboard row \(index)",
                text: "Synthetic content \(index)", imagePath: nil, filePath: nil, fileType: nil,
                contentHash: String(index), createdAt: .now
            )
        }
        clipboardManager.seedInteractionItems(fixtures)
        let panel = makeClipboardHistoryPanel()
        defer { panel.close() }
        let bounds = NSScreen.main!.visibleFrame
        let pointer = CGPoint(x: bounds.midX, y: bounds.midY)
        panel.setFrame(ClipboardHistoryPlacement.frame(visibleFrames: [bounds], focusedFrame: nil, pointer: pointer), display: false)
        panel.makeKeyAndOrderFront(nil)
        let tableDeadline = ContinuousClock.now + .seconds(2)
        while panel.historyTable?.numberOfRows != 1_000 && ContinuousClock.now < tableDeadline {
            panel.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let table = panel.historyTable else { throw InteractionFailure(message: "Native history table missing") }
        panel.contentView?.layoutSubtreeIfNeeded()
        try snapshot(panel.contentView!, "clipboard-initial.png")
        try check(table.numberOfRows == 1_000, "Missing history rows")
        for index in 1...95 {
            try key(kVK_DownArrow, to: panel)
            try check(table.selectedRow == index, "Arrow selected the wrong row")
            try check(
                table.visibleRect.intersects(table.rect(ofRow: index)),
                "Selected row \(index) is not visible: visible=\(table.visibleRect), row=\(table.rect(ofRow: index)), table=\(table.frame)"
            )
            await Task.yield()
        }
        try key(kVK_PageDown, to: panel)
        try check(table.selectedRow == 115, "Page Down failed")
        try key(kVK_PageUp, to: panel)
        try check(table.selectedRow == 95, "Page Up failed")
        try key(kVK_End, to: panel)
        try check(table.selectedRow == 999, "End failed")
        guard let coordinator = table.delegate as? ClipboardHistoryList.Coordinator else {
            throw InteractionFailure(message: "History coordinator missing")
        }
        var pastedID: UUID?
        coordinator.onPaste = { pastedID = $0.id }
        try key(kVK_Return, to: panel)
        try check(pastedID == fixtures[999].id, "Return used a stale selection")
        var deletedID: UUID?
        coordinator.onDelete = { deletedID = $0.id }
        try key(kVK_Delete, to: panel)
        try check(deletedID == fixtures[999].id, "Delete used a stale selection")
        try key(kVK_Home, to: panel)
        try check(table.selectedRow == 0, "Home failed")
        await Task.yield()
        try snapshot(panel.contentView!, "clipboard.png")
        func dragView(in view: NSView) -> ClipboardPanelDragView? {
            if let drag = view as? ClipboardPanelDragView { return drag }
            return view.subviews.lazy.compactMap { dragView(in: $0) }.first
        }
        try check((dragView(in: panel.contentView!)?.bounds.width ?? 0) >= 24, "Footer drag region missing")
        try check(dragView(in: panel.contentView!)?.bounds.height == 28, "Footer drag region stretched vertically")
        try check(dragView(in: panel.contentView!)?.mouseDownCanMoveWindow == true, "Footer cannot move the window")
        let chineseHost = NSHostingView(rootView: ClipboardHistoryPanelView(
            clipboardManager: clipboardManager,
            localization: LocalizationManager(initialLanguage: .simplifiedChinese),
            onClose: {}, pasteTargetApplication: { nil }, onSettings: {}
        ))
        chineseHost.sizingOptions = []
        chineseHost.frame = CGRect(origin: .zero, size: panel.frame.size)
        panel.contentView = chineseHost
        await Task.yield()
        try snapshot(panel.contentView!, "clipboard-chinese.png")
        try key(kVK_Escape, to: panel)
        try check(!panel.isVisible, "Escape did not dismiss history")

        let screens = [CGRect(x: 0, y: 24, width: 1_440, height: 876), CGRect(x: -1_280, y: 0, width: 1_280, height: 800)]
        for screen in screens {
            for point in [
                CGPoint(x: screen.minX + 8, y: screen.minY + 8),
                CGPoint(x: screen.maxX - 8, y: screen.maxY - 8),
                CGPoint(x: screen.midX, y: screen.midY)
            ] {
                let frame = ClipboardHistoryPlacement.frame(visibleFrames: screens, focusedFrame: nil, pointer: point)
                try check(screen.contains(frame), "Cursor placement escaped its display")
                let focus = CGRect(x: screen.midX - 150, y: screen.midY - 24, width: 300, height: 48)
                let avoided = ClipboardHistoryPlacement.frame(visibleFrames: screens, focusedFrame: focus, pointer: point)
                try check(screen.contains(avoided) && !avoided.intersects(focus), "Popup covers the input field")
            }
        }
        let start = ProcessInfo.processInfo.systemUptime
        panel.present(processID: nil, primaryTop: bounds.maxY, visibleFrames: [bounds], pointer: pointer, focusLookup: {
            Thread.sleep(forTimeInterval: 0.25)
            return nil
        })
        while !panel.isVisible && ProcessInfo.processInfo.systemUptime - start < 0.2 {
            try await Task.sleep(for: .milliseconds(1))
        }
        let latency = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        try check(panel.isVisible && latency < 150, "Slow AX query blocked popup")
        try key(kVK_Escape, to: panel)
        try await Task.sleep(for: .milliseconds(280))
        try check(!panel.isVisible, "Late AX query reopened a dismissed panel")
        let watermark = NSHostingView(rootView: WatermarkPatternView(text: "Mactools", color: .red.opacity(0.35)))
        watermark.frame = CGRect(x: 0, y: 0, width: 720, height: 420)
        try snapshot(watermark, "watermark.png")
        let editor = WatermarkEditorController(localization: localization)
        editor.present(relativeTo: nil, text: "Mactools", opacity: 0.35, onPreview: { _, _ in }, onCommit: { _, _ in }, onCancel: {})
        try check(editor.isReadyForInput, "Watermark input did not focus immediately")
        try snapshot(editor.panel.contentView!, "watermark-options.png")
        editor.dismiss()
        let colors = [UInt8](repeating: 180, count: 200 * 120 * 4)
        let provider = CGDataProvider(data: Data(colors) as CFData)!
        let raster = CGImage(
            width: 200, height: 120, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 800,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        let retina = NSImage(cgImage: raster, size: CGSize(width: 100, height: 60))
        let cropped = retina.croppedFromTopLeftRect(CGRect(x: 10, y: 12, width: 24, height: 18))
        try check(cropped?.size == CGSize(width: 24, height: 18), "Crop changed point dimensions")
        try check(cropped?.cgImage?.width == 48 && cropped?.cgImage?.height == 36, "Crop lost Retina resolution")
        try check(ScreenshotRenderer.render(base: retina, annotations: []) === retina, "Unedited export made an unnecessary copy")
        let captureChecks = try await screenshotManager.testPreparedCapture(output: output)
        return [
            "passed": [
                "1000 history rows; selected item always visible",
                "Up/Down, Page Up/Down, Home/End, Return, Delete, Escape",
                "Footer native drag region",
                "Cursor positioning and input avoidance on both displays",
                "Slow AX lookup does not block or reopen a dismissed popup",
                "Watermark canvas and options rendered",
                "Retina cropping and zero-copy unedited export"
            ] + captureChecks,
            "slowAXPopupMS": latency
        ]
    }
}

fileprivate extension ScreenshotManager {
    func testPreparedCapture(output: URL) async throws -> [String] {
        func require(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw AppDelegate.InteractionFailure(message: message) }
        }
        let screen = NSScreen.main!
        let scale = screen.backingScaleFactor
        let context = CGContext(
            data: nil, width: Int(screen.frame.width * scale), height: Int(screen.frame.height * scale),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.7, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let background = NSImage(cgImage: context.makeImage()!, size: screen.frame.size)
        let snapshot = try ScreenCaptureSnapshot(background: background, screen: screen)
        try require(snapshot.matches(screen), "Prepared snapshot lost display identity or scale")
        let rect = CGRect(x: screen.frame.midX - 200, y: screen.frame.midY - 120, width: 400, height: 240)
        let selected = try snapshot.selection(rect)
        var proposed = CGRect(origin: .zero, size: selected.size)
        let selectedCG = selected.cgImage(forProposedRect: &proposed, context: nil, hints: nil)!
        try require(selectedCG.width == Int(400 * scale) && selectedCG.height == Int(240 * scale),
                    "Prepared crop changed physical resolution")
        let rounded = selected.withRoundedCorners(radius: 12)
        proposed = CGRect(origin: .zero, size: rounded.size)
        let roundedCG = rounded.cgImage(forProposedRect: &proposed, context: nil, hints: nil)!
        let bitmap = NSBitmapImageRep(cgImage: roundedCG)
        try require(roundedCG.width == selectedCG.width && roundedCG.height == selectedCG.height,
                    "Rounded crop lost Retina pixels")
        try require(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0, "Rounded corner is not transparent")
        try require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent == 1,
                    "Rounded crop erased its center")

        var visibleMS: [Double] = []
        for _ in 0..<5 {
            let window = ScreenshotSelectionWindow(screen: screen, localization: localization) { _, _, _, _ in }
            selectionWindow = window
            (window.contentView as? ScreenshotSelectionView)?.showSnapshot(snapshot)
            window.orderFrontRegardless()
            selectionCaptureTask = Task { snapshot }
            let prepared = finishSelectionWindow(preservingCapture: true)
            try require(selectionTransitionWindow === window && window.isVisible,
                        "Confirmation hid the selection before its editor was ready")
            let start = ProcessInfo.processInfo.systemUptime
            captureArea(on: screen, rect: rect, preparedCapture: prepared, selectedCornerRadius: 0)
            let deadline = ContinuousClock.now + .seconds(3)
            while previewWindowController?.window?.isVisible != true && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try require(previewWindowController?.window?.frame == screen.frame,
                        "Prepared preview was missing or moved to the wrong display")
            try require(selectionTransitionWindow == nil && !window.isVisible,
                        "Editor handoff left the selection overlay on screen")
            visibleMS.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            let host = previewWindowController!.window!.contentView as! NSHostingView<ScreenshotPreviewView>
            try require(host.rootView.image.size == rect.size && host.rootView.screenImage === snapshot.background,
                        "Confirmation did not use the frozen selection frame")
            if visibleMS.count == 1 {
                host.layoutSubtreeIfNeeded()
                guard let rendered = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw AppDelegate.InteractionFailure(message: "Prepared editor did not render")
                }
                host.cacheDisplay(in: host.bounds, to: rendered)
                let center = rendered.colorAt(x: rendered.pixelsWide / 2, y: rendered.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
                let outside = rendered.colorAt(x: 8, y: 8)?.usingColorSpace(.deviceRGB)
                try require((center?.greenComponent ?? 0) > (outside?.greenComponent ?? 1) + 0.08,
                            "The editor was blank or did not preserve selection brightness")
                try rendered.representation(using: .png, properties: [:])?.write(
                    to: output.appendingPathComponent("prepared-screenshot-editor.png")
                )
            }
            previewWindowController?.close()
            previewWindowController = nil
        }
        let pending = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(120))
            return snapshot
        }
        captureArea(on: screen, rect: rect, preparedCapture: pending, selectedCornerRadius: 0)
        handleCaptureEscape()
        try await Task.sleep(for: .milliseconds(160))
        try require(previewWindowController == nil && areaCaptureTask == nil,
                    "A cancelled capture displayed a late preview")
        let timings = try JSONSerialization.data(withJSONObject: ["preparedScreenshotAppKitVisibleMS": visibleMS],
                                                options: [.prettyPrinted, .sortedKeys])
        try timings.write(to: output.appendingPathComponent("prepared-capture-timings.json"))
        return ["Prepared frame crop and rounded corners preserve physical pixels",
                "Five prepared captures preserve the selection until the editor takes over",
                "Escape while a frame is pending prevents a late preview"]
    }
}

fileprivate extension ClipboardManager {
    func seedInteractionItems(_ entries: [ClipboardItem]) { items = entries }
}
