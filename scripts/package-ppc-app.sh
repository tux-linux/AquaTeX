#!/bin/sh
# package-ppc-app.sh -- embed engine and staged texmf into an already-built
# AquaTeX.app (Puma 10.1 or Tiger 10.4 PowerPC), then create a clean tar.gz
# archive.
#
# The TeX format cache is deliberately NOT bundled: it is generated on first
# launch by the engine, with status-bar progress, so the app never ships
# machine-specific cache state.
#
# Run on the Puma/Tiger build host after build.sh.  Paths can be overridden:
#   AQX_APP         built app bundle (default: build/AquaTeX.app)
#   AQX_ENGINE      texpresso-xetex binary (default: newest build under
#                   ~/Development/aqx/builds/texpresso-xetex-*)
#   AQX_TEXMF       staged texmf tree (default: ~/Development/aqx/texmf)
#   AQX_ARCHIVE     output archive (default: build/AquaTeX.app.tar.gz)
set -e

cd "$(dirname "$0")/.."
ROOT=$(pwd)
APP=${AQX_APP:-$ROOT/build/AquaTeX.app}
TEXMF=${AQX_TEXMF:-$HOME/Development/aqx/texmf}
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
case "$ARCHIVE" in
    /*) ;;
    *) ARCHIVE=$ROOT/$ARCHIVE ;;
esac

RES=$APP/Contents/Resources
if [ ! -f "$ROOT/assets/certs/cacert.pem" ]; then
    echo "error: CA bundle missing; run: sh scripts/update-cacerts.sh --force" >&2
    exit 1
fi
sh "$ROOT/scripts/update-cacerts.sh" --check >/dev/null 2>&1 || \
    sh "$ROOT/scripts/update-cacerts.sh" || true
rm -rf "$RES/texmf" "$RES/texpresso-xetex" "$RES/cache"

cp -Rp "$TEXMF" "$RES/texmf"
cp -p "$ENGINE" "$RES/texpresso-xetex"
chmod 755 "$RES/texpresso-xetex"
cp -p "$ROOT/assets/certs/cacert.pem" "$RES/cacert.pem"
# Keep the runtime kpsewhich shim in sync with repo (user-tree support).
if [ -f "$ROOT/scripts/puma-kpsewhich" ]; then
    mkdir -p "$RES/texmf/bin"
    cp -p "$ROOT/scripts/puma-kpsewhich" "$RES/texmf/bin/kpsewhich"
    chmod 755 "$RES/texmf/bin/kpsewhich"
fi

# Do not ship Finder metadata, AppleDouble files, or tar AppleDouble headers.
find "$APP" \( -name '.DS_Store' -o -name '._*' -o -name 'PaxHeader' \) \
    -exec rm -rf {} \; 2>/dev/null || true
if [ -x /Developer/Tools/SetFile ]; then
    /Developer/Tools/SetFile -a B -t APPL -c '????' "$APP"
fi

APP_NAME=$(basename "$APP")
rm -f "$ARCHIVE" "$ARCHIVE.tmp"
(
    cd "$(dirname "$APP")"
    COPYFILE_DISABLE=1 COPY_EXTENDED_ATTRIBUTES_DISABLE=1 \
        tar czf "$ARCHIVE.tmp" "$APP_NAME"
)
if tar tzf "$ARCHIVE.tmp" | \
   grep -E '(^|/)(__MACOSX|\._|PaxHeader|\.DS_Store)|cache/texpresso/format' >/dev/null; then
    rm -f "$ARCHIVE.tmp"
    echo "error: archive contains AppleDouble, metadata or bundled cache entries" >&2
    exit 1
fi
mv "$ARCHIVE.tmp" "$ARCHIVE"

echo "Packaged $APP"
du -sk "$APP"
ls -l "$ARCHIVE"
