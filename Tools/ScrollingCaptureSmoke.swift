import AppKit

// Compile with ScreenCaptureScreenshotService and the two scrolling capture services.
// Run as a signed app with macOS Screen Recording permission. The sole argument is a fresh output directory.
@main
@MainActor
private final class ScrollingCaptureSmoke: NSObject, NSApplicationDelegate {
    private let service = ScreenCaptureScreenshotService()
    private var fixtureWindow: NSWindow?
    private var worker: Task<Void, Never>?
    private let output = URL(fileURLWithPath: CommandLine.arguments.last!, isDirectory: true)
    private let viewport = CGSize(width: 440, height: 240)

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = ScrollingCaptureSmoke()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--fixture") {
            showFixture()
        } else {
            worker = Task { [self] in
                do {
                    let report = try await run()
                    try report.write(to: output.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
                    exit(EXIT_SUCCESS)
                } catch {
                    try? "FAIL: \(error)\n".write(
                        to: output.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8
                    )
                    exit(EXIT_FAILURE)
                }
            }
        }
    }

    private var selection: CGRect {
        let frame = NSScreen.main!.visibleFrame
        return CGRect(
            origin: CGPoint(x: floor(frame.midX - viewport.width / 2), y: floor(frame.midY - viewport.height / 2)),
            size: viewport
        )
    }

    private func showFixture() {
        let window = NSWindow(contentRect: selection, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .floating
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: viewport))
        scroll.documentView = TestDocument(frame: CGRect(x: 0, y: 0, width: viewport.width, height: 1_200))
        window.contentView = scroll
        window.orderFrontRegardless()
        fixtureWindow = window
        FileManager.default.createFile(atPath: output.appendingPathComponent("ready").path, contents: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine(), let offset = Double(line) {
                DispatchQueue.main.async {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: offset))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
            DispatchQueue.main.async { NSApplication.shared.terminate(nil) }
        }
    }

    private func run() async throws -> String {
        try require(CGPreflightScreenCaptureAccess(), "Screen Recording permission not available to this test app")
        guard let screen = NSScreen.main, let executable = Bundle.main.executableURL else {
            throw Failure(message: "No active display or app executable.")
        }
        let rect = selection
        let scale = Int(screen.backingScaleFactor)
        let fixture = Process()
        let pipe = Pipe()
        fixture.executableURL = executable
        fixture.arguments = ["--fixture", output.path]
        fixture.standardInput = pipe
        try fixture.run()
        defer {
            try? pipe.fileHandleForWriting.close()
            if fixture.isRunning { fixture.terminate() }
        }
        try await wait("fixture window did not start") {
            FileManager.default.fileExists(atPath: output.appendingPathComponent("ready").path)
        }
        func scroll(_ y: Int, settle: Int = 90) async throws {
            try pipe.fileHandleForWriting.write(contentsOf: Data("\(y)\n".utf8))
            try await Task.sleep(for: .milliseconds(settle))
        }
        func reference(at y: Int) async throws -> CGImage {
            try await scroll(y, settle: 140)
            let stream = try await service.startAreaStream(on: screen, rect: rect)
            let watchdog = Task {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { await stream.stop() }
            }
            defer { watchdog.cancel() }
            var frames = stream.frames.makeAsyncIterator()
            let frame = try await frames.next()
            await stream.stop()
            guard let frame else { throw Failure(message: "Reference frame not delivered.") }
            return frame.image
        }

        let refTop = try await reference(at: 0)
        let refMiddle = try await reference(at: 128)
        let refBottom = try await reference(at: 258)
        try require(pixels(refTop) != pixels(refMiddle), "Fixture did not scroll in captured frames")
        let controller = SnapzyScrollingCaptureController(screenshotService: service)
        var report = ""
        for run in 1...5 {
            try await scroll(0, settle: 120)
            let state = Updates()
            try await controller.start(screen: screen, rect: rect) { state.record($0) }
            try await wait("run \(run): no initial capture; \(state)") { state.added.count == 1 }
            try require(state.added == [240 * scale], "run \(run): unexpected initial size; \(state)")

            for y in [2, 6, 14, 28, 42] {
                try await scroll(y, settle: 70 + run * 5)
                try await wait("run \(run): slow step \(y) failed; \(state)") {
                    state.height == (240 + y) * scale
                }
            }
            try await scroll(207)
            try await wait("run \(run): fast overlapping step failed; \(state)") { state.height == 447 * scale }

            let previewCount = state.added.count
            try await scroll(80, settle: 160)
            try await scroll(207, settle: 160)
            try require(state.added.count == previewCount && !state.paused, "run \(run): reverse changed preview; \(state)")

            try await scroll(610)
            try await wait("run \(run): disjoint jump did not warn; \(state)") { state.paused }
            try require(state.added.count == previewCount, "run \(run): disjoint jump modified preview; \(state)")
            try await scroll(215)
            try await wait("run \(run): failed to resume from last verified area; \(state)") {
                !state.paused && state.height == 455 * scale
            }
            try await scroll(258)
            try await wait("run \(run): final step not stitched; \(state)") { state.height == 498 * scale }

            guard let image = await controller.stop() else { throw Failure(message: "run \(run): no output") }
            try require(image.height == 498 * scale && image.width == refTop.width, "run \(run): wrong dimensions")
            let outputPixels = pixels(image)
            for y in 0..<image.height {
                let rowCode = (0..<12).reduce(0) { code, bit in
                    let x = (TestDocument.markerX + bit * 2) * scale
                    return code | (outputPixels[(y * image.width + x) * 4] < 128 ? 1 << bit : 0)
                }
                try require(rowCode == y, "run \(run): missing or repeated row at \(y) (actual document row \(rowCode))")
            }
            for (y, reference) in [(0, refTop), (128, refMiddle), (258, refBottom)] {
                guard let part = image.cropping(to: CGRect(
                    x: 0, y: y * scale, width: image.width, height: reference.height
                )) else { throw Failure(message: "run \(run): could not crop at \(y)") }
                let actualPixels = pixels(part)
                let expectedPixels = pixels(reference)
                let rowByteCount = image.width * 4
                // AppKit text antialiasing can vary on repaint; the encoded row
                // IDs above are required to be exact, independently of glyph AA.
                let worstRowMAE = zip(actualPixels, expectedPixels).enumerated().reduce(into: (sum: 0, max: 0)) {
                    totals, sample in
                    totals.sum += abs(Int(sample.element.0) - Int(sample.element.1))
                    if sample.offset % rowByteCount == rowByteCount - 1 {
                        totals.max = max(totals.max, totals.sum)
                        totals.sum = 0
                    }
                }.max
                try require(
                    Double(worstRowMAE) / Double(rowByteCount) < 1.0,
                    "run \(run): output differed from screen at \(y): \(difference(actualPixels, expectedPixels, width: image.width))"
                )
            }
            report += "PASS \(run): slow, fast (31% overlap), reverse without preview growth, disjoint rejection and resume; all \(image.height) physical row IDs exact, all rows match screen reference\n"
        }
        return report
    }

    private func wait(_ message: @autoclosure () -> String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(condition(), message())
    }

    private func require(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) throws {
        if !condition() { throw Failure(message: message()) }
    }

    private func pixels(_ image: CGImage) -> Data {
        let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: context.data!, count: image.width * image.height * 4)
    }

    private func difference(_ actual: Data, _ expected: Data, width: Int) -> String {
        var count = 0
        var maxError = 0
        var start = Int.max
        var end = 0
        var total = 0
        var samples: [String] = []
        for i in actual.indices where actual[i] != expected[i] {
            let error = abs(Int(actual[i]) - Int(expected[i]))
            maxError = max(maxError, error)
            total += error
            count += 1
            let row = i / (width * 4)
            start = min(start, row)
            end = max(end, row)
            if samples.count < 6 { samples.append("\(i / 4 % width),\(row):\(actual[i])!=\(expected[i])") }
        }
        return "\(count) differing channels, rows \(start)...\(end), max error \(maxError), MAE \(Double(total) / Double(actual.count)); \(samples)"
    }

    private struct Failure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    private final class Updates: CustomStringConvertible {
        var added: [Int] = []
        var paused = false
        var error: Error?
        var height: Int { added.reduce(0, +) }
        var description: String { "strip heights=\(added), paused=\(paused), error=\(String(describing: error))" }

        func record(_ update: SnapzyScrollingCaptureController.Update) {
            switch update {
            case .strip(let image, _): added.append(image.height); paused = false
            case .alignmentPaused: paused = true
            case .alignmentResumed: paused = false
            case .heightLimit: break
            case .failed(let error): self.error = error
            }
        }
    }
}

