#!/usr/bin/env zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="$(mktemp -d /tmp/mactools-watermark.XXXXXX)"
APP="$OUTPUT/Mactools.app"
printf 'Watermark benchmark output: %s\n' "$OUTPUT"
mkdir -p "$APP/Contents/MacOS"
cp '/Applications/Mactools Dev.app/Contents/Info.plist' "$APP/Contents/Info.plist"
ditto '/Applications/Mactools Dev.app/Contents/Resources' "$APP/Contents/Resources"
sources=(
  "$ROOT/Mactools/Localization/AppLanguage.swift"
  "$ROOT/Mactools/Localization/LocalizationManager.swift"
)
flags=(-O -parse-as-library -target arm64-apple-macosx13.0)
if [[ -n "${MACTOOLS_LEGACY_SOURCE:-}" ]]; then
  awk '/^private struct WatermarkEditorPanelView/ { printing=1 } /^private struct OCRTextFloatingView/ { printing=0 } printing' \
    "$MACTOOLS_LEGACY_SOURCE/Views/Screenshot/ScreenshotPreviewView.swift" > "$OUTPUT/Benchmark.swift"
  printf '\n' >> "$OUTPUT/Benchmark.swift"
  awk '1' "$ROOT/Tools/WatermarkBenchmarks.swift" >> "$OUTPUT/Benchmark.swift"
  flags+=(-D LEGACY_WATERMARK)
else
  cp "$ROOT/Tools/WatermarkBenchmarks.swift" "$OUTPUT/Benchmark.swift"
  sources+=("$ROOT/Mactools/Views/Screenshot/WatermarkEditorController.swift")
fi
xcrun swiftc "${flags[@]}" "${sources[@]}" "$OUTPUT/Benchmark.swift" -o "$APP/Contents/MacOS/Mactools"
identity="$(security find-identity -v -p codesigning | awk '/Apple Development:/ { print $2; exit }')"
codesign --force --sign "$identity" "$APP"
open -na "$APP" --args "$OUTPUT"
for attempt in {1..200}; do
  if [[ -f "$OUTPUT/results.json" ]]; then
    cat "$OUTPUT/results.json"
    if rg -q '"failure"' "$OUTPUT/results.json"; then exit 1; fi
    exit 0
  fi
  sleep 0.2
done
printf 'Watermark benchmark timed out: %s\n' "$OUTPUT" >&2
exit 1
