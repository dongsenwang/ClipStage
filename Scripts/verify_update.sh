#!/bin/bash
# Check continuity against the installed app, never the candidate's own requirement alone.
set -euo pipefail
preview=false
if [[ "${1:-}" == "--local-preview" ]]; then
  preview=true
  shift
fi
if [[ $# -ne 2 ]]; then
  echo "usage: $0 [--local-preview] installed.app candidate.app" >&2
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
old_signature="$(LC_ALL=C codesign -dv "$installed" 2>&1)"
new_signature="$(LC_ALL=C codesign -dv "$candidate" 2>&1)"
old_adhoc=false
new_adhoc=false
if grep -Fxq 'Signature=adhoc' <<< "$old_signature"; then old_adhoc=true; fi
if grep -Fxq 'Signature=adhoc' <<< "$new_signature"; then new_adhoc=true; fi

if [[ "$preview" == true && "$new_adhoc" == false ]]; then
  certs="$(mktemp -d "${TMPDIR:-/tmp}/clipstage-update-certs.XXXXXXXX")"
  trap 'rm -rf -- "$certs"' EXIT
  codesign -d --extract-certificates="$certs/candidate-" "$candidate"
  if [[ ! -s "$certs/candidate-0" ]]; then
    echo "Candidate has no leaf signing certificate." >&2
    exit 1
  fi
fi

if [[ "$preview" == true && "$old_adhoc" == true ]]; then
  if [[ "$new_adhoc" == true ]]; then
    echo "Local ad-hoc Preview replacement. macOS may request permission again."
  else
    echo "Local Preview migration to certificate signing. macOS may request permission again."
  fi
  exit 0
fi
if [[ "$old_adhoc" != "$new_adhoc" ]]; then
  echo "Update changes signing type. Only explicit local Preview migration from ad-hoc is supported." >&2
  exit 1
fi

# codesign prefixes an implicit designated requirement with '# '.
requirement="$(codesign -dr - "$installed" 2>&1 | sed -En 's/^(# )?designated => (.+)$/\2/p')"
if [[ -z "$requirement" ]]; then
  echo "Cannot read existing designated requirement." >&2
  exit 1
fi
codesign --verify --strict -R="$requirement" "$candidate"
if [[ "$old_adhoc" == false && "$preview" == true ]]; then
  codesign -d --extract-certificates="$certs/installed-" "$installed"
  if ! cmp -s "$certs/installed-0" "$certs/candidate-0"; then
    echo "Local Preview update requires the same leaf signing certificate." >&2
    exit 1
  fi
fi
echo "Verified update identity for $old_id"
