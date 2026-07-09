#!/bin/bash
#
# Build a signed Release of Volt Whispr and install it to /Applications.
#
# Run this to (re)install the app — including the weekly re-sign that a free
# Apple Personal Team requires (its Development cert expires after ~7 days).
# Because it re-signs with the same DEVELOPMENT_TEAM (set in project.yml), the
# app keeps the same code identity, so your Accessibility / Keychain grants
# persist across reinstalls — no need to re-grant.
#
# Usage:  ./scripts/install.sh
#
set -euo pipefail

cd "$(dirname "$0")/.."

echo "→ Regenerating Xcode project…"
xcodegen generate >/dev/null

echo "→ Building signed Release (this can take a minute)…"
xcodebuild build \
  -scheme VoltWhispr \
  -destination 'platform=macOS' \
  -configuration Release \
  -allowProvisioningUpdates \
  >/dev/null

REL=$(ls -d "$HOME"/Library/Developer/Xcode/DerivedData/VoltWhispr-*/Build/Products/Release/VoltWhispr.app | head -1)
if [ -z "$REL" ]; then
  echo "✗ Release build not found — did the build fail?" >&2
  exit 1
fi

echo "→ Installing to /Applications…"
pkill -x VoltWhispr 2>/dev/null || true
sleep 1
rm -rf "/Applications/VoltWhispr.app"
ditto "$REL" "/Applications/VoltWhispr.app"

# Make the /Applications copy the one LaunchServices launches (build artifacts
# in DerivedData can otherwise shadow it because they share the bundle id).
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREG" -f "/Applications/VoltWhispr.app" 2>/dev/null || true

echo "→ Verifying signature…"
codesign --verify --strict "/Applications/VoltWhispr.app" && echo "  signature OK ($(codesign -dv "/Applications/VoltWhispr.app" 2>&1 | grep -i TeamIdentifier))"

open "/Applications/VoltWhispr.app"
echo "✓ Installed and launched /Applications/VoltWhispr.app (look for the menu-bar icon)."
