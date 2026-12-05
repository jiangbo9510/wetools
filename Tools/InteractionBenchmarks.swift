// Composed with the relevant app files by benchmark_interactions.sh.
@main
@MainActor
private final class InteractionBenchmarkApp: NSObject, NSApplicationDelegate {
    private var runner: Task<Void, Never>?

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let delegate = InteractionBenchmarkApp()
        NSApp.delegate = delegate
        NSApp.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        runner = Task {
            let output = URL(fileURLWithPath: CommandLine.arguments.last!)
            var report: [String: [Double]] = [:]
            func measure(_ name: String, _ body: () -> Void) {
                let start = ProcessInfo.processInfo.systemUptime
                autoreleasepool(invoking: body)
                report[name, default: []].append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            }
            let screen = NSScreen.main!
            let driver = AppDelegate()
            driver.seedBenchmarkItems((0..<1_000).map { index in
                ClipboardItem(
                    id: UUID(), kind: .text, preview: "Clipboard entry \(index)", text: "Text \(index)",
                    imagePath: nil, filePath: nil, fileType: nil, contentHash: String(index), createdAt: .now
                )
            })
            for _ in 0..<12 {
                measure("screenshot.prepare.ms") {
                    let window = ScreenshotSelectionWindow(
                        screen: screen, localization: driver.benchmarkLocalization, showsModeSelector: true
                    ) { _, _, _, _ in }
                    window.contentView?.layoutSubtreeIfNeeded()
                    window.close()
                }
            }
            for _ in 0..<8 {
                measure("clipboard.prepare.ms") {
                    let panel = driver.benchmarkPanel()
                    panel.contentView?.layoutSubtreeIfNeeded()
                    panel.close()
                }
            }
            let panel = driver.benchmarkPanel()
            panel.contentView?.layoutSubtreeIfNeeded()
            for _ in 0..<120 {
                let start = ProcessInfo.processInfo.systemUptime
                if let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: true, keyCode: UInt16(kVK_DownArrow)
                ) {
                    panel.sendEvent(event)
                }
                await Task.yield()
                panel.contentView?.layoutSubtreeIfNeeded()
                report["clipboard.navigate.ms", default: []].append(
                    (ProcessInfo.processInfo.systemUptime - start) * 1_000
                )
            }
            panel.close()
            for index in 0..<8 {
                measure("watermark.preview.ms") {
                    let host = NSHostingView(rootView: WatermarkPatternView(
                        text: "Mactools \(index)", color: .red.opacity(0.35)
                    ).frame(width: 1_280, height: 720))
                    host.frame = CGRect(x: 0, y: 0, width: 1_280, height: 720)
                    host.layoutSubtreeIfNeeded()
                    if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                    }
                }
                measure("watermark.options.ms") {
                    #if LEGACY_WATERMARK
                    let host = NSHostingView(rootView: WatermarkEditorPanelView(
                        localization: driver.benchmarkLocalization, text: .constant("Mactools"),
                        opacity: .constant(0.35), onCommit: {}, onCancel: {}
                    ))
                    host.layoutSubtreeIfNeeded()
                    _ = host.fittingSize
                    #else
                    let editor = WatermarkEditorController(localization: driver.benchmarkLocalization)
                    _ = editor.panel.contentView?.fittingSize
                    editor.dismiss()
                    #endif
                }
            }
            let summary = report.mapValues { values -> [String: Double] in
                let sorted = values.sorted()
                return [
                    "median": sorted[sorted.count / 2],
                    "p95": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))],
                    "samples": Double(values.count)
                ]
            }
            do {
                let data = try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: output.appendingPathComponent("results.json"), options: .atomic)
                exit(EXIT_SUCCESS)
            } catch { exit(EXIT_FAILURE) }
        }
    }
}

fileprivate extension AppDelegate {
    var benchmarkLocalization: LocalizationManager { localization }
    func benchmarkPanel() -> ClipboardHistoryPanel { makeClipboardHistoryPanel() }
    func seedBenchmarkItems(_ items: [ClipboardItem]) { clipboardManager.seedBenchmarkItems(items) }
}

fileprivate extension ClipboardManager {
    func seedBenchmarkItems(_ entries: [ClipboardItem]) { items = entries }
}
