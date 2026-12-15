#!/bin/bash
# Reproduce the locally installed build for a tester without rebuilding or re-signing it.
set -euo pipefail
cd "$(dirname "$0")/.."
app=/Applications/ClipStage.app
plist="$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == app.clipstage.mac ]]
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
arch=$(lipo -archs "$app/Contents/MacOS/ClipStage" | tr ' ' '-')
out="$PWD/build/Distribution/ClipStage-$version-$arch.dmg"
[[ ! -e "$out" ]] || { echo "Existing image preserved: $out"; exit 1; }
codesign --verify --strict --deep "$app"
mkdir -p .build build/Distribution
work=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
mkdir "$work/root" "$work/mount"
ditto --noextattr --norsrc --noacl "$app" "$work/root/ClipStage.app"
ln -s /Applications "$work/root/Applications"
image="$work/preview.dmg"
hdiutil create -quiet -volname "ClipStage $version" -fs HFS+ -srcfolder "$work/root" -format UDZO "$image"
mv "$work/root/ClipStage.app" "$work/ClipStage.snapshot"
hdiutil verify -quiet "$image"
hdiutil attach -readonly -nobrowse -mountpoint "$work/mount" "$image" -quiet
trap 'hdiutil detach "$work/mount" -quiet' EXIT
codesign --verify --deep --strict "$work/mount/ClipStage.app"
test "$(readlink "$work/mount/Applications")" = /Applications
diff -qr "$app" "$work/mount/ClipStage.app"
hdiutil detach "$work/mount" -quiet
trap - EXIT
mv "$image" "$out"
shasum -a 256 "$out"
