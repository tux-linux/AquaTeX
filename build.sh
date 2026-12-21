#!/bin/sh
# build.sh -- build AquaTeX for Mac OS X 10.1 Puma.
#
# Run on the Puma VM.  The overlay/core C sources use GCC 3.3.6 (because the
# TeXpresso DVI interpreter needs C99), while the Cocoa/Objective-C shell and
# final link use Puma's stock Apple compiler and frameworks.
set -e

cd "$(dirname "$0")"
ROOT=$(pwd)
TARGET=${1:-10.1}
case "$TARGET" in
    10.1|10.1.5|puma) TARGET=10.1 ;;
    10.4|10.4u|tiger)
        echo "Tiger build is not wired yet; build/validate on Puma 10.1 first." >&2
        exit 2
        ;;
    *)
        echo "usage: $0 [10.1]" >&2
        exit 2
        ;;
esac

APP=build/AquaTeX.app
OBJ=build/obj
TC=${AQX_TOOLCHAIN:-$HOME/Development/aqx/toolchain}
GCC=${AQX_GCC:-$TC/bin/gcc}
if [ -z "$AQX_GNUPREFIX" ]; then
    if [ -f /tmp/aqx-prefix/lib/libfreetype.a ]; then
        AQX_GNUPREFIX=/tmp/aqx-prefix
    elif [ -f "$HOME/Development/aqx/toolchain/lib/libfreetype.a" ]; then
        AQX_GNUPREFIX="$HOME/Development/aqx/toolchain"
    else
        AQX_GNUPREFIX=/tmp/aqx-prefix
    fi
fi
FT=$AQX_GNUPREFIX
FTINC=$FT/include/freetype2
FTLIB=$FT/lib/libfreetype.a
FW=${AQX_FRAMEWORKS_DIR:-/tmp/aqx-frameworks}
CC=${CC:-cc}

if [ ! -x "$GCC" ]; then
    echo "error: GCC 3.3.6 not found at $GCC (set AQX_GCC)" >&2
    exit 1
fi
if [ ! -f "$FTLIB" ]; then
    echo "error: FreeType archive not found at $FTLIB" >&2
    exit 1
fi
AQT_DIR=${AQX_AQUATERM_DIR:-$ROOT/third_party/aquaterm}
if [ ! -f "$AQT_DIR/src/AQTEmbeddedTerminal.m" ]; then
    echo "error: AquaTerm source not found at $AQT_DIR" >&2
    echo "Run: sh scripts/fetch-aquaterm.sh (or set AQX_AQUATERM_DIR)" >&2
    exit 1
fi

# Framework header symlink tree for GCC 3.3's include search.
mkdir -p "$FW"
for h in /System/Library/Frameworks/*.framework/Headers \
         /System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/*.framework/Headers \
         /System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/*.framework/Headers
do
    [ -d "$h" ] || continue
    name=$(basename "$(dirname "$h")" .framework)
    ln -sfn "$h" "$FW/$name"
done

rm -rf "$APP" "$OBJ"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OBJ"

cp Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

CORE_CFLAGS="-w -std=gnu99 -D__APPLE_CC__=1 -DAQX_PUMA=1 -DAQX_HEADLESS=1 -O2 -g -I$FW \
    -I$ROOT/compat/mupdf-shim/include \
    -I$ROOT/vendor/texpresso/src/include \
    -I$ROOT/vendor/texpresso/src/dvi \
    -I$ROOT/vendor/texpresso/src/frontend \
    -I$ROOT/src -I$FTINC -D_DARWIN_C_SOURCE"

CORE_SRCS="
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
    vendor/texpresso/src/frontend/state.c
    vendor/texpresso/src/frontend/fs.c
    vendor/texpresso/src/frontend/sprotocol.c
    vendor/texpresso/src/frontend/myabort.c
    vendor/texpresso/src/frontend/synctex.c
    vendor/texpresso/src/frontend/engine_tex.c
    compat/mupdf-shim/src/shim.c
    compat/puma-libc/compat.c
    src/aqx_xdv.c
    src/aqx_sync.c
    src/aqx_compile.c
    src/aqx_format.c
    src/aqx_log.c
    src/aqx_policy.c
"

OBJ_CFLAGS="-O2 -g -Wall -DAQX_PUMA=1 -Isrc -I$AQT_DIR/src -I$FW -Icompat/mupdf-shim/include"
AQT_CFLAGS="-O2 -g -Wall -DAQT_PUMA=1 -DAQT_EMBEDDED=1 -I$AQT_DIR/src -Isrc -I$FW -Icompat/mupdf-shim/include"
AQT_SRCS="
    AQTConfig.m
    AQTCompat.m
    AQTTheme.m
    AQTSession.m
    AQTTerminalView.m
    AQTEmbeddedTerminal.m
    AQTScreen.c
    AQTVT.c
"
OBJC_SRCS="
    src/main.m
    src/AQXCompat.m
    src/AQXAppDelegate.m
    src/AQXMainWindowController.m
    src/AQXPreviewView.m
    src/AQXEditorTextView.m
    src/AQXCompletionController.m
    src/AQXLineNumberRuler.m
    src/AQXErrorPanel.m
    src/AQXPreferencesController.m
"

CORE_OBJS=""
for f in $CORE_SRCS; do
    o="$OBJ/core_$(basename "$f" .c).o"
    echo "CC(core) $f"
    "$GCC" $CORE_CFLAGS -c "$ROOT/$f" -o "$o"
    CORE_OBJS="$CORE_OBJS $o"
done

OBJC_OBJS=""
for f in $OBJC_SRCS; do
    o="$OBJ/objc_$(basename "$f" .m).o"
    echo "CC(objc) $f"
    "$CC" $OBJ_CFLAGS -c "$ROOT/$f" -o "$o"
    OBJC_OBJS="$OBJC_OBJS $o"
done

AQT_OBJDIR="$OBJ/aqt"
mkdir -p "$AQT_OBJDIR"
AQT_OBJS=""
for f in $AQT_SRCS; do
    base=$(basename "$f")
    base=${base%.m}
    base=${base%.c}
    o="$AQT_OBJDIR/aqt_$base.o"
    echo "CC(aqt) $f"
    "$CC" $AQT_CFLAGS -c "$AQT_DIR/src/$f" -o "$o"
    AQT_OBJS="$AQT_OBJS $o"
done

echo "LD $APP/Contents/MacOS/AquaTeX"
"$CC" -o "$APP/Contents/MacOS/AquaTeX" $OBJC_OBJS $CORE_OBJS $AQT_OBJS "$FTLIB" \
    -framework Cocoa -framework Carbon -framework ApplicationServices -framework CoreFoundation -lm
# Mark the bundle as an app package for Classic/Puma Finder.
if [ -x /Developer/Tools/SetFile ]; then
    /Developer/Tools/SetFile -a B -t APPL -c '????' "$APP"
elif command -v SetFile >/dev/null 2>&1; then
    SetFile -a B -t APPL -c '????' "$APP"
fi
echo "Built $APP"
