#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="$ROOT_DIR/build/DevDerivedData"
# Preserve the installed app's identifier across the product rename.
BUNDLE_ID="${BUNDLE_ID:-com.yourname.Wetools}"
APP_SUPPORT_DIR="$HOME/Library/Application Support/Mactools"
LEGACY_APP_SUPPORT_DIR="$HOME/Library/Application Support/Wetools"

kill_running_app() {
  osascript -e "if application id \"$BUNDLE_ID\" is running then tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  osascript -e 'tell application "Mactools" to quit' >/dev/null 2>&1 || true
  osascript -e 'tell application "Mactools Dev" to quit' >/dev/null 2>&1 || true
  sleep 1
  pkill -x "Mactools" >/dev/null 2>&1 || true
  pkill -x "Mactools Dev" >/dev/null 2>&1 || true
}

confirm() {
  local prompt="$1"
  local answer
  read -r -p "$prompt [y/N] " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]]
}

echo "Stopping Mactools processes"
kill_running_app

if [[ -d "$DERIVED_DATA" ]]; then
  echo "Removing $DERIVED_DATA"
  rm -rf "$DERIVED_DATA"
else
  echo "No local derived data at $DERIVED_DATA"
fi

if [[ -d "$APP_SUPPORT_DIR" ]]; then
  if confirm "Delete local Application Support data at '$APP_SUPPORT_DIR'?"; then
    rm -rf "$APP_SUPPORT_DIR"
    echo "Deleted $APP_SUPPORT_DIR"
  else
    echo "Kept $APP_SUPPORT_DIR"
  fi
fi

if [[ -d "$LEGACY_APP_SUPPORT_DIR" ]]; then
  if confirm "Delete the pre-rename data backup at '$LEGACY_APP_SUPPORT_DIR' (otherwise it can be restored on launch)?"; then
    rm -rf "$LEGACY_APP_SUPPORT_DIR"
    echo "Deleted $LEGACY_APP_SUPPORT_DIR"
  else
    echo "Kept pre-rename data backup"
  fi
fi

if defaults read "$BUNDLE_ID" >/dev/null 2>&1; then
  if confirm "Delete UserDefaults for '$BUNDLE_ID'?"; then
    defaults delete "$BUNDLE_ID"
    echo "Deleted UserDefaults for $BUNDLE_ID"
  else
    echo "Kept UserDefaults for $BUNDLE_ID"
  fi
else
  echo "No UserDefaults found for $BUNDLE_ID"
fi

echo "Reset complete"
