#!/bin/bash
# Opt-in QA builds run against synthetic content. Do not install either of these bundles.
set -euo pipefail
cd "$(dirname "$0")/.."
flavor="${1:-qa}"
case "$flavor" in qa|qa-store) ;; *) exit 2 ;; esac
shift || true
Scripts/build_app.sh "$flavor"
app="$PWD/.build/$flavor/ClipStage.app/Contents/MacOS/ClipStage"
"$app" --device-check "$@"
"$app" --self-test --qa-reopen &
owner=$!
sleep 2
kill -0 "$owner"
"$app" --self-test --qa-reopen
wait "$owner"
