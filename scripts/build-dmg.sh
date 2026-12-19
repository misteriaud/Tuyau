#!/bin/sh
# Builds a drag-and-drop installer disk image from a built .app bundle:
# the app plus an Applications symlink, compressed as UDZO.
#
# Usage: scripts/build-dmg.sh <path-to-app> <output.dmg> [volume-name]
set -eu

if [ "$#" -lt 2 ]; then
  echo "usage: $0 <path-to-app> <output.dmg> [volume-name]" >&2
  exit 2
fi

app="$1"
output="$2"
volume_name="${3:-$(basename "$app" .app)}"

if [ ! -d "$app" ]; then
  echo "error: app bundle not found: $app" >&2
  exit 1
fi

staging="$(mktemp -d "${TMPDIR:-/tmp}/tuyau-dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

# ditto preserves bundle metadata, permissions, and code signatures.
ditto "$app" "$staging/$(basename "$app")"
ln -s /Applications "$staging/Applications"

rm -f "$output"
hdiutil create \
  -volname "$volume_name" \
  -srcfolder "$staging" \
  -fs HFS+ \
  -ov \
  -format UDZO \
  "$output"
