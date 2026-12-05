import AppKit
import CoreImage
import CoreMedia
import ScreenCaptureKit

enum ScreenCaptureScreenshotError: LocalizedError {
    case unsupportedOS
    case displayNotFound
    case emptyCaptureRect
    case captureTimedOut
    case windowExclusionUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "ScreenCaptureKit screenshots require macOS 14.0 or later."
        case .displayNotFound:
            return "Unable to find the display to capture."
        case .emptyCaptureRect:
            return "The selected screenshot area is empty."
        case .captureTimedOut:
            return "ScreenCaptureKit did not deliver a frame in time."
        case .windowExclusionUnavailable:
            return "Unable to exclude the screenshot controls from capture. Please try again."
        }
    }
}

@MainActor
struct ScreenCaptureSnapshot {
    let background: NSImage
    let displayFrame: CGRect
    let displayID: CGDirectDisplayID?
    private let image: CGImage

    init(background: NSImage, screen: NSScreen) throws {
        var bounds = CGRect(origin: .zero, size: background.size)
        guard let image = background.cgImage(forProposedRect: &bounds, context: nil, hints: nil) else {
            throw ScreenCaptureScreenshotError.emptyCaptureRect
        }
        self.background = background
        self.image = image
        displayFrame = screen.frame
        displayID = screen.displayID
    }

    func matches(_ screen: NSScreen) -> Bool {
        displayID == screen.displayID && displayFrame == screen.frame
            && image.width == Int(screen.frame.width * screen.backingScaleFactor)
            && image.height == Int(screen.frame.height * screen.backingScaleFactor)
    }

    func selection(_ rect: CGRect) throws -> NSImage {
        guard let crop = ScreenCaptureScreenshotService.pixelCrop(
            selection: rect, display: displayFrame,
            pixelSize: CGSize(width: image.width, height: image.height)
        ), let selected = image.cropping(to: crop) else {
            throw ScreenCaptureScreenshotError.emptyCaptureRect
        }
        return NSImage(cgImage: selected, size: rect.intersection(displayFrame).size)
    }
}

@MainActor
final class ScreenCaptureScreenshotService {
    func captureSnapshot(on screen: NSScreen) async throws -> ScreenCaptureSnapshot {
        try await ScreenCaptureSnapshot(background: captureFullScreen(on: screen), screen: screen)
    }

    func captureFullScreen(on screen: NSScreen) async throws -> NSImage {
        return try await captureUsingScreenCaptureKit(screen: screen, rect: screen.frame)
    }

    func captureArea(on screen: NSScreen, rect: NSRect) async throws -> NSImage {
        guard rect.width > 0, rect.height > 0 else {
            throw ScreenCaptureScreenshotError.emptyCaptureRect
        }

        return try await captureUsingScreenCaptureKit(screen: screen, rect: rect)
    }

    func captureAreaWithBackground(on screen: NSScreen, rect: NSRect) async throws -> (NSImage, NSImage) {
        let snapshot = try await captureSnapshot(on: screen)
        return (try snapshot.selection(rect), snapshot.background)
    }

    nonisolated static func pixelCrop(selection: CGRect, display: CGRect, pixelSize: CGSize) -> CGRect? {
        let rect = selection.intersection(display)
        guard !rect.isEmpty, pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let scaleX = pixelSize.width / display.width
        let scaleY = pixelSize.height / display.height
        return CGRect(
            x: (rect.minX - display.minX) * scaleX,
            y: (display.maxY - rect.maxY) * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        ).integral.intersection(CGRect(origin: .zero, size: pixelSize))
    }

    func startAreaStream(on screen: NSScreen, rect: NSRect) async throws -> ScreenCaptureRegionStream {
        try await ScreenCaptureRequest<ScreenCaptureRegionStream>().run { [self] in
            let components = try await captureComponents(screen: screen, rect: rect, queueDepth: 3)
            components.configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            let receiver = ScreenCaptureRegionStream(filter: components.filter, configuration: components.configuration)
            do {
                try await receiver.start()
                try Task.checkCancellation()
                return receiver
            } catch {
                await receiver.stop()
                throw error
            }
        }
    }

    private func captureUsingScreenCaptureKit(screen: NSScreen, rect: NSRect) async throws -> NSImage {
        try await ScreenCaptureRequest<NSImage>().run { [self] in
            try await captureImage(screen: screen, rect: rect)
        }
    }

