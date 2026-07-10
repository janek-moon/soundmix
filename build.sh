#!/bin/bash
# Builds a universal, versioned SoundMix.app into build/ and verifies the
# result. The bundle is required (vs the bare binary) so macOS reads
# Info.plist for the audio-capture usage description and the menu-bar-only
# (LSUIElement) mode.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
APP="build/SoundMix.app"
BINARY=".build/apple/Products/Release/SoundMix"

swift build -c release --arch arm64 --arch x86_64

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/SoundMix"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

# Ad-hoc signature: unsigned binaries never receive the audio-capture TCC
# prompt. Note the ad-hoc identity changes on every rebuild, so macOS may
# re-prompt for permission after rebuilding.
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist"
lipo -archs "$APP/Contents/MacOS/SoundMix"

echo "Built $APP ($VERSION, build $BUILD_NUMBER)"
echo "Run with: open $APP"
