#!/bin/bash
# Build the Kindle client release archive.
#
# Ships only our own files. fbink is deliberately not bundled — see the note in
# device/extensions/kindo/run.sh.
#
#   ./scripts/package.sh 0.1.0

set -euo pipefail

VERSION="${1:?usage: package.sh <version>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/dist"
STAGE="$OUT/kindo-$VERSION"

rm -rf "$STAGE"
mkdir -p "$STAGE"

# Mirrors the Kindle's own layout, so installing is a copy rather than a set of
# instructions to follow.
cp -R "$ROOT/device/extensions" "$STAGE/"
cp -R "$ROOT/device/documents" "$STAGE/"
cp "$ROOT/device/README.md" "$STAGE/README.md"
cp "$ROOT/LICENSE" "$STAGE/LICENSE"

find "$STAGE" -name '._*' -delete
find "$STAGE" -name '.DS_Store' -delete
find "$STAGE" -name 'kindo.log' -delete
chmod +x "$STAGE"/extensions/kindo/*.sh "$STAGE"/documents/*.sh

( cd "$OUT" && zip -qr "kindo-kindle-$VERSION.zip" "kindo-$VERSION" )
rm -rf "$STAGE"

ARCHIVE="$OUT/kindo-kindle-$VERSION.zip"
echo "$ARCHIVE  ($(du -h "$ARCHIVE" | cut -f1))"
unzip -l "$ARCHIVE" | tail -n +4 | head -20