    private func captureImage(screen: NSScreen, rect: NSRect) async throws -> NSImage {
        let components = try await captureComponents(screen: screen, rect: rect, queueDepth: 1)
        let configuration = components.configuration

        let cgImage: CGImage
        if #available(macOS 14.0, *) {
            configuration.captureResolution = .best
            cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: components.filter,
                configuration: configuration
            )
        } else {
            cgImage = try await SCStreamSingleFrameCapture.capture(
                filter: components.filter,
                configuration: configuration
            )
        }
        return NSImage(cgImage: cgImage, size: components.captureRect.size)
    }

    private func captureComponents(
        screen: NSScreen,
        rect: NSRect,
        queueDepth: Int
    ) async throws -> (filter: SCContentFilter, configuration: SCStreamConfiguration, captureRect: NSRect) {
        guard let displayID = screen.displayID else {
            throw ScreenCaptureScreenshotError.displayNotFound
        }

        // Whole-application exclusion also covers controls ordered after this
        // snapshot. Only the per-window fallback needs to wait for every ID.
        let ownWindowIDs = Set(NSApp.windows.filter {
            $0.isVisible && $0.windowNumber > 0 && $0.frame.intersects(rect)
        }.map { CGWindowID($0.windowNumber) })
        let deadline = ContinuousClock.now + .milliseconds(800)
        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let currentPID = ProcessInfo.processInfo.processIdentifier
        var currentApplication = content.applications.first { $0.processID == currentPID }
        while currentApplication == nil && !ownWindowIDs.isSubset(of: Set(content.windows.map(\.windowID))) {
            guard ContinuousClock.now < deadline else {
                throw ScreenCaptureScreenshotError.windowExclusionUnavailable
            }
            try await Task.sleep(for: .milliseconds(25))
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            currentApplication = content.applications.first { $0.processID == currentPID }
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureScreenshotError.displayNotFound
        }

        let scale = screen.backingScaleFactor
        let captureRect = rect.intersection(screen.frame)
        guard captureRect.width > 0, captureRect.height > 0 else {
            throw ScreenCaptureScreenshotError.emptyCaptureRect
        }

        let filter: SCContentFilter
        if let currentApplication {
            filter = SCContentFilter(display: display, excludingApplications: [currentApplication], exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display, excludingWindows: content.windows.filter {
                $0.owningApplication?.processID == currentPID || ownWindowIDs.contains($0.windowID)
            })
        }
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = NSRect(
            x: captureRect.minX - screen.frame.minX,
            y: screen.frame.maxY - captureRect.maxY,
            width: captureRect.width,
            height: captureRect.height
        )
        configuration.width = Int(captureRect.width * scale)
        configuration.height = Int(captureRect.height * scale)
        configuration.showsCursor = false
        configuration.queueDepth = queueDepth
        configuration.scalesToFit = false
        return (filter, configuration, captureRect)
    }
}

// Some system capture calls do not return promptly, including after cancellation.
// Bound the UI wait without a task group that would wait for that call to exit.
@MainActor
private final class ScreenCaptureRequest<Value> {
    private var continuation: CheckedContinuation<Value, Error>?
    private var operationTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    func run(timeout: Duration = .seconds(3), operation: @escaping @MainActor () async throws -> Value) async throws -> Value {
        defer { operationTask?.cancel(); timeoutTask?.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                guard !Task.isCancelled else { finish(.failure(CancellationError())); return }
                operationTask = Task { @MainActor [weak self] in
                    let result: Result<Value, Error>
                    do { result = .success(try await operation()) }
                    catch { result = .failure(error) }
                    self?.finish(result)
                }
                timeoutTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.finish(.failure(ScreenCaptureScreenshotError.captureTimedOut))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<Value, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        operationTask?.cancel()
        timeoutTask?.cancel()
        operationTask = nil
        timeoutTask = nil
        continuation.resume(with: result)
    }
}

@MainActor
protocol ScreenCaptureFrameSource: AnyObject {
    var frames: AsyncThrowingStream<ScreenCaptureRegionStream.Snapshot, Error> { get }
    func stop() async
}

final class ScreenCaptureRegionStream: NSObject, ScreenCaptureFrameSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Snapshot: @unchecked Sendable {
        let image: CGImage
        let sequence: Int
    }

    let frames: AsyncThrowingStream<Snapshot, Error>
    private let continuation: AsyncThrowingStream<Snapshot, Error>.Continuation
    private let filter: SCContentFilter
    private let configuration: SCStreamConfiguration
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let sampleQueue = DispatchQueue(label: "Mactools.ScrollingCapture.Stream", qos: .userInitiated)
    private var sequence = 0
    private var stream: SCStream?

    init(filter: SCContentFilter, configuration: SCStreamConfiguration) {
        let (frames, continuation) = AsyncThrowingStream<Snapshot, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        self.frames = frames
        self.continuation = continuation
        self.filter = filter
        self.configuration = configuration
    }

    @MainActor func start() async throws {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        self.stream = stream
        try await stream.startCapture()
    }

    @MainActor func stop() async {
        defer { continuation.finish() }
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              isCompleteFrame(sampleBuffer),
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = context.createCGImage(image, from: image.extent) else { return }

        sequence += 1
        continuation.yield(Snapshot(image: cgImage, sequence: sequence))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        continuation.finish(throwing: error)
    }

    private func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[SCStreamFrameInfo: Any]],
        let statusRawValue = attachments.first?[.status] as? Int,
        let status = SCFrameStatus(rawValue: statusRawValue) else {
            return true
        }
        return status == .complete
    }
}

private final class SCStreamSingleFrameCapture: NSObject, SCStreamOutput {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var continuation: CheckedContinuation<CGImage, Error>?
    private var stream: SCStream?

    static func capture(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        let receiver = SCStreamSingleFrameCapture()
        return try await receiver.capture(filter: filter, configuration: configuration)
    }

    private func capture(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        self.stream = stream
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "Mactools.SingleFrameCapture"))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                Task {
                    do {
                        try await stream.startCapture()
                    } catch {
                        self.finish(.failure(error))
                    }
                }
            }
        } onCancel: {
            Task { try? await stream.stopCapture() }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = context.createCGImage(image, from: image.extent) else {
            finish(.failure(ScreenCaptureScreenshotError.emptyCaptureRect))
            return
        }
        finish(.success(cgImage))
    }

    private func finish(_ result: Result<CGImage, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
        if let stream {
            Task { try? await stream.stopCapture() }
        }
        self.stream = nil
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
