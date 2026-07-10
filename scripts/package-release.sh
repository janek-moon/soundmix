#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?usage: package-release.sh VERSION [APP_PATH]}"
APP_PATH="${2:-$ROOT/build/SoundMix.app}"
DIST_DIR="${DIST_DIR:-$ROOT/dist}"
ARCHIVE_NAME="SoundMix-$VERSION.zip"
ARCHIVE="$DIST_DIR/$ARCHIVE_NAME"
CASK_DIR="$DIST_DIR/Casks"
CASK="$CASK_DIR/soundmix.rb"
HOMEPAGE="${SOUNDMIX_HOMEPAGE:-https://github.com/janek-moon/soundmix}"

test -d "$APP_PATH"
mkdir -p "$DIST_DIR" "$CASK_DIR"
rm -f "$ARCHIVE" "$ARCHIVE.sha256"
# zip -X omits extended attributes (UID/GID and high-resolution atime/mtime
# extra fields), so archiving the same input twice yields identical bytes —
# ditto embeds access times and is not reproducible.
(cd "$(dirname "$APP_PATH")" && zip -rqX "$ARCHIVE" "$(basename "$APP_PATH")")

SHA256="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
printf '%s  %s\n' "$SHA256" "$ARCHIVE_NAME" > "$ARCHIVE.sha256"

if [[ -n "${SOUNDMIX_RELEASE_URL:-}" ]]; then
    RELEASE_URL="$SOUNDMIX_RELEASE_URL"
else
    RELEASE_URL="file://$DIST_DIR/SoundMix-#{version}.zip"
fi

printf '%s\n' \
    'cask "soundmix" do' \
    "  version \"$VERSION\"" \
    "  sha256 \"$SHA256\"" \
    '' \
    "  url \"$RELEASE_URL\"" \
    '  name "SoundMix"' \
    '  desc "Per-application volume and mute controls"' \
    "  homepage \"$HOMEPAGE\"" \
    '' \
    '  depends_on macos: :sonoma' \
    '' \
    '  app "SoundMix.app"' \
    '' \
    '  caveats "Requires macOS 14.4 or later. This MVP is ad-hoc signed."' \
    'end' \
    > "$CASK"

echo "Created $ARCHIVE"
echo "Created $ARCHIVE.sha256"
echo "Created $CASK"
