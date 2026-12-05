#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INSTALLED="/Applications/Mactools Dev.app"
IDENTITY="${MACTOOLS_SIGNING_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development:/ { print $2; exit }')}"
if [[ -z "$IDENTITY" || ! -d "$INSTALLED" ]]; then
  printf 'Requires an installed Mactools Dev and an Apple Development signing identity.\n' >&2
  exit 1
fi

OUTPUT="$(mktemp -d /tmp/mactools-scrolling-panel.XXXXXX)"
APP="$OUTPUT/Mactools.app"
FIXTURE="$OUTPUT/Fixture.app"
printf 'Scrolling panel smoke test: %s\n' "$OUTPUT"
mkdir -p "$APP/Contents/MacOS"
cp "$INSTALLED/Contents/Info.plist" "$APP/Contents/Info.plist"
ditto "$INSTALLED/Contents/Resources" "$APP/Contents/Resources"
awk '1' "$ROOT_DIR/Mactools/Managers/ScreenshotManager.swift" "$ROOT_DIR/Tools/ScrollingPanelSmoke.swift" > "$OUTPUT/ScreenshotManager.swift"
sources=(${(f)"$(rg --files "$ROOT_DIR/Mactools" -g '*.swift' | rg -v '(/App/|/ScreenshotManager\.swift$|/ScrollProbeCore\.swift$|/ScrollabilityProbeService\.swift$)')"})
xcrun swiftc -Onone -parse-as-library -target arm64-apple-macosx13.0 \
  -o "$APP/Contents/MacOS/Mactools" "${sources[@]}" "$OUTPUT/ScreenshotManager.swift"
ditto "$APP" "$FIXTURE"
# The fixture must have a separate identity, or the capture filter may exclude it.
FIXTURE_ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist").ScrollingFixture"
/usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $FIXTURE_ID" "$FIXTURE/Contents/Info.plist"
codesign --force --sign "$IDENTITY" "$APP"
codesign --force --sign "$IDENTITY" "$FIXTURE"
codesign --verify --strict "$APP"
codesign --verify --strict "$FIXTURE"
open -na "$APP" --args "$OUTPUT"
for attempt in {1..150}; do
  if [[ -f "$OUTPUT/result.txt" ]]; then
    cat "$OUTPUT/result.txt"
    grep -q '^FAIL:' "$OUTPUT/result.txt" && exit 1
    exit 0
  fi
  sleep 0.2
done
printf 'Test did not complete. See %s\n' "$OUTPUT" >&2
exit 1
