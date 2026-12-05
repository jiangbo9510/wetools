// Composed with ScreenshotManager by benchmark_interactions.sh.
@main
@MainActor
private final class CapturePresentationBenchmarks: NSObject, NSApplicationDelegate {
    private var fixtureWindow: NSWindow?
    private var fixtureProcess: Process?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = CapturePresentationBenchmarks()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let output = URL(fileURLWithPath: CommandLine.arguments.last!, isDirectory: true)
        if CommandLine.arguments.contains("--fixture") {
            let window = NSWindow(contentRect: Self.region.insetBy(dx: -12, dy: -12),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.backgroundColor = NSColor(srgbRed: 0.1, green: 0.7, blue: 0.4, alpha: 1)
            window.level = .floating
            window.orderFrontRegardless()
            fixtureWindow = window
            FileManager.default.createFile(atPath: output.appendingPathComponent("ready").path, contents: nil)
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(25))
            let data = try! JSONSerialization.data(withJSONObject: ["failure": "Capture API watchdog expired after 25 seconds"])
            try? data.write(to: output.appendingPathComponent("results.json"), options: .atomic)
            self?.stopFixture()
            exit(EXIT_FAILURE)
        }
        Task {
            do {
                let fixture = Process()
                guard CGPreflightScreenCaptureAccess() else {
                    throw NSError(domain: "Mactools.CaptureBenchmark.ScreenPermission", code: 1)
                }
                fixture.executableURL = output.appendingPathComponent("Fixture.app/Contents/MacOS/Mactools")
                fixture.arguments = ["--fixture", output.path]
                try fixture.run()
                fixtureProcess = fixture
                try await Self.wait("Fixture readiness") { FileManager.default.fileExists(atPath: output.appendingPathComponent("ready").path) }
                let manager = ScreenshotManager(
                    settings: AppSettings(store: JSONFileStore(fileName: "settings.json")),
                    localization: LocalizationManager(initialLanguage: .english), providerStore: LLMProviderStore()
                )
                let report = try await manager.benchmarkPresentation(screen: NSScreen.main!, rect: Self.region)
                let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: output.appendingPathComponent("results.json"), options: .atomic)
                stopFixture()
                exit(EXIT_SUCCESS)
            } catch {
                let data = try! JSONSerialization.data(withJSONObject: ["failure": String(describing: error)])
                try? data.write(to: output.appendingPathComponent("results.json"), options: .atomic)
                stopFixture()
                exit(EXIT_FAILURE)
            }
        }
    }

    private func stopFixture() {
        if let fixtureProcess, fixtureProcess.isRunning {
            fixtureProcess.terminate()
            fixtureProcess.waitUntilExit()
        }
    }

    static var region: CGRect {
        let frame = NSScreen.main!.visibleFrame
        return CGRect(x: floor(frame.midX - 240), y: floor(frame.midY - 150), width: 480, height: 300)
    }

    static func wait(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        if !condition() { throw NSError(domain: "Mactools.CaptureBenchmark.\(label)", code: 1) }
    }
}

private extension ScreenshotManager {
    func benchmarkPresentation(screen: NSScreen, rect: CGRect) async throws -> [String: Any] {
        var results: [String: [Double]] = [:]
        func record(_ key: String, since start: Double) {
            results[key, default: []].append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        }
        func registered(_ window: NSWindow) -> Bool {
            let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            return windows.contains { ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }
        }
        for _ in 0..<8 {
            let prepare = ProcessInfo.processInfo.systemUptime
            let selection = ScreenshotSelectionWindow(screen: screen, localization: localization) { _, _, _, _ in }
            showSelectionWindow(selection)
            #if PREPARED_CAPTURE
            _ = try await selectionCaptureTask?.value
            #else
            try await Task.sleep(for: .milliseconds(300))
            #endif
            record("selectionPreparationMS", since: prepare)
            #if PREPARED_CAPTURE
            let radius = (selection.contentView as? ScreenshotSelectionView)?.cornerRadius(for: rect)
            let prepared = finishSelectionWindow(preservingCapture: true)
            #else
            finishSelectionWindow()
            #endif
            let start = ProcessInfo.processInfo.systemUptime
            #if PREPARED_CAPTURE
            captureArea(on: screen, rect: rect, preparedCapture: prepared, selectedCornerRadius: radius)
            #else
            let capture = try await screenshotService.captureAreaWithBackground(on: screen, rect: rect)
            openPreview(image: capture.0, screenImage: capture.1, sourceRect: rect)
            #endif
            try await CapturePresentationBenchmarks.wait("Screenshot visible") { self.previewWindowController?.window?.isVisible == true }
            record("screenshotAppKitVisibleMS", since: start)
            let window = previewWindowController!.window!
            try await CapturePresentationBenchmarks.wait("WindowServer registration") { registered(window) }
            record("screenshotWindowServerMS", since: start)
            let view = (window.contentView as? NSHostingView<ScreenshotPreviewView>)?.rootView
                ?? (window.contentViewController as? NSHostingController<ScreenshotPreviewView>)?.rootView
            guard let image = view?.image.cgImageForStitching,
                  image.width == Int(rect.width * screen.backingScaleFactor),
                  image.height == Int(rect.height * screen.backingScaleFactor) else {
                throw NSError(domain: "Mactools.CaptureBenchmark.RetinaDimensions", code: 2)
            }
            let sample = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let center = image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1))!
            sample.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let bytes = sample.data!.assumingMemoryBound(to: UInt8.self)
            guard bytes[1] > 140 && bytes[1] > bytes[0] * 2 && bytes[3] == 255 else {
                throw NSError(domain: "Mactools.CaptureBenchmark.OverlayWasCaptured", code: 3)
            }
            previewWindowController?.close()
            previewWindowController = nil
            try await Task.sleep(for: .milliseconds(40))
        }
        for _ in 0..<8 {
            showScrollingPanel(screen: screen, rect: rect)
            #if PREPARED_CAPTURE
            _ = try await preparedScrollingStream?.value
            #endif
            try await Task.sleep(for: .milliseconds(300))
            guard scrollingSession.strips.isEmpty else {
                throw NSError(domain: "Mactools.CaptureBenchmark.PreviewBeforeStart", code: 4)
            }
            let start = ProcessInfo.processInfo.systemUptime
            startScrollingCapture(screen: screen, rect: rect)
            try await CapturePresentationBenchmarks.wait("Scrolling first strip") { !self.scrollingSession.strips.isEmpty || self.scrollingSession.isFailed }
            guard !scrollingSession.isFailed else {
                throw NSError(domain: scrollingSession.errorMessage ?? "Scrolling capture failed", code: 5)
            }
            record("scrollingFirstStripMS", since: start)
            scrollingPanel?.contentView?.layoutSubtreeIfNeeded()
            record("scrollingPreviewLayoutMS", since: start)
            cancelScrollingCapture()
            await scrollingTask?.value
        }
        return results.mapValues { values in
            let sorted = values.sorted()
            return ["median": sorted[sorted.count / 2], "p95": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))],
                    "samples": Double(sorted.count)]
        }
    }
}
