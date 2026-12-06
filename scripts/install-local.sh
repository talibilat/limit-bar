#!/bin/bash
# Build LimitBar from this checkout and install it as the only copy macOS can open.
#
# Every LimitBar.app that macOS has seen shares one bundle ID. When macOS reopens
# apps after a restart or login, it can pick an old build from build/ instead of
# /Applications. This script builds in a temporary folder, installs to
# /Applications, then removes and unregisters every other copy.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
target="/Applications/LimitBar.app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
derived="$(mktemp -d "${TMPDIR:-/tmp}/limitbar-install.XXXXXX")"
trap 'rm -rf "$derived"' EXIT

echo "Building LimitBar (Release)..."
xcodebuild -project "$repo/LimitBar.xcodeproj" -scheme LimitBar -configuration Release \
  -derivedDataPath "$derived" build -quiet
built="$derived/Build/Products/Release/LimitBar.app"
[[ -d "$built" ]] || { echo "error: build produced no LimitBar.app" >&2; exit 1; }

echo "Stopping every running LimitBar..."
osascript -e 'quit app id "com.talibilat.LimitBar"' >/dev/null 2>&1 || true
sleep 1
pkill -f "/LimitBar.app/Contents/MacOS/LimitBar" >/dev/null 2>&1 || true

echo "Removing old copies macOS knows about..."
"$lsregister" -dump 2>/dev/null | sed -n 's/^path: *\(.*LimitBar\.app\).*/\1/p' | sed 's/ *(0x.*//' | sort -u |
  while IFS= read -r copy; do
    [[ "$copy" == "$target" ]] && continue
    "$lsregister" -u "$copy" >/dev/null 2>&1 || true
    # Only delete build output inside this checkout; leave anything else alone.
    if [[ "$copy" == "$repo/build/"* && -d "$copy" ]]; then rm -rf "$copy"; fi
  done
"$lsregister" -u "$built" >/dev/null 2>&1 || true

echo "Installing to $target..."
rm -rf "$target"
cp -R "$built" "$target"
codesign --force --deep --sign - "$target" >/dev/null 2>&1
"$lsregister" -f "$target"

open "$target"
echo "Installed $(git -C "$repo" rev-parse --short HEAD) to $target."