private final class TestDocument: NSView {
    static let markerX = 408
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        dirtyRect.fill()
        for index in 0..<60 {
            let y = CGFloat(index * 20)
            guard dirtyRect.intersects(CGRect(x: 0, y: y, width: bounds.width, height: 20)) else { continue }
            NSColor(
                srgbRed: CGFloat((index * 13) % 63) / 63, green: CGFloat((index * 17) % 71) / 71,
                blue: CGFloat((index * 19) % 73) / 73, alpha: 1
            ).setFill()
            CGRect(x: 12, y: y + 3, width: 10 + CGFloat((index * 37) % 131), height: 4).fill()
            let text = String(format: "Line %02d  |  %08X  |  The quick brown fox", index, index &* 2_654_435_761)
            (text as NSString).draw(at: CGPoint(x: 12, y: y + 7), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.black
            ])
        }
        let scale = window?.backingScaleFactor ?? 1
        if dirtyRect.maxX >= CGFloat(Self.markerX) {
            NSGraphicsContext.current?.cgContext.setShouldAntialias(false)
            NSColor.black.setFill()
            for row in Int(floor(dirtyRect.minY * scale))..<Int(ceil(dirtyRect.maxY * scale)) {
                for bit in 0..<12 where row & (1 << bit) != 0 {
                    CGRect(
                        x: CGFloat(Self.markerX + bit * 2), y: CGFloat(row) / scale,
                        width: 1, height: 1 / scale
                    ).fill()
                }
            }
        }
    }
}
