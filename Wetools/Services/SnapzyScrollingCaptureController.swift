// Runtime capture coordinator following Snapzy's incremental frame flow.

import AppKit
import Foundation

private enum SnapzyScrollingCaptureControllerError: LocalizedError {
  case imageConversionFailed

  var errorDescription: String? {
    "Unable to initialize scrolling screenshot capture."
  }
}

@MainActor
final class SnapzyScrollingCaptureController {
  enum Update {
    case preview(image: CGImage, hasStitchedContent: Bool, direction: Int)
    case alignmentPaused
    case directionChanged
  }

  private let screenshotService: ScreenCaptureScreenshotService
  private let processingQueue = DispatchQueue(
    label: "Wetools.SnapzyScrollingCapture.Processing",
    qos: .userInitiated
  )
  private let liveRefreshIntervalNanoseconds: UInt64 = 50_000_000
  private let scrollIdleTimeout: TimeInterval = 0.28
  private let minimumRefreshSpacing: TimeInterval = 0.06
  private let scrollSettleDelay: TimeInterval = 0.03
  private let minimumPendingScrollPoints: CGFloat = 8
  private let forcedRefreshScrollPoints: CGFloat = 28
  private let scrollHitSlop: CGFloat = 32
  private let freshFrameTimeoutNanoseconds: UInt64 = 350_000_000
  private let postScrollFrameDelay: TimeInterval = 0.02

  private var stream: ScreenCaptureRegionStream?
  private var pendingRefreshTask: Task<Void, Never>?
  private var scrollMonitor: Any?
  private var lastCommittedSequence: Int?
  private var stitcher: ScrollingCaptureStitcher?
  private var selectedRect: CGRect = .zero
  private weak var selectedScreen: NSScreen?
  private var captureScaleFactor: CGFloat = 2
  private var pendingScrollDistancePoints: CGFloat = 0
  private var pendingScrollDirection: Int?
  private var pendingMixedDirections = false
  private var lockedScrollDirection: Int?
  private var lastScrollEventTime: TimeInterval?
  private var lastRefreshTime: TimeInterval?
  private var lastAcceptedDeltaPixels: Int?
  private var isCommitting = false
  private var isRunning = false
  private var updateHandler: ((Update) -> Void)?

  init(screenshotService: ScreenCaptureScreenshotService) {
    self.screenshotService = screenshotService
  }

  func start(
    screen: NSScreen,
    rect: CGRect,
    updateHandler: @escaping (Update) -> Void
  ) async throws {
    await cancel()
    selectedRect = rect
    selectedScreen = screen
    captureScaleFactor = max(1, screen.backingScaleFactor)
    self.updateHandler = updateHandler
    isRunning = true

    let stream = try await screenshotService.startAreaStream(on: screen, rect: rect)
    self.stream = stream
    let first = try await stream.nextFrame()
    lastCommittedSequence = first.sequence

    let stitcher = ScrollingCaptureStitcher()
    self.stitcher = stitcher
    let initial: (ScrollingCaptureStitchUpdate, CGImage)? = await withCheckedContinuation { continuation in
      processingQueue.async {
        guard let update = stitcher.start(with: first.image),
              let preview = stitcher.previewImage(maxPixelWidth: 440, maxPixelHeight: 8_192) else {
          continuation.resume(returning: nil)
          return
        }
        continuation.resume(returning: (update, preview))
      }
    }
    guard isRunning, self.stitcher === stitcher else { throw CancellationError() }
    guard let (update, preview) = initial else {
      throw SnapzyScrollingCaptureControllerError.imageConversionFailed
    }
    publishPreview(preview, update: update)
    installScrollMonitor()
  }

  func stop() async -> CGImage? {
    guard stream != nil || stitcher != nil else { return nil }
    isRunning = false
    pendingRefreshTask?.cancel()
    pendingRefreshTask = nil
    removeScrollMonitor()

    if abs(pendingScrollDistancePoints) > 2 {
      await commitLatestFrame()
    }
    await waitForCommit()

    if let stream {
      await stream.stop()
    }
    self.stream = nil
    guard let stitcher else { return nil }
    return await withCheckedContinuation { continuation in
      processingQueue.async {
        continuation.resume(returning: stitcher.mergedImage())
      }
    }
  }

