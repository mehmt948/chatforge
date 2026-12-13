#!/bin/zsh
# Packs build/ChatForge.app into build/ChatForge-<version>.dmg (drag-to-Applications layout).
# Usage: scripts/make-dmg.sh <version>
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:?usage: scripts/make-dmg.sh <version>}
APP=build/ChatForge.app
DMG=build/ChatForge-$VERSION.dmg
[[ -d "$APP" ]] || { echo "error: $APP not found, run ./build.sh first" >&2; exit 1; }

STAGING=$(mktemp -d)
trap 'rm -rf "$STAGING"' EXIT
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

rm -f "$DMG"
hdiutil create -volname "ChatForge $VERSION" -srcfolder "$STAGING" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
codesign --force --sign - "$DMG"
(cd build && shasum -a 256 "${DMG:t}" > "${DMG:t}.sha256")
echo "$DMG"
