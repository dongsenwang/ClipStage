#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
flavor="${1:-local}"
if [[ $# -gt 1 && ( "$flavor" != preview || "$2" != --replace || $# -ne 2 ) ]]; then
  echo "Only preview supports --replace" >&2
  exit 2
fi
entitlements=Resources/ClipStage.entitlements
case "$flavor" in
  local) APP="$ROOT/build/ClipStage.app" ;;
  preview) APP="$ROOT/build/Preview/ClipStage.app" ;;
  qa|qa-store) APP="$ROOT/.build/$flavor/ClipStage.app" ;;
  store) APP="$ROOT/build/Store/ClipStage.app"
         entitlements=Resources/Store.entitlements ;;
  *) echo "usage: $0 [local|preview|store|qa|qa-store]" >&2; exit 2 ;;
esac
args=(-c release --product ClipStage)
if [[ "$flavor" == qa || "$flavor" == qa-store ]]; then
  args+=(-Xswiftc -DDEVICE_CHECK)
fi
if [[ "$flavor" == store || "$flavor" == qa-store ]]; then
  entitlements=Resources/Store.entitlements
  args+=(-Xswiftc -DSTORE_BUILD)
fi
swift build "${args[@]}"
# Never move or re-sign the user's installed bundle before the candidate passes.
DEST="$APP"
stage="$(mktemp -d "$ROOT/.build/candidate.XXXXXXXX")"
APP="$stage/ClipStage.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/.build/release/ClipStage" "$APP/Contents/MacOS/ClipStage"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [[ "$flavor" == store || "$flavor" == qa-store ]]; then
  plutil -remove NSAppleEventsUsageDescription "$APP/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string app.clipstage.store "$APP/Contents/Info.plist"
fi
if [[ "$flavor" == qa || "$flavor" == qa-store ]]; then
  plutil -replace CFBundleIdentifier -string "app.clipstage.$flavor" "$APP/Contents/Info.plist"
fi
mkdir -p "$ROOT/.build/ClipStage.iconset"
swift Scripts/AppIcon.swift "$ROOT/.build/ClipStage.iconset"
iconutil -c icns .build/ClipStage.iconset -o "$APP/Contents/Resources/ClipStage.icns"
cp Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/"
cp -R .build/release/GRDB_GRDB.bundle "$APP/Contents/Resources/"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
# Never silently change between development and distribution signing identities.
IDENTITY="${CODE_SIGN_IDENTITY:--}"
codesign --force --options runtime --entitlements "$ROOT/$entitlements" --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"
if [[ "$IDENTITY" == "-" ]]; then
  echo "Ad-hoc build: changed code may require new privacy grants." >&2
fi
if [[ "${2:-}" == --replace ]]; then
  "$ROOT/Scripts/replace_preview.sh" "$APP"
  rmdir "$stage"
  exit 0
fi
if [[ -e "$DEST" ]]; then
  if [[ "$flavor" != qa && "$flavor" != qa-store ]] && ! "$ROOT/Scripts/verify_update.sh" "$DEST" "$APP"; then
    echo "Update identity mismatch. Installed app preserved: $DEST" >&2
    echo "Isolated candidate: $APP" >&2
    exit 3
  fi
  if ps -Ao comm= | grep -Fx "$DEST/Contents/MacOS/ClipStage" >/dev/null; then
    echo "Quit the running app before updating. Candidate: $APP" >&2
    exit 4
  fi
  old="$(mktemp -d "$ROOT/.build/previous-app.XXXXXXXX")"
  mv "$DEST" "$old/ClipStage.rollback"
fi
mkdir -p "$(dirname "$DEST")"
if ! mv "$APP" "$DEST"; then
  if [[ -n "${old:-}" && ! -e "$DEST" ]]; then mv "$old/ClipStage.rollback" "$DEST"; fi
  exit 1
fi
rmdir "$stage"
echo "built: $DEST"
