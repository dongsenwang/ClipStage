#!/bin/bash
# Check continuity against the installed app, never the candidate's own requirement alone.
set -euo pipefail
if [[ $# -ne 2 ]]; then
  echo "usage: $0 installed.app candidate.app" >&2
  exit 2
fi
installed="$1"
candidate="$2"
for bundle in "$installed" "$candidate"; do
  codesign --verify --strict --deep "$bundle"
done
bundle_id() {
  /usr/bin/plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist"
}
old_id="$(bundle_id "$installed")"
new_id="$(bundle_id "$candidate")"
if [[ "$old_id" != "$new_id" ]]; then
  echo "Bundle identifiers differ: $old_id vs $new_id" >&2
  exit 1
fi
# codesign prefixes an implicit designated requirement with '# '.
requirement="$(codesign -dr - "$installed" 2>&1 | sed -En 's/^(# )?designated => (.+)$/\2/p')"
if [[ -z "$requirement" ]]; then
  echo "Cannot read existing designated requirement." >&2
  exit 1
fi
codesign --verify --strict -R="$requirement" "$candidate"
echo "Verified update identity for $old_id"
