#!/usr/bin/env bash
set -euo pipefail

ADDON="RestedReadyForever"
SUFFIX="${1:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="$(grep -m1 '^## Version:' "$ADDON/$ADDON.toc" | sed 's/^## Version:[[:space:]]*//' | tr -d '\r')"
if [ -z "$VERSION" ]; then
    echo "Could not read '## Version:' from $ADDON/$ADDON.toc" >&2
    exit 1
fi

NAME="$ADDON-$VERSION$SUFFIX"
mkdir -p dist
rm -f "dist/$NAME.zip"
zip -r -X "dist/$NAME.zip" "$ADDON" -x "*.DS_Store" "*/Thumbs.db"

echo "Built dist/$NAME.zip"
unzip -l "dist/$NAME.zip"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
        echo "version=$VERSION"
        echo "name=$NAME"
        echo "zip=dist/$NAME.zip"
    } >> "$GITHUB_OUTPUT"
fi
