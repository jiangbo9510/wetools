# Capture Display Performance

## Changes

- Start preparing the original, full-resolution display frame while the user
  chooses a region. Display that same frozen frame in the native selector.
- On confirmation, crop that frame directly instead of enumerating windows and
  capturing the screen a second time. Preserve the background for moving an
  unedited selection. Nothing is downsampled.
- Keep the selected image visible until the editor takes over. Ignore repeated
  selection completion and callbacks for a selector already dismissed.
- Set the native editor window's final geometry before attaching a fixed-size
  `NSHostingView`, avoiding the hosting controller's automatic fitting passes.
- Reuse the selector's window geometry for corner detection. Round corners in
  a physical-resolution CGContext rather than AppKit focus drawing.
- Prepare the scrolling capture stream after region confirmation, but do not
  publish or stitch any frames until Start. Its one-frame buffer keeps the most
  recent frame. Stop and release a prepared stream on cancellation.
- Use whole-application exclusion without waiting for newly created control
  window IDs. The per-window fallback still verifies all required exclusions.
  [Apple documents the application-exclusion filter](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/init(display:excludingapplications:exceptingwindows:)).
- Bound system preparation and screenshot waits to three seconds. Cancellation,
  timeout, and late system replies resume a caller at most once. A late stream
  startup is stopped instead of reopening cancelled UI.

The frame-driven scrolling registration, verified-strip accumulation, and
stitching thresholds are unchanged. There is no quality or fidelity downgrade.

## Measurements

The native window-layout comparison uses the same prepared synthetic Retina
frame, five confirmations each, optimized binaries, sequential execution, and
no concurrent builds. This isolates the editor's display preparation, not live
screen capture or physical display refresh.

| Prepared Frame to AppKit-Visible Editor | Before Native Host | After Native Host |
| --- | ---: | ---: |
| Median | 241.36 ms | 134.90 ms |
| p95 (five samples) | 290.75 ms | 167.88 ms |

This is about 44% less median preparation time. The selection remains visible
during this work. A separate ten-run buffered-frame-source test measured about
0.16 ms median from Start to the first scrolling strip callback. That number
excludes ScreenCaptureKit startup, live capture, UI painting, and display refresh.
Neither measurement supports a 100x end-to-end speedup claim.

Live baseline and after measurements could not finish: on this Mac, independent
ScreenCaptureKit calls stopped returning despite a positive screen-permission
preflight. A standalone six-second watchdog reproduced the problem outside the
editor. No recording service was restarted, no permissions were reset, and no
private screen images were saved. Live latency and real stream handoff therefore
remain to be verified when the system capture API responds normally.

## Verification

    zsh scripts/test_capture_requests.sh
    zsh scripts/test_interactions.sh
    swift test --skip-update
    zsh scripts/benchmark_capture.sh

The first command needs no capture permissions. It tests timeout, cancellation,
late replies, twenty completed requests, and ten prepared scrolling sources.
The interaction script tests the real native windows with synthetic image data:
physical crop dimensions, transparent rounded corners, five exact region and
background handoffs, no transition gap, visible raster output, normal selection
brightness, dimmed surroundings, and no delayed preview after Escape. It also
regresses clipboard keyboard navigation, watermark controls, and placement.

Swift tests executed 48 cases: 47 passed and the optional real-capture replay
was skipped. Existing slow/fast/upward/rewind stitching and exact-row tests pass.

The live benchmark uses a separate signed fixture window. It checks physical
dimensions, exclusion of the app's controls, no scrolling preview before Start,
and first-strip/display latency. A 25-second watchdog stops an unresponsive test.
It needs an installed Mactools Dev, a development signing identity, and working
system screen capture. Before-source snapshots can be selected with
`MACTOOLS_BENCHMARK_SOURCE=/path/to/snapshot/Mactools`.

Local raw results, logs, and a synthetic editor screenshot are under the ignored
`build/capture-performance/` directory.

## Files

Added:

- `Tools/CapturePresentationBenchmarks.swift`
- `Tools/CaptureRequestTests.swift`
- `scripts/benchmark_capture.sh`
- `scripts/test_capture_requests.sh`
- `docs/CAPTURE_PERFORMANCE.md`

Modified:

- `Mactools/Managers/ScreenshotManager.swift`
- `Mactools/Services/ScreenCaptureScreenshotService.swift`
- `Mactools/Services/SnapzyScrollingCaptureController.swift`
- `Mactools.xcodeproj/project.pbxproj` (development build 7)
- `Tools/InteractionSmokeTests.swift`
- `scripts/benchmark_interactions.sh`
- `docs/PERFORMANCE.md`

Run the installed app with `open '/Applications/Mactools Dev.app'`. Rebuild and
install using `make run`. The application identity and existing user data stay
unchanged.
