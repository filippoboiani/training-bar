#!/bin/bash
# Installs Training Bar: builds it on this Mac from source and puts it in Applications.
#   curl -fsSL https://raw.githubusercontent.com/filippoboiani/training-bar/main/install.sh | bash
#   bash install.sh --uninstall    removes the app, its Keychain item and its cached data
# Building here means macOS trusts the app: no Gatekeeper warning, no notarization needed.
set -euo pipefail
REPO="filippoboiani/training-bar"
NAME="Training Bar"

if [ -w /Applications ]; then DEST="${APP_DIR:-/Applications}"; else DEST="${APP_DIR:-$HOME/Applications}"; fi
APP="$DEST/${NAME}.app"

if [ "${1:-}" = "--uninstall" ]; then
  pkill -x TrainingBar 2>/dev/null || true
  rm -rf "/Applications/${NAME}.app" "$HOME/Applications/${NAME}.app"
  security delete-generic-password -s "${NAME}" -a strava >/dev/null 2>&1 || true
  rm -rf "$HOME/Library/Application Support/${NAME}"
  defaults delete local.training-bar >/dev/null 2>&1 || true
  echo "${NAME} is removed."
  exit 0
fi

if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 14 ]; then
  echo "${NAME} needs macOS 14 (Sonoma) or later." >&2
  exit 1
fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "${NAME} builds with the Xcode command line tools. Install them, then run this again:" >&2
  echo "  xcode-select --install" >&2
  exit 1
fi

# Source: this folder when the script runs from a clone, else the latest version from GitHub.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
if [ -n "$HERE" ] && [ -f "$HERE/build.sh" ] && [ -d "$HERE/Sources" ]; then
  cp -R "$HERE/Sources" "$HERE/build.sh" "$WORK/"
else
  echo "Downloading ${NAME}…"
  curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/heads/main" | tar -xz -C "$WORK" --strip-components 1
fi

echo "Building ${NAME} (about a minute)…"
(cd "$WORK" && bash build.sh >/dev/null 2>"$WORK/build.log") || { cat "$WORK/build.log" >&2; echo "Build failed." >&2; exit 1; }

pkill -x TrainingBar 2>/dev/null || true
mkdir -p "$DEST"
rm -rf "$APP"
cp -R "$WORK/build/${NAME}.app" "$APP"
echo "Installed $APP"
open "$APP"
echo "Click the bike icon in the menu bar to connect Strava."
