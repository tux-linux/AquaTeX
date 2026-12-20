#!/bin/sh
# package-puma-app.sh -- embed engine, staged texmf and prebuilt format cache
# into an already-built AquaTeX.app, then create a clean tar.gz archive.
#
# Run on the Puma build host after build.sh.  Paths can be overridden:
#   AQX_APP         built app bundle (default: build/AquaTeX.app)
#   AQX_ENGINE      texpresso-xetex binary (default: newest build under
#                   ~/Development/aqx/builds/texpresso-xetex-*)
#   AQX_TEXMF       staged texmf tree (default: ~/Development/aqx/texmf)
#   AQX_FORMAT_DIR  directory holding texlive-xelatex.ini.fmt/.deps
#                   (default: ~/.cache/texpresso/format)
#   AQX_ARCHIVE     output archive (default: build/AquaTeX.app.tar.gz)
set -e

cd "$(dirname "$0")/.."
ROOT=$(pwd)
APP=${AQX_APP:-$ROOT/build/AquaTeX.app}
TEXMF=${AQX_TEXMF:-$HOME/Development/aqx/texmf}
FORMAT_DIR=${AQX_FORMAT_DIR:-$HOME/.cache/texpresso/format}
ARCHIVE=${AQX_ARCHIVE:-$ROOT/build/AquaTeX.app.tar.gz}

if [ ! -d "$APP/Contents/MacOS" ]; then
    echo "error: built app not found at $APP (run build.sh first)" >&2
    exit 1
fi

ENGINE=${AQX_ENGINE:-}
if [ -z "$ENGINE" ]; then
    ENGINE=$(ls -t "$HOME/Development/aqx/builds"/texpresso-xetex-* 2>/dev/null \
        | grep -v '\.o2$' | head -1 || true)
fi
if [ ! -f "$ENGINE" ]; then
    echo "error: engine binary not found (set AQX_ENGINE)" >&2
    exit 1
fi
if [ ! -d "$TEXMF" ]; then
    echo "error: staged texmf not found at $TEXMF (set AQX_TEXMF)" >&2
    exit 1
fi
if [ ! -f "$FORMAT_DIR/texlive-xelatex.ini.fmt" ] || \
   [ ! -f "$FORMAT_DIR/texlive-xelatex.ini.deps" ]; then
    echo "error: prebuilt format cache not found in $FORMAT_DIR (set AQX_FORMAT_DIR)" >&2
    exit 1
fi

case "$ARCHIVE" in
    /*) ;;
    *) ARCHIVE=$ROOT/$ARCHIVE ;;
esac

RES=$APP/Contents/Resources
rm -rf "$RES/texmf" "$RES/texpresso-xetex" "$RES/cache/texpresso/format"
mkdir -p "$RES/cache/texpresso/format"

cp -R "$TEXMF" "$RES/texmf"
cp "$ENGINE" "$RES/texpresso-xetex"
chmod 755 "$RES/texpresso-xetex"
cp "$FORMAT_DIR/texlive-xelatex.ini.fmt" "$RES/cache/texpresso/format/"
cp "$FORMAT_DIR/texlive-xelatex.ini.deps" "$RES/cache/texpresso/format/"

# Do not ship Finder metadata, AppleDouble files, or tar AppleDouble headers.
find "$APP" \( -name '.DS_Store' -o -name '._*' -o -name 'PaxHeader' \) \
    -exec rm -rf {} \; 2>/dev/null || true

APP_NAME=$(basename "$APP")
rm -f "$ARCHIVE" "$ARCHIVE.tmp"
(
    cd "$(dirname "$APP")"
    COPYFILE_DISABLE=1 tar czf "$ARCHIVE.tmp" "$APP_NAME"
)
if tar tzf "$ARCHIVE.tmp" | \
   grep -E '(^|/)(__MACOSX|\._|PaxHeader|\.DS_Store)' >/dev/null; then
    rm -f "$ARCHIVE.tmp"
    echo "error: archive contains AppleDouble or metadata entries" >&2
    exit 1
fi
mv "$ARCHIVE.tmp" "$ARCHIVE"

echo "Packaged $APP"
du -sk "$APP"
ls -l "$ARCHIVE"
