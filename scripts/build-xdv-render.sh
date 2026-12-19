#!/bin/sh
# build-xdv-render.sh -- build the Puma-native headless XDV renderer.
#
# Usage: scripts/build-xdv-render.sh [repo-root] [output-dir]
# Run this on the Puma VM (GCC 3.3.6 + FreeType 2.6.5 are under
# ~/Development/aqx/toolchain, with /tmp/aqx-prefix as its symlink).
#
# The DVI interpreter is compiled with GCC 3.3.6 (it uses C99 constructs).
# The final link uses stock /usr/bin/cc because the vanilla GCC 3.3 driver
# does not understand Darwin's -framework option.
set -e

ROOT=${1:-$(pwd)}
OUT=${2:-$ROOT/build/xdv-render}
TC=${AQX_TOOLCHAIN:-$HOME/Development/aqx/toolchain}
GCC=${AQX_GCC:-$TC/bin/gcc}
FTPREFIX=${AQX_GNUPREFIX:-/tmp/aqx-prefix}
FTINC=$FTPREFIX/include/freetype2
FTLIB=$FTPREFIX/lib/libfreetype.a
FW=${AQX_FRAMEWORKS_DIR:-/tmp/aqx-frameworks}

if [ ! -x "$GCC" ]; then
    echo "missing GCC 3.3.6 at $GCC (set AQX_GCC)" >&2
    exit 1
fi
if [ ! -f "$FTLIB" ]; then
    echo "missing FreeType archive at $FTLIB" >&2
    exit 1
fi

# GCC 3.3 does not search framework headers with -F here. Build a flat
# include directory of symlinks so <CoreGraphics/...> and <CoreFoundation/...>
# resolve.
mkdir -p "$FW"
for h in /System/Library/Frameworks/*.framework/Headers \
         /System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/*.framework/Headers \
         /System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/*.framework/Headers
do
    [ -d "$h" ] || continue
    name=$(basename "$(dirname "$h")" .framework)
    ln -sfn "$h" "$FW/$name"
done

mkdir -p "$OUT/obj"
CFLAGS="-w -std=gnu99 -D__APPLE_CC__=1 -O2 -g \
    -I$FW -I$ROOT/compat/mupdf-shim/include \
    -I$ROOT/vendor/texpresso/src/include \
    -I$ROOT/vendor/texpresso/src/dvi \
    -I$ROOT/vendor/texpresso/src/frontend -I$ROOT/src \
    -I$FTINC -D_DARWIN_C_SOURCE"

SRCS="
    vendor/texpresso/src/dvi/dvi_context.c
    vendor/texpresso/src/dvi/dvi_interp.c
    vendor/texpresso/src/dvi/dvi_prim.c
    vendor/texpresso/src/dvi/dvi_special.c
    vendor/texpresso/src/dvi/dvi_scratch.c
    vendor/texpresso/src/dvi/dvi_fonttable.c
    vendor/texpresso/src/dvi/dvi_resmanager.c
    vendor/texpresso/src/dvi/tex_tfm.c
    vendor/texpresso/src/dvi/tex_fontmap.c
    vendor/texpresso/src/dvi/tex_vf.c
    vendor/texpresso/src/dvi/tex_enc.c
    vendor/texpresso/src/dvi/vstack.c
    vendor/texpresso/src/dvi/pdf_lexer.c
    vendor/texpresso/src/frontend/incdvi.c
    compat/mupdf-shim/src/shim.c
    compat/puma-libc/compat.c
    src/aqx_xdv.c
    tools/xdv-render.c
"

OBJS=""
for f in $SRCS; do
    o="$OUT/obj/$(basename "$f" .c).o"
    echo "CC $f"
    "$GCC" $CFLAGS -c "$ROOT/$f" -o "$o"
    OBJS="$OBJS $o"
done

echo "LD $OUT/xdv-render"
/usr/bin/cc -o "$OUT/xdv-render" $OBJS "$FTLIB" \
    -F/System/Library/Frameworks \
    -framework ApplicationServices -framework CoreFoundation -lm
ls -l "$OUT/xdv-render"
