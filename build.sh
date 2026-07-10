#!/bin/bash
# Builds SoundMix.app into build/ from the SwiftPM executable.
# The bundle is required (vs the bare binary) so macOS reads Info.plist for
# the audio-capture usage description and the menu-bar-only (LSUIElement) mode.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/SoundMix.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/SoundMix "$APP/Contents/MacOS/SoundMix"
cp Support/Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature: unsigned binaries never receive the audio-capture TCC
# prompt. Note the ad-hoc identity changes on every rebuild, so macOS may
# re-prompt for permission after rebuilding.
codesign --force --sign - "$APP"

echo "Built $APP"
echo "Run with: open $APP"
