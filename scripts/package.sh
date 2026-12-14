#!/bin/bash
# Builds a downloadable disk image: dist/Kiku-<version>.dmg with Kiku.app and an Applications shortcut.
# The app has an ad-hoc signature (no Apple Developer ID), so on other Macs people open it once with
# System Settings → Privacy & Security → Open Anyway. The installed ~/Applications/Kiku.app isn't touched.
#
#   scripts/package.sh
set -euo pipefail
source "$(dirname "$0")/common.sh"

VERSION="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$REPO_DIR/Resources/Info.plist")"
STAGE="$BUILD_DIR/package"
DIST="$REPO_DIR/dist"
DMG="$DIST/$APP_NAME-$VERSION.dmg"

rm -rf "$STAGE"
build_app "$STAGE/root"
codesign --verify --deep "$STAGE/root/$APP_NAME.app" || die "The app's signature doesn't verify"

step "Disk image"
ln -s /Applications "$STAGE/root/Applications"
cp "$REPO_DIR/Resources/AppIcon.icns" "$STAGE/root/.VolumeIcon.icns"
mkdir -p "$DIST"
rm -f "$DMG"
hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$STAGE/root" -fs HFS+ -format UDRW "$STAGE/rw.dmg"
# Show the volume's custom icon: set the "has custom icon" flag on the mounted image.
MOUNT="$(hdiutil attach -quiet -nobrowse -noautoopen -readwrite "$STAGE/rw.dmg" -mountpoint "$STAGE/mnt" && echo "$STAGE/mnt")"
SetFile -a C "$MOUNT" 2>/dev/null || xattr -wx com.apple.FinderInfo \
    "0000000000000000040000000000000000000000000000000000000000000000" "$MOUNT" 2>/dev/null || true
hdiutil detach -quiet "$MOUNT"
hdiutil convert -quiet "$STAGE/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG"
rm -rf "$STAGE"

ok "$DMG ($(human "$(size_kb "$DMG")"))"
echo "sha256: $(shasum -a 256 "$DMG" | awk '{print $1}')"
cat <<EOF

Publish it on GitHub (needs the gh tool and a pushed repo):
  gh release create v$VERSION "$DMG" --title "Kiku $VERSION" --notes "Download Kiku-$VERSION.dmg, drag Kiku to Applications."
EOF
