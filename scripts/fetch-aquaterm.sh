#!/bin/sh
# fetch-aquaterm.sh -- fetch the pinned AquaTerm source used by the embedded
# Terminal tab into third_party/aquaterm (ignored by AquaTeX git).
#
# Usage:
#   sh scripts/fetch-aquaterm.sh
#   AQX_AQUATERM_DIR=/path sh scripts/fetch-aquaterm.sh
#   AQX_AQUATERM_REPO=/local/path/to/AquaTerm sh scripts/fetch-aquaterm.sh
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEST=${AQX_AQUATERM_DIR:-$ROOT/third_party/aquaterm}
REPO=${AQX_AQUATERM_REPO:-https://github.com/tux-linux/AquaTerm.git}
COMMIT=${AQX_AQUATERM_COMMIT:-5f8638ced532bcf2375cc3dbdbe83e23fe5b9254}

if ! command -v git >/dev/null 2>&1; then
    echo "error: git is required to fetch AquaTerm" >&2
    exit 1
fi
if [ -d "$DEST/.git" ]; then
    echo "Updating AquaTerm in $DEST"
    git -C "$DEST" fetch --quiet origin
else
    mkdir -p "$(dirname "$DEST")"
    echo "Cloning AquaTerm into $DEST"
    git clone --quiet "$REPO" "$DEST"
fi
git -C "$DEST" checkout --quiet "$COMMIT"
echo "AquaTerm ready at $DEST ($COMMIT)"
