#!/bin/bash
set -euo pipefail

VERSION="${1:-5.3}"
BUILD="${2:-8}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
CACHE="/Users/kevin/.gemini/antigravity/scratch/cache"
OUT_DIR="$ROOT/releases/v$VERSION"
STAGE="$CACHE/dmg_stage"

echo "=== Compilation de MacVise v$VERSION (Universel Intel + Apple Silicon) ==="
mkdir -p "$OUT_DIR" "$CACHE/arm64_m12" "$CACHE/x86_64_m13" "$STAGE"

plutil -replace CFBundleShortVersionString -string "$VERSION" "$ROOT/MacVise.app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD" "$ROOT/MacVise.app/Contents/Info.plist"
plutil -replace LSMinimumSystemVersion -string "13.0" "$ROOT/MacVise.app/Contents/Info.plist"

cd "$ROOT"
swiftc -O -module-cache-path "$CACHE/arm64_m12" -target arm64-apple-macos12.0 -parse-as-library \
  -o "$CACHE/MacVise_arm64_m12" \
  Sources/MacVise/Models/*.swift Sources/MacVise/Services/*.swift Sources/MacVise/Views/*.swift Sources/MacVise/MacVise.swift \
  -swift-version 5

swiftc -O -module-cache-path "$CACHE/x86_64_m13" -target x86_64-apple-macos13.0 -parse-as-library \
  -o "$CACHE/MacVise_x86_64_m13" \
  Sources/MacVise/Models/*.swift Sources/MacVise/Services/*.swift Sources/MacVise/Views/*.swift Sources/MacVise/MacVise.swift \
  -swift-version 5

strip -x "$CACHE/MacVise_arm64_m12" "$CACHE/MacVise_x86_64_m13"
lipo -create "$CACHE/MacVise_arm64_m12" "$CACHE/MacVise_x86_64_m13" -output "$ROOT/MacVise.app/Contents/MacOS/MacVise"

echo "=== Compilation de macvise-cli (Universel Intel + Apple Silicon) ==="
swiftc -module-cache-path "$CACHE/arm64_m12" -target arm64-apple-macos12.0 -parse-as-library \
  -o "$CACHE/macvise_cli_arm64" \
  Sources/MacVise/Models/SSHProfile.swift Sources/MacVise/Services/SSHSecurityValidator.swift Sources/MacVise/Services/ProfileStore.swift Sources/MacViseCLI/main.swift \
  -swift-version 5
swiftc -module-cache-path "$CACHE/x86_64_m13" -target x86_64-apple-macos13.0 -parse-as-library \
  -o "$CACHE/macvise_cli_x86_64" \
  Sources/MacVise/Models/SSHProfile.swift Sources/MacVise/Services/SSHSecurityValidator.swift Sources/MacVise/Services/ProfileStore.swift Sources/MacViseCLI/main.swift \
  -swift-version 5
lipo -create "$CACHE/macvise_cli_arm64" "$CACHE/macvise_cli_x86_64" -output "$ROOT/MacVise.app/Contents/MacOS/macvise-cli"

SIGN_ID="${APPLE_SIGNING_IDENTITY:--}"
if [ "$SIGN_ID" = "-" ]; then
  codesign --force --deep --sign - "$ROOT/MacVise.app"
else
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_ID" "$ROOT/MacVise.app"
fi
touch "$ROOT/MacVise.app"

echo "=== Création de MacVise-Universal.zip (Auto-Updater) ==="
rm -f "$OUT_DIR/MacVise-Universal.zip"
ditto -ck --keepParent "$ROOT/MacVise.app" "$OUT_DIR/MacVise-Universal.zip"
SHA=$(shasum -a 256 "$OUT_DIR/MacVise-Universal.zip" | awk '{print $1}')

echo "=== Création de MacVise-$VERSION-Universal.dmg (Installeur) ==="
rm -rf "$STAGE/MacVise.app" "$STAGE/Applications"
cp -R "$ROOT/MacVise.app" "$STAGE/MacVise.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "MacVise $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT_DIR/MacVise-$VERSION-Universal.dmg"

echo ""
echo "✅ Release v$VERSION prête dans : $OUT_DIR"
echo "   1. MacVise-Universal.zip        (pour les mises à jour automatiques)"
echo "   2. MacVise-$VERSION-Universal.dmg (pour les nouveaux utilisateurs)"
echo ""
echo "À copier dans les notes de la Release GitHub (tag v$VERSION) :"
echo "SHA256: $SHA"

if [ "${3:-}" = "--publish" ]; then
  echo "=== Publication automatique sur GitHub Releases ==="
  python3 "$ROOT/publish_release.py" "$VERSION"
fi
