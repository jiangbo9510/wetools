# Watermark Window Performance

## Implementation

`WatermarkEditorController` owns a reusable native AppKit panel. Its controls and
field editor are prepared after application launch, without showing or activating
the panel. Opening it reuses the window, input layout, placement, and child-window
relationship. Moving the panel is preserved when it reopens in the same editor.

The text field becomes editable before the screenshot's SwiftUI state is changed.
The first preview update is deferred by 32 ms; subsequent changes are coalesced
over 16 ms. Confirming reads the current field editor directly, so confirming
before that first preview does not lose input. Dismissal cancels delayed updates;
leaving the screenshot editor also detaches the cached panel.

## Measurements

Sequential Release-optimized runs on the same Apple Silicon Mac, 24 opens each.
The fixture first activates a keyable screenshot-editor window, matching the real
workflow. The legacy branch compiles the previous SwiftUI panel from an unchanged
source snapshot. The new branch uses the production native controller.

| Measurement | Legacy median | Native median | Legacy p95 | Native p95 |
| --- | ---: | ---: | ---: | ---: |
| Action to editable, focused input | 145.21 ms | 39.23 ms | 320.66 ms | 90.14 ms |
| Action to WindowServer window registration | 187.89 ms | 76.65 ms | 347.17 ms | 154.33 ms |

This run showed about 3.7x faster input readiness and 2.5x faster window
registration. Native one-time preparation took 177.83 ms, outside the click path.
These are not physical-display latency measurements or evidence of a 100x
overall speedup. AppKit, scheduling, system load, and WindowServer introduce
variation; compare sequential runs without concurrent builds.

Raw results and English/Chinese window snapshots are kept locally in the ignored
`build/watermark-performance/` directory. No user clipboard or history data is
changed by these tests.

## Reproduce

    zsh scripts/benchmark_watermark.sh
    zsh scripts/test_interactions.sh
    swift test --skip-update

The native UI scripts need an installed `/Applications/Mactools Dev.app` and an
Apple Development signing identity. Temporary signed helper apps, results, and
snapshots are written under `/tmp/mactools-watermark.*`.

To compare an old snapshot that still contains `WatermarkEditorPanelView`, run:

    MACTOOLS_LEGACY_SOURCE=/path/to/snapshot/Mactools zsh scripts/benchmark_watermark.sh

Checks cover 24 reopens retaining the same window and immediate input focus,
typing-preview coalescing, current text and opacity on confirmation, confirmation
before the first preview, cancellation, Escape, window close/reopen, cancellation
of hidden preview callbacks, and both English and Chinese layouts.

## App Icon

The new M/clipboard mark replaces every size in `AppIcon.appiconset`, including
the 16 pt representation. Editable SVG and 1024 px PNG masters live in
`Mactools/Resources/IconSource/`. Reproduce the raster assets with:

    xcrun swiftc -parse-as-library Tools/GenerateAppIcons.swift -o /tmp/mactools-icons
    /tmp/mactools-icons Mactools/Resources

The menu-bar symbol is `m.square`. The app loads the compiled `AppIcon.icns` at
launch as well. Product, scheme, visible name, and app bundle remain `Mactools`;
the existing bundle identifier is intentionally unchanged to preserve permissions.
