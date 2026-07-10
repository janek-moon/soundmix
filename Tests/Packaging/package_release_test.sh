#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAKE_APP="$TMP/SoundMix.app"
mkdir -p "$FAKE_APP/Contents/MacOS"
printf 'fake-binary' > "$FAKE_APP/Contents/MacOS/SoundMix"
printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
    '<plist version="1.0"><dict><key>CFBundleName</key><string>SoundMix</string></dict></plist>' \
    > "$FAKE_APP/Contents/Info.plist"

DIST_DIR="$TMP/dist" "$ROOT/scripts/package-release.sh" 0.1.0 "$FAKE_APP"

test -f "$TMP/dist/SoundMix-0.1.0.zip"
test -f "$TMP/dist/SoundMix-0.1.0.zip.sha256"
test -f "$TMP/dist/Casks/soundmix.rb"
(cd "$TMP/dist" && shasum -a 256 -c SoundMix-0.1.0.zip.sha256)
grep -F 'version "0.1.0"' "$TMP/dist/Casks/soundmix.rb"
grep -F 'app "SoundMix.app"' "$TMP/dist/Casks/soundmix.rb"
grep -F 'url "file://' "$TMP/dist/Casks/soundmix.rb"
grep -F '#{version}' "$TMP/dist/Casks/soundmix.rb"

cp "$TMP/dist/SoundMix-0.1.0.zip" "$TMP/first.zip"
DIST_DIR="$TMP/dist" "$ROOT/scripts/package-release.sh" 0.1.0 "$FAKE_APP"
cmp "$TMP/first.zip" "$TMP/dist/SoundMix-0.1.0.zip"

grep -F 'desc "Per-application volume and mute controls"' "$TMP/dist/Casks/soundmix.rb"
grep -F 'depends_on macos: :sonoma' "$TMP/dist/Casks/soundmix.rb"
