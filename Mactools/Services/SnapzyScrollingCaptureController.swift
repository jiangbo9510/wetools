import AppKit

@MainActor
final class SnapzyScrollingCaptureController {
  enum Update {
    case strip(CGImage, ScrollingCaptureEdge)
    case alignmentPaused
    case alignmentResumed
    case heightLimit
    case failed(Error)
  }

  private let screenshotService: ScreenCaptureScreenshotService
  private let worker = DispatchQueue(label: "Mactools.ScrollingCapture.Stitching", qos: .userInitiated)
  private var generation = UUID()
  private var activeStream: (any ScreenCaptureFrameSource)?
  private var stitcher: LiveScrollingCaptureStitcher?
  private var consumer: Task<Void, Never>?
  private var firstFrameTimeout: Task<Void, Never>?

  init(screenshotService: ScreenCaptureScreenshotService) {
    self.screenshotService = screenshotService
  }

  func start(screen: NSScreen, rect: CGRect, updateHandler: @escaping (Update) -> Void) async throws {
    let id = UUID()
    generation = id
    let stream = try await screenshotService.startAreaStream(on: screen, rect: rect)
    guard id == generation, !Task.isCancelled else {
      await stream.stop()
      throw CancellationError()
    }

    try await start(stream: stream, updateHandler: updateHandler)
  }

  func start(stream: any ScreenCaptureFrameSource, updateHandler: @escaping (Update) -> Void) async throws {
    guard !Task.isCancelled else {
      await stream.stop()
      throw CancellationError()
    }
    let id = UUID()
    generation = id
    let stitcher = LiveScrollingCaptureStitcher()
    activeStream = stream
    self.stitcher = stitcher
    firstFrameTimeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      guard let self, self.generation == id else { return }
      updateHandler(.failed(ScreenCaptureScreenshotError.captureTimedOut))
      await self.cancel()
    }
    consumer = Task { [weak self] in
      var isPaused = false
      var hasReachedLimit = false
      do {
        for try await snapshot in stream.frames {
          guard let self, self.generation == id, !Task.isCancelled else { return }
          let update = await self.onWorker { stitcher.consume(snapshot.image) }
          guard self.generation == id, !Task.isCancelled else { return }
          switch update {
          case .strip(let image, let edge):
            self.firstFrameTimeout?.cancel()
            self.firstFrameTimeout = nil
            isPaused = false
            updateHandler(.strip(image, edge))
          case .tracked:
            if isPaused {
              isPaused = false
              updateHandler(.alignmentResumed)
            }
          case .unaligned:
            if !isPaused {
              isPaused = true
              updateHandler(.alignmentPaused)
            }
          case .heightLimit:
            if !hasReachedLimit {
              hasReachedLimit = true
              if isPaused {
                isPaused = false
                updateHandler(.alignmentResumed)
              }
              updateHandler(.heightLimit)
            }
          }
        }
      } catch {
        guard let self, self.generation == id, !Task.isCancelled else { return }
        self.firstFrameTimeout?.cancel()
        self.firstFrameTimeout = nil
        self.stitcher = nil
        updateHandler(.failed(error))
        await stream.stop()
      }
    }
  }

  func stop() async -> CGImage? {
    let id = generation
    firstFrameTimeout?.cancel()
    firstFrameTimeout = nil
    if let activeStream { await activeStream.stop() }
    // The most recent buffered frame may still be in flight when the user clicks Stop.
    await consumer?.value
    guard generation == id, let stitcher else { return nil }
    consumer = nil
    activeStream = nil
    self.stitcher = nil
    let image = await onWorker { stitcher.finish() }
    return generation == id ? image : nil
  }

  func cancel() async {
    generation = UUID()
    firstFrameTimeout?.cancel()
    firstFrameTimeout = nil
    consumer?.cancel()
    consumer = nil
    stitcher = nil
    let stream = activeStream
    activeStream = nil
    await stream?.stop()
  }

  private func onWorker<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      worker.async { continuation.resume(returning: work()) }
    }
  }
}
