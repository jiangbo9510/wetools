// Appended to ScreenshotManager.swift by test_scrolling_panel.sh so tests exercise
// the real private window lifecycle without adding production test hooks.
@main
@MainActor
private final class ScrollingPanelSmokeDelegate: NSObject, NSApplicationDelegate {
    private var fixtureWindow: NSWindow?
    private var worker: Task<Void, Never>?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = ScrollingPanelSmokeDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let output = URL(fileURLWithPath: CommandLine.arguments.last!, isDirectory: true)
        if CommandLine.arguments.contains("--fixture") {
            showFixture(output: output)
            return
        }
        worker = Task {
            let result: String
            do {
                let manager = ScreenshotManager(
                    settings: AppSettings(store: JSONFileStore(fileName: "settings.json")),
                    localization: LocalizationManager(initialLanguage: .english),
                    providerStore: LLMProviderStore()
                )
                result = try await manager.testScrollingPanel(output: output)
            } catch {
                result = "FAIL: \(error)"
            }
            try? result.write(to: output.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
            exit(result.hasPrefix("PASS") ? EXIT_SUCCESS : EXIT_FAILURE)
        }
    }

    private func showFixture(output: URL) {
        let rect = ScreenshotManager.smokeSelection(on: NSScreen.main!)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .floating
        window.hidesOnDeactivate = false
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: rect.size))
        scroll.documentView = ScrollingPanelSmokeDocument(frame: CGRect(x: 0, y: 0, width: rect.width, height: 1_200))
        window.contentView = scroll
        window.orderFrontRegardless()
        fixtureWindow = window
        FileManager.default.createFile(atPath: output.appendingPathComponent("ready").path, contents: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine(), let offset = Double(line) {
                DispatchQueue.main.async {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: offset))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    window.displayIfNeeded()
                    try? String(Int(offset)).write(
                        to: output.appendingPathComponent("offset.txt"), atomically: true, encoding: .utf8
                    )
                }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

private extension ScreenshotManager {
    struct SmokeFailure: Error, CustomStringConvertible { let description: String }

    static func smokeSelection(on screen: NSScreen) -> CGRect {
        let frame = screen.visibleFrame
        return CGRect(x: floor(frame.midX - 220), y: floor(frame.midY - 120), width: 440, height: 240)
    }

