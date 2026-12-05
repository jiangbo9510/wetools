#!/usr/bin/env zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="$(mktemp -d /tmp/mactools-capture-requests.XXXXXX)"
awk '1' "$ROOT/Mactools/Services/ScreenCaptureScreenshotService.swift" \
  "$ROOT/Mactools/Services/SnapzyScrollingCaptureStitcher.swift" \
  "$ROOT/Mactools/Services/SnapzyScrollingCaptureController.swift" \
  "$ROOT/Tools/CaptureRequestTests.swift" > "$OUTPUT/Tests.swift"
xcrun swiftc -O -parse-as-library -target arm64-apple-macosx13.0 "$OUTPUT/Tests.swift" -o "$OUTPUT/tests"
"$OUTPUT/tests"
