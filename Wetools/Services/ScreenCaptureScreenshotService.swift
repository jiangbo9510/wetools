import AppKit
import CoreImage
import CoreMedia
import ScreenCaptureKit

enum ScreenCaptureScreenshotError: LocalizedError {
    case unsupportedOS
    case displayNotFound
    case emptyCaptureRect
    case captureTimedOut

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
        }
    }
}

@MainActor
final class ScreenCaptureScreenshotService {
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
        let screenImage = try await captureFullScreen(on: screen)
        let selection = rect.intersection(screen.frame)
        var proposedRect = CGRect(origin: .zero, size: screenImage.size)
        guard let fullImage = screenImage.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil),
              let crop = Self.pixelCrop(
                selection: selection,
                display: screen.frame,
                pixelSize: CGSize(width: fullImage.width, height: fullImage.height)
              ),
              let selectionImage = fullImage.cropping(to: crop) else {
            throw ScreenCaptureScreenshotError.emptyCaptureRect
        }
        return (NSImage(cgImage: selectionImage, size: selection.size), screenImage)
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
        let components = try await captureComponents(screen: screen, rect: rect, queueDepth: 3)
        components.configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        let receiver = ScreenCaptureRegionStream(
            filter: components.filter,
            configuration: components.configuration
        )
        try await receiver.start()
        return receiver
    }

    private func captureUsingScreenCaptureKit(screen: NSScreen, rect: NSRect) async throws -> NSImage {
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

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureScreenshotError.displayNotFound
        }

        let scale = screen.backingScaleFactor
        let captureRect = rect.intersection(screen.frame)
        guard captureRect.width > 0, captureRect.height > 0 else {
            throw ScreenCaptureScreenshotError.emptyCaptureRect
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let currentApplication = content.applications.first { $0.processID == currentPID }
        let filter: SCContentFilter
        if let currentApplication {
            filter = SCContentFilter(display: display, excludingApplications: [currentApplication], exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display, excludingWindows: content.windows.filter {
                $0.owningApplication?.processID == currentPID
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

final class ScreenCaptureRegionStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Snapshot: @unchecked Sendable {
        let image: CGImage
        let sequence: Int
        let capturedAt: TimeInterval
    }

    private let filter: SCContentFilter
    private let configuration: SCStreamConfiguration
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let sampleQueue = DispatchQueue(label: "Wetools.ScrollingCapture.Stream", qos: .userInitiated)
    private let lock = NSLock()
    private var latestSnapshot: Snapshot?
    private var stream: SCStream?

    init(filter: SCContentFilter, configuration: SCStreamConfiguration) {
        self.filter = filter
        self.configuration = configuration
    }

    func start() async throws {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        self.stream = stream
        try await stream.startCapture()
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }

    func nextFrame(after sequence: Int? = nil, timeoutNanoseconds: UInt64 = 1_000_000_000) async throws -> Snapshot {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while !Task.isCancelled, DispatchTime.now().uptimeNanoseconds < deadline {
            if let snapshot = snapshot(), sequence.map({ snapshot.sequence > $0 }) ?? true {
                return snapshot
            }
            try await Task.sleep(nanoseconds: 16_000_000)
        }
        try Task.checkCancellation()
        throw ScreenCaptureScreenshotError.captureTimedOut
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              isCompleteFrame(sampleBuffer),
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = context.createCGImage(image, from: image.extent) else { return }

        lock.lock()
        let nextSequence = (latestSnapshot?.sequence ?? 0) + 1
        latestSnapshot = Snapshot(
            image: cgImage,
            sequence: nextSequence,
            capturedAt: ProcessInfo.processInfo.systemUptime
        )
        lock.unlock()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("Scrolling ScreenCaptureKit stream stopped: %@", error.localizedDescription)
    }

    private func snapshot() -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return latestSnapshot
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
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "Wetools.SingleFrameCapture"))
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
