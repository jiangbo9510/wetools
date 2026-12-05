// Composed with the capture services by test_capture_requests.sh.
@main
private struct CaptureRequestTests {
    @MainActor static func main() async throws {
        struct Failure: Error { let message: String }
        func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw Failure(message: message) }
        }
        let start = ContinuousClock.now
        do {
            _ = try await ScreenCaptureRequest<Int>().run(timeout: .milliseconds(20)) {
                try? await Task.sleep(for: .milliseconds(150))
                return 1
            }
            throw Failure(message: "Timeout unexpectedly returned a result")
        } catch ScreenCaptureScreenshotError.captureTimedOut {}
        try require(start.duration(to: .now) < .milliseconds(100), "Timeout waited for the unresponsive operation")
        let cancellation = Task { @MainActor in
            try await ScreenCaptureRequest<Int>().run {
                try? await Task.sleep(for: .milliseconds(150))
                return 2
            }
        }
        try await Task.sleep(for: .milliseconds(5))
        cancellation.cancel()
        do { _ = try await cancellation.value; throw Failure(message: "Cancellation returned a result") }
        catch is CancellationError {}
        for _ in 0..<20 {
            let value = try await ScreenCaptureRequest<Int>().run(timeout: .milliseconds(20)) { 42 }
            try require(value == 42, "A completed request was overwritten")
        }
        try await Task.sleep(for: .milliseconds(180))
        print("PASS: timeout, cancellation, 20 completed requests, late replies do not resume twice")

        let context = CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        let oldFrame = context.makeImage()!
        context.setFillColor(CGColor(gray: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        let latestFrame = context.makeImage()!
        let controller = SnapzyScrollingCaptureController(screenshotService: ScreenCaptureScreenshotService())
        var latencies: [Double] = []
        for _ in 0..<10 {
            let source = BufferedCaptureSource()
            source.send(oldFrame)
            source.send(latestFrame)
            var first: CGImage?
            try require(first == nil, "Preview appeared before Start")
            let start = ContinuousClock.now
            try await controller.start(stream: source) { update in
                if case .strip(let image, _) = update { first = image }
            }
            let deadline = ContinuousClock.now + .seconds(1)
            while first == nil && ContinuousClock.now < deadline { await Task.yield() }
            try require(first === latestFrame, "Prepared stream did not start with its newest frame")
            let elapsed = start.duration(to: .now).components
            latencies.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
            await controller.cancel()
            try require(source.isStopped, "Cancel leaked a prepared stream")
        }
        print("PASS: 10 prepared streams publish only after Start, use the newest buffered frame, and stop on cancel")
        print("Prepared first-strip milliseconds (synthetic buffered source, not live capture): \(latencies)")
    }
}

@MainActor
private final class BufferedCaptureSource: ScreenCaptureFrameSource {
    let frames: AsyncThrowingStream<ScreenCaptureRegionStream.Snapshot, Error>
    private let continuation: AsyncThrowingStream<ScreenCaptureRegionStream.Snapshot, Error>.Continuation
    private(set) var isStopped = false
    private var sequence = 0

    init() {
        (frames, continuation) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }
    func send(_ image: CGImage) {
        sequence += 1
        continuation.yield(.init(image: image, sequence: sequence))
    }
    func stop() async { isStopped = true; continuation.finish() }
}
