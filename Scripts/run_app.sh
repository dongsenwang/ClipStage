#!/bin/bash
# Launch the same signed bundle used for permission setup. Never silently rebuild it.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-preview}" in
  preview) app="$PWD/build/Preview/ClipStage.app" ;;
  local) app="$PWD/build/ClipStage.app" ;;
  store) app="$PWD/build/Store/ClipStage.app" ;;
  *) echo "usage: $0 [preview|local|store] [--path]" >&2; exit 2 ;;
esac
if [[ "${1:-preview}" == preview && -d /Applications/ClipStage.app ]]; then
  app=/Applications/ClipStage.app
fi
if [[ "${2:-}" == --path ]]; then printf '%s\n' "$app"; exit 0; fi
if [[ ! -x "$app/Contents/MacOS/ClipStage" ]]; then
  ./Scripts/build_app.sh "${1:-preview}"
fi
open "$app"
