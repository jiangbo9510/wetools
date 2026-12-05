# Interaction Performance

For the subsequent region-confirmation and first-preview work, see
[Capture Display Performance](CAPTURE_PERFORMANCE.md).

## Changes

- Prepare the reusable clipboard panel after launch.
- Limit waiting for Accessibility placement to one 16 ms scheduling budget. Slow
  queries may adjust placement only before the user interacts with the panel.
- Prefer the caret or input bounds; otherwise place near the pointer, like Clipy.
- Use reusable NSTableView cells and immediate native selection scrolling.
- Compare history revisions rather than comparing all entries on every key.
- Read promised clipboard payloads off the main thread, rejecting stale reads.
- Enumerate capture windows asynchronously, with a correctness check for clicks
  arriving before enumeration finishes.
- Keep annotation and watermark identities stable. Draw watermark text in one
  Canvas rather than creating a view for every repeated label.
- Use native Retina image cropping and reuse the base image for unedited output.
- Move the clipboard panel using AppKit's window dragging from the footer.

## Measurements

Sequential runs on the same Mac, using frozen before/after source snapshots,
Swift optimization enabled, synthetic history, and no concurrent builds.
Numbers are milliseconds. These are component preparation/rendering measurements,
not complete system-hotkey-to-visible-frame latency.

| Component | Before median | After median | Before p95 | After p95 |
| --- | ---: | ---: | ---: | ---: |
| Clipboard panel preparation | 54.37 | 19.50 | 471.40 | 109.81 |
| Clipboard navigation | 6.18 | 1.83 | 42.59 | 7.47 |
| Screenshot selection preparation | 3.08 | 1.61 | 111.32 | 12.87 |
| Watermark preview construction/render | 104.15 | 81.35 | 128.53 | 108.92 |
| Watermark options construction | 13.28 | 14.54 | 60.91 | 78.90 |

History navigation uses 1,000 entries and 120 repeated down-arrow events.
Preparation has 8 samples; screenshot selection has 12; watermark has 8.
Small sample counts, initial AppKit setup, and rendering/WindowServer costs can
cause substantial variation. In this earlier component pass, watermark options
alone did not show a speedup. The subsequent native, reusable watermark window
is measured separately in [Watermark Performance](WATERMARK_PERFORMANCE.md).
No claim of a 100x overall speedup is supported by these results.

## Reproduce

    zsh scripts/benchmark_interactions.sh
    zsh scripts/test_interactions.sh
    swift test --skip-update

The first two commands need an installed Mactools Dev and a development signing
identity. They create isolated helper apps and results under /tmp. History data
is synthetic and is not saved to the user's clipboard history.
To benchmark a frozen source tree, set MACTOOLS_BENCHMARK_SOURCE to its Mactools
source directory. Run comparisons sequentially without competing builds.

## Regression Checks

- 1,000 history entries and continuously visible keyboard selection.
- Arrow keys, Page Up/Down, Home/End, Return, Delete, and Escape.
- Fixed-height footer with a native window drag region.
- Pointer placement and input avoidance on positive and negative display bounds.
- A slow Accessibility lookup does not delay or reopen a dismissed popup.
- English and Chinese panel snapshots.
- Watermark preview and options snapshots.
- Retina crop dimensions and zero-copy unedited output.

## References

Clipy's MenuManager positions its menu at NSEvent.mouseLocation. Only this
interaction pattern is referenced; Mactools retains its own input-avoidance
geometry and implementation.

[Clipy MenuManager](https://github.com/Clipy/Clipy/blob/6ae0e1ec194760bca166925bbf2933a8242c847e/Clipy/Sources/Managers/MenuManager.swift#L102)