    func testScrollingPanel(output: URL) async throws -> String {
        func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw SmokeFailure(description: message) }
        }
        func wait(_ message: String, until condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while !condition(), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(40))
            }
            try require(condition(), message)
        }

        let screen = NSScreen.main!
        let frame = screen.visibleFrame
        let rect = Self.smokeSelection(on: screen)
        let fixture = Process()
        let input = Pipe()
        fixture.executableURL = output.appendingPathComponent("Fixture.app/Contents/MacOS/Mactools")
        fixture.arguments = ["--fixture", output.path]
        fixture.standardInput = input
        try fixture.run()
        defer {
            try? input.fileHandleForWriting.close()
            if fixture.isRunning { fixture.terminate() }
        }
        try await wait("Fixture not ready") {
            FileManager.default.fileExists(atPath: output.appendingPathComponent("ready").path)
        }
        var report = ""
        for capture in 0..<3 {
            try input.fileHandleForWriting.write(contentsOf: Data("0\n".utf8))
            try await wait("Fixture did not reset its scroll position") {
                (try? String(contentsOf: output.appendingPathComponent("offset.txt"), encoding: .utf8)) == "0"
            }
            startCaptureTool()
            try require(selectionWindow != nil, "Selection window not open")
            finishSelectionWindow()
            try require(escapeLocalMonitor == nil, "Selection did not release its Escape monitor")
            showScrollingPanel(screen: screen, rect: rect)
            guard let panel = scrollingPanel, let overlay = captureOverlayWindow else {
                throw SmokeFailure(description: "Scrolling windows not created")
            }
            try require(escapeLocalMonitor != nil && escapeGlobalMonitor != nil, "Escape monitors not installed after handoff")
            try require(panel.isVisible && !panel.hidesOnDeactivate, "Panel hidden when target has focus")
            try require(frame.contains(panel.frame) && !panel.frame.intersects(rect), "Panel has incorrect placement: \(panel.frame)")

            if capture > 0 {
                startScrollingCapture(screen: screen, rect: rect)
                try await wait("No first preview strip") { self.scrollingSession.strips.count == 1 }
                let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
                let order = windows.compactMap { $0[kCGWindowNumber as String] as? Int }
                try require((order.firstIndex(of: panel.windowNumber) ?? .max) < (order.firstIndex(of: overlay.windowNumber) ?? .min),
                            "Preview missing from WindowServer or behind overlay")
                guard let view = panel.contentView else { throw SmokeFailure(description: "No preview view") }
                view.layoutSubtreeIfNeeded()
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw SmokeFailure(description: "Cannot read rendered preview")
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: output.appendingPathComponent("preview-\(capture).png")
                )
                let x = bitmap.pixelsWide / 2
                let hasPage = stride(from: 30, to: min(230, bitmap.pixelsHigh), by: 4).contains { y in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    return min(color.redComponent, color.greenComponent, color.blueComponent) > 0.93
                }
                try require(hasPage, "Fixture page not visibly rendered in preview")
                if let seed = scrollingSession.strips.first?.image {
                    let pixels = NSBitmapImageRep(cgImage: seed)
                    let edge = pixels.colorAt(x: 0, y: pixels.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
                    try require(
                        edge.map { min($0.redComponent, $0.greenComponent, $0.blueComponent) > 0.95 } ?? false,
                        "The blue selection border leaked into the captured frame"
                    )
                    try NSBitmapImageRep(cgImage: seed).representation(using: .png, properties: [:])?.write(
                        to: output.appendingPathComponent("frame-before.png")
                    )
                }
                try input.fileHandleForWriting.write(contentsOf: Data("72\n".utf8))
                do {
                    try await wait("Preview height did not grow") { self.scrollingSession.strips.count == 2 }
                } catch {
                    let after = try await screenshotService.captureArea(on: screen, rect: rect)
                    var proposed = CGRect(origin: .zero, size: after.size)
                    if let image = after.cgImage(forProposedRect: &proposed, context: nil, hints: nil) {
                        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(
                            to: output.appendingPathComponent("frame-after.png")
                        )
                    }
                    throw SmokeFailure(description: "\(error); \(String(describing: scrollingSession.errorMessage))")
                }
                try require(scrollingSession.strips[1].image.height == Int(72 * screen.backingScaleFactor),
                            "Preview did not add exactly the newly exposed rows")
                try require(panel.frame == NSRect(origin: panel.frame.origin, size: CGSize(width: 260, height: 360)),
                            "The preview resized itself after a new frame")
            }
            guard let escape = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
                keyCode: UInt16(kVK_Escape)
            ) else { throw SmokeFailure(description: "Cannot construct app-local Escape event") }
            NSApp.postEvent(escape, atStart: true)
            try await wait("Escape did not close panel and overlay") {
                self.scrollingPanel == nil && self.captureOverlayWindow == nil && !panel.isVisible && !overlay.isVisible
            }
            try require(!scrollingSession.isRunning && escapeLocalMonitor == nil, "Escape did not reset capture state")
            await scrollingTask?.value
            report += "PASS \(capture): preview stays on screen and above overlay; Esc closes preview and selection\(capture > 0 ? "; real first frame rendered and added exactly 72pt" : "")\n"
        }
        return report
    }
}

private final class ScrollingPanelSmokeDocument: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        dirtyRect.fill()
        for index in 0..<60 {
            let y = CGFloat(index * 20)
            let text = String(format: "Line %02d | %08X | Scrolling preview", index, index &* 2_654_435_761)
            (text as NSString).draw(at: CGPoint(x: 12, y: y + 2), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.black
            ])
        }
    }
}
