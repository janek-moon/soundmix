#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TEST_ROOT="$(mktemp -d)"
APP_DIR="$TEST_ROOT/Applications"
UPGRADE_DIST="$TEST_ROOT/upgrade-dist"
TEST_TAP="soundmix-mvp-test/local-$$"
CASK_TOKEN="$TEST_TAP/soundmix"

cleanup() {
    brew uninstall --cask "$CASK_TOKEN" >/dev/null 2>&1 || true
    brew untap "$TEST_TAP" >/dev/null 2>&1 || true
    rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

test -f "$ROOT/dist/Casks/soundmix.rb"
test -d "$ROOT/build/SoundMix.app"
mkdir -p "$APP_DIR"

brew tap-new --no-git "$TEST_TAP"
TAP_ROOT="$(brew --repository "$TEST_TAP")"
mkdir -p "$TAP_ROOT/Casks"
cp "$ROOT/dist/Casks/soundmix.rb" "$TAP_ROOT/Casks/soundmix.rb"

brew audit --cask --strict "$CASK_TOKEN"
brew install --cask --require-sha --appdir="$APP_DIR" "$CASK_TOKEN"
test -d "$APP_DIR/SoundMix.app"

DIST_DIR="$UPGRADE_DIST" "$ROOT/scripts/package-release.sh" \
    0.1.1 "$ROOT/build/SoundMix.app"
cp "$UPGRADE_DIST/Casks/soundmix.rb" "$TAP_ROOT/Casks/soundmix.rb"
brew upgrade --cask --require-sha --appdir="$APP_DIR" "$CASK_TOKEN"
brew reinstall --cask --require-sha --appdir="$APP_DIR" "$CASK_TOKEN"
test -d "$APP_DIR/SoundMix.app"

brew uninstall --cask "$CASK_TOKEN"
test ! -e "$APP_DIR/SoundMix.app"
brew untap "$TEST_TAP"
trap - EXIT
rm -rf "$TEST_ROOT"
