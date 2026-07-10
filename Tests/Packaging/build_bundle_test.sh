#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/build/SoundMix.app"

test -d "$APP"
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/SoundMix")"
[[ "$ARCHS" == *arm64* ]]
[[ "$ARCHS" == *x86_64* ]]
test -f "$APP/Contents/Resources/LICENSE.txt"
test -f "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"
