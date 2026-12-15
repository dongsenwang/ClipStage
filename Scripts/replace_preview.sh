#!/bin/bash
# Install the just-built local Preview, retaining a non-launchable rollback copy.
set -euo pipefail
cd "$(dirname "$0")/.."
candidate="${1:?missing staged Preview}"
dest="$PWD/build/Preview/ClipStage.app"
if [[ -d /Applications/ClipStage.app ]]; then
  dest=/Applications/ClipStage.app
  [[ ! -L "$dest" && -w /Applications ]] || exit 1
fi
case "$candidate" in
  "$PWD"/.build/candidate.*/ClipStage.app) ;;
  *) echo "Expected a local staged build" >&2; exit 2 ;;
esac
check_bundle() {
  codesign --verify --deep --strict "$1"
  [[ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist")" == "app.clipstage.mac" ]]
}
check_bundle "$candidate"
if [[ -e "$dest" ]]; then
  check_bundle "$dest"
  if ! Scripts/verify_update.sh "$dest" "$candidate"; then
    # Explicit local replacement only. Never downgrade a certificate-signed installation.
    for f in "$dest" "$candidate"; do
      codesign -dv "$f" 2>&1 | grep -Fx 'Signature=adhoc' >/dev/null
    done
    echo "Local ad-hoc signature changed. macOS may request new permission grants." >&2
  fi
fi
mkdir -p "$PWD/build/Preview"
backup="$(mktemp -d "$PWD/.build/previous-preview.XXXXXXXX")"
registry=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
[[ -x "$registry" && -x /usr/bin/tccutil ]]
swift Scripts/preview_process.swift quit
if [[ -e "$dest" ]]; then
  # Local update rehearsal only. Reset by bundle ID while Launch Services can still resolve it.
  # The distributed app never performs a reset. Rollback can restore the app, not privacy grants.
  for service in Accessibility ScreenCapture; do
    if ! /usr/bin/tccutil reset "$service" app.clipstage.mac; then
      echo "Could not reset $service. Previous installation retained." >&2
      open "$dest"
      exit 1
    fi
  done
  if ! "$registry" -u "$dest" || ! mv "$dest" "$backup/ClipStage.rollback"; then
    "$registry" -f "$dest"
    open "$dest"
    exit 1
  fi
  echo "Rollback copy: $backup/ClipStage.rollback"
fi
if mv "$candidate" "$dest" && check_bundle "$dest" && "$registry" -f "$dest" && open "$dest" && swift Scripts/preview_process.swift verify; then
  echo "Running: $dest"
  exit 0
fi
echo "Update failed. Restoring the previous Preview." >&2
swift Scripts/preview_process.swift quit
if [[ -e "$dest" ]]; then
  "$registry" -u "$dest" || true
  mv "$dest" "$backup/ClipStage.failed"
fi
if [[ -e "$backup/ClipStage.rollback" ]]; then
  mv "$backup/ClipStage.rollback" "$dest"
  "$registry" -f "$dest"
  open "$dest"
fi
exit 1