  func cancel() async {
    isRunning = false
    pendingRefreshTask?.cancel()
    pendingRefreshTask = nil
    removeScrollMonitor()
    if let stream {
      await stream.stop()
    }
    stream = nil
    selectedScreen = nil
    lastCommittedSequence = nil
    stitcher = nil
    pendingScrollDistancePoints = 0
    pendingScrollDirection = nil
    pendingMixedDirections = false
    lockedScrollDirection = nil
    lastScrollEventTime = nil
    lastRefreshTime = nil
    lastAcceptedDeltaPixels = nil
    isCommitting = false
    updateHandler = nil
  }

  private func installScrollMonitor() {
    removeScrollMonitor()
    scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      DispatchQueue.main.async {
        self?.handleScrollEvent(event)
      }
    }
  }

  private func removeScrollMonitor() {
    if let scrollMonitor {
      NSEvent.removeMonitor(scrollMonitor)
      self.scrollMonitor = nil
    }
  }

  private func handleScrollEvent(_ event: NSEvent) {
    guard isRunning else { return }
    guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return }
    guard selectedRect.insetBy(dx: -scrollHitSlop, dy: -scrollHitSlop).contains(NSEvent.mouseLocation) else {
      return
    }

    let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 18
    let deltaY = CGFloat(event.scrollingDeltaY) * multiplier
    guard abs(deltaY) > 0.5 else { return }
    let direction = deltaY > 0 ? 1 : -1

    if let lockedScrollDirection, direction != lockedScrollDirection {
      pendingRefreshTask?.cancel()
      pendingRefreshTask = nil
      pendingScrollDistancePoints = 0
      pendingScrollDirection = nil
      pendingMixedDirections = false
      updateHandler?(.directionChanged)
      return
    }

    if let pendingScrollDirection, pendingScrollDirection != direction {
      pendingMixedDirections = true
    } else {
      pendingScrollDirection = direction
    }
    pendingScrollDistancePoints += deltaY
    lastScrollEventTime = ProcessInfo.processInfo.systemUptime
    startLiveRefreshLoopIfNeeded()
  }

  private func startLiveRefreshLoopIfNeeded() {
    guard pendingRefreshTask == nil else { return }
    pendingRefreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        self.pendingRefreshTask = nil
        if self.isRunning, abs(self.pendingScrollDistancePoints) > 2 {
          DispatchQueue.main.async { [weak self] in
            self?.startLiveRefreshLoopIfNeeded()
          }
        }
      }

      while self.isRunning, !Task.isCancelled {
        try? await Task.sleep(nanoseconds: self.liveRefreshIntervalNanoseconds)
        guard self.isRunning, !Task.isCancelled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let idleDuration = self.lastScrollEventTime.map { now - $0 } ?? .greatestFiniteMagnitude
        let distance = abs(self.pendingScrollDistancePoints)
        let hasMotion = distance > 2
        let settled = distance >= self.minimumPendingScrollPoints
          && idleDuration >= self.scrollSettleDelay
        let forced = distance >= self.forcedRefreshScrollPoints
        let spaced = self.lastRefreshTime.map { now - $0 >= self.minimumRefreshSpacing } ?? true

        if hasMotion, spaced, (settled || forced) {
          await self.commitLatestFrame()
          return
        }
        if idleDuration >= self.scrollIdleTimeout {
          if hasMotion, spaced {
            await self.commitLatestFrame()
          }
          return
        }
      }
    }
  }

  private func commitLatestFrame() async {
    guard !isCommitting, let stitcher else { return }
    isCommitting = true
    defer {
      if self.stitcher === stitcher {
        isCommitting = false
        lastRefreshTime = ProcessInfo.processInfo.systemUptime
      }
    }

    guard let snapshot = await captureCommitSnapshot() else {
      if self.stitcher === stitcher {
        updateHandler?(.alignmentPaused)
      }
      return
    }
    guard self.stitcher === stitcher else { return }

    let batchDirection = pendingScrollDirection
    let mixedDirections = pendingMixedDirections
    let expectedDelta = normalizedExpectedDeltaPixels(
      from: Int(round(pendingScrollDistancePoints * captureScaleFactor))
    )
    pendingScrollDistancePoints = 0
    pendingScrollDirection = nil
    pendingMixedDirections = false

    guard !mixedDirections else {
      updateHandler?(.directionChanged)
      return
    }
    let result: (ScrollingCaptureStitchUpdate, CGImage?)? = await withCheckedContinuation { continuation in
      processingQueue.async {
        guard let update = stitcher.append(
          snapshot.image,
          maxOutputHeight: 65_535,
          expectedSignedDeltaPixels: expectedDelta,
          renderMergedImage: false
        ) else {
          continuation.resume(returning: nil)
          return
        }
        let preview: CGImage?
        if case .appended = update.outcome {
          preview = stitcher.previewImage(maxPixelWidth: 440, maxPixelHeight: 8_192)
        } else {
          preview = nil
        }
        continuation.resume(returning: (update, preview))
      }
    }
    guard self.stitcher === stitcher else { return }
    lastCommittedSequence = snapshot.sequence
    guard let (update, preview) = result else {
      updateHandler?(.alignmentPaused)
      return
    }

    NSLog(
      "[ScrollingCapture] sequence=%d outcome=%@ accepted=%d height=%d expectedDelta=%d",
      snapshot.sequence,
      String(describing: update.outcome),
      update.acceptedFrameCount,
      update.outputHeight,
      expectedDelta
    )

    if case .appended(let deltaY) = update.outcome {
      lastAcceptedDeltaPixels = deltaY
      if lockedScrollDirection == nil {
        lockedScrollDirection = batchDirection
      }
    }
    if case .ignoredAlignmentFailed = update.outcome {
      updateHandler?(.alignmentPaused)
    } else if let preview {
      publishPreview(preview, update: update)
    }
  }

  private func captureCommitSnapshot() async -> ScreenCaptureRegionStream.Snapshot? {
    let minimumCaptureTime = (lastScrollEventTime ?? 0) + postScrollFrameDelay
    let deadline = DispatchTime.now().uptimeNanoseconds + freshFrameTimeoutNanoseconds
    var sequence = lastCommittedSequence

    while let stream {
      let now = DispatchTime.now().uptimeNanoseconds
      guard now < deadline else { break }
      let remaining = deadline - now
      do {
        let snapshot = try await stream.nextFrame(
          after: sequence,
          timeoutNanoseconds: max(16_000_000, remaining)
        )
        sequence = snapshot.sequence
        if snapshot.capturedAt >= minimumCaptureTime {
          return snapshot
        }
      } catch {
        break
      }
    }

    guard let screen = selectedScreen else { return nil }
    do {
      let image = try await screenshotService.captureArea(on: screen, rect: selectedRect)
      var proposedRect = CGRect(origin: .zero, size: image.size)
      guard let cgImage = image.cgImage(
        forProposedRect: &proposedRect,
        context: nil,
        hints: nil
      ) else { return nil }
      let fallbackSequence = max(sequence ?? 0, lastCommittedSequence ?? 0) + 1
      return ScreenCaptureRegionStream.Snapshot(
        image: cgImage,
        sequence: fallbackSequence,
        capturedAt: ProcessInfo.processInfo.systemUptime
      )
    } catch {
      return nil
    }
  }

  private func publishPreview(
    _ preview: CGImage,
    update: ScrollingCaptureStitchUpdate
  ) {
    let hasStitchedContent = update.acceptedFrameCount > 1
    let direction: Int
    switch update.mergeDirection {
    case .appendFromTop: direction = 1
    case .appendFromBottom: direction = -1
    case .unresolved: direction = 0
    }
    updateHandler?(.preview(
      image: preview,
      hasStitchedContent: hasStitchedContent,
      direction: direction
    ))
  }

  private func normalizedExpectedDeltaPixels(from rawValue: Int) -> Int {
    guard rawValue != 0 else { return 0 }
    let sign = rawValue > 0 ? 1 : -1
    let magnitude = abs(rawValue)
    guard let lastAcceptedDeltaPixels, lastAcceptedDeltaPixels > 0 else {
      return sign * min(max(16, magnitude), 1_600)
    }
    let blended = Int(round(Double(magnitude + lastAcceptedDeltaPixels) / 2))
    let lower = max(16, Int(Double(lastAcceptedDeltaPixels) * 0.55))
    let upper = max(lower + 28, Int(Double(lastAcceptedDeltaPixels) * 1.85))
    return sign * min(max(lower, blended), upper)
  }

  private func waitForCommit() async {
    while isCommitting {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
  }
}
