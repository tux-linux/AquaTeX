#!/bin/sh
# build-current.sh -- build the current AquaTeX source tree on Puma (default)
# or Tiger (AQX_TARGET=10.4), copy the app to ~/Development/aqx/AquaTeX.app,
# and optionally launch it.
#
# Usage (from the repository root or anywhere):
#   sh scripts/build-current.sh
#   sh scripts/build-current.sh --launch
#   sh scripts/build-current.sh --launch path/to/document.tex
#   sh scripts/build-current.sh --fresh --launch path/to/document.tex
#
# --fresh stops any running AquaTeX/engines before launching the new build.
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

TARGET=${AQX_TARGET:-10.1}
DEST=${AQX_APP_DEST:-$HOME/Development/aqx/AquaTeX.app}
LAUNCH=0
FRESH=0
DOC=""
for arg in "$@"; do
    case "$arg" in
        --launch) LAUNCH=1 ;;
        --fresh) FRESH=1 ;;
        -*) echo "usage: $0 [--fresh] [--launch] [document.tex]" >&2; exit 2 ;;
        *) DOC="$arg" ;;
    esac
done

sh "$ROOT/build.sh" "$TARGET"

if [ -z "$AQX_APP_DEST" ] && [ -d "$DEST" ]; then
    rm -rf "$DEST"
fi
mkdir -p "$(dirname "$DEST")"
if [ -n "$AQX_APP_DEST" ] && [ -d "$DEST" ]; then
    rm -rf "$DEST"
fi
cp -Rp "$ROOT/build/AquaTeX.app" "$DEST"
echo "Installed $DEST"

if [ "$FRESH" = 1 ]; then
    for p in `ps -ax | grep 'AquaTeX.app/Contents/MacOS/AquaTeX' | grep -v grep | awk '{print $1}'`; do kill -9 "$p" 2>/dev/null || true; done
    for p in `ps -ax | grep 'texpresso-xetex' | grep -v grep | grep -v 'con-' | awk '{print $1}'`; do kill -9 "$p" 2>/dev/null || true; done
    sleep 1
fi

if [ "$LAUNCH" = 1 ] || [ -n "$DOC" ]; then
    if [ -n "$DOC" ]; then
        open -a "$DEST" "$DOC"
    else
        open -a "$DEST"
    fi
    echo "Launched $DEST"
fi
