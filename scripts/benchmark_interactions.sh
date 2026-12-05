#!/usr/bin/env zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="$(mktemp -d /tmp/mactools-interactions.XXXXXX)"
printf 'Benchmark output: %s\n' "$OUTPUT"
ditto "${MACTOOLS_BENCHMARK_SOURCE:-$ROOT/Mactools}" "$OUTPUT/Sources"
APP="$OUTPUT/Mactools.app"
mkdir -p "$APP/Contents/MacOS"
cp '/Applications/Mactools Dev.app/Contents/Info.plist' "$APP/Contents/Info.plist"
ditto '/Applications/Mactools Dev.app/Contents/Resources' "$APP/Contents/Resources"
awk '1' \
  "$OUTPUT/Sources/App/AppDelegate.swift" \
  "$OUTPUT/Sources/Managers/ClipboardManager.swift" \
  "$OUTPUT/Sources/Managers/ScreenshotManager.swift" \
  "$OUTPUT/Sources/Views/Clipboard/ClipboardHistoryPanelView.swift" \
  "$OUTPUT/Sources/Views/Screenshot/ScreenshotPreviewView.swift" \
  "$ROOT/Tools/${MACTOOLS_INTERACTION_TOOL:-InteractionBenchmarks.swift}" > "$OUTPUT/Benchmark.swift"
sources=(${(f)"$(rg --files "$OUTPUT/Sources" -g '*.swift' | rg -v '(MactoolsApp|AppDelegate|ClipboardManager|ScreenshotManager|ClipboardHistoryPanelView|ScreenshotPreviewView|ScrollProbeCore|ScrollabilityProbeService)\.swift$')"})
flags=("${MACTOOLS_OPTIMIZATION:--O}" -parse-as-library -target arm64-apple-macosx13.0)
if [[ ! -f "$OUTPUT/Sources/Views/Screenshot/WatermarkEditorController.swift" ]]; then
  flags+=(-D LEGACY_WATERMARK)
fi
if rg -q 'preservingCapture' "$OUTPUT/Sources/Managers/ScreenshotManager.swift"; then
  flags+=(-D PREPARED_CAPTURE)
fi
xcrun swiftc "${flags[@]}" \
  -o "$APP/Contents/MacOS/Mactools" "${sources[@]}" "$OUTPUT/Benchmark.swift"
identity="$(security find-identity -v -p codesigning | awk '/Apple Development:/ { print $2; exit }')"
codesign --force --sign "$identity" "$APP"
if [[ "${MACTOOLS_INTERACTION_TOOL:-}" == CapturePresentationBenchmarks.swift ]]; then
  ditto "$APP" "$OUTPUT/Fixture.app"
  /usr/libexec/PlistBuddy -c 'Set CFBundleIdentifier com.yourname.Wetools.CaptureFixture' "$OUTPUT/Fixture.app/Contents/Info.plist"
  codesign --force --sign "$identity" "$OUTPUT/Fixture.app"
fi
open -na "$APP" --args "$OUTPUT"
for attempt in {1..300}; do
  if [[ -f "$OUTPUT/results.json" ]]; then
    cat "$OUTPUT/results.json"
    if rg -q '"failure"' "$OUTPUT/results.json"; then exit 1; fi
    exit 0
  fi
  sleep 0.2
done
printf 'Benchmark did not finish: %s\n' "$OUTPUT" >&2
exit 1
