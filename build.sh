#!/bin/sh
# build.sh -- build AquaTeX for Mac OS X 10.1 Puma or 10.4 Tiger (PowerPC).
#
# On Puma the core C sources use GCC 3.3.6 (because the TeXpresso DVI
# interpreter needs C99), while the Cocoa/Objective-C shell and final link
# use Puma's stock Apple compiler and frameworks.  On Tiger the same target
# uses Tiger's system GCC 4.0.1 and the 10.4u SDK; FreeType can come from the
# staged toolchain or /usr/X11R6.
set -e

cd "$(dirname "$0")"
ROOT=$(pwd)
TARGET=${1:-10.1}
case "$TARGET" in
    10.1|10.1.5|puma) TARGET=10.1 ;;
    10.4|10.4u|tiger) TARGET=10.4 ;;
    *)
        echo "usage: $0 [10.1|10.4]" >&2
        exit 2
        ;;
esac

APP=build/AquaTeX.app
OBJ=build/obj
TC=${AQX_TOOLCHAIN:-$HOME/Development/aqx/toolchain}
GCC=${AQX_GCC:-$TC/bin/gcc}
CC=${CC:-cc}
if [ -z "$AQX_GNUPREFIX" ]; then
    if [ -f /tmp/aqx-prefix/lib/libfreetype.a ]; then
        AQX_GNUPREFIX=/tmp/aqx-prefix
    elif [ -f "$HOME/Development/aqx/toolchain/lib/libfreetype.a" ]; then
        AQX_GNUPREFIX="$HOME/Development/aqx/toolchain"
    elif [ "$TARGET" = "10.4" ] && [ -f /usr/X11R6/lib/libfreetype.a ]; then
        AQX_GNUPREFIX=/usr/X11R6
    else
        AQX_GNUPREFIX=/tmp/aqx-prefix
    fi
fi
FT=$AQX_GNUPREFIX
FTINC=$FT/include/freetype2
FTLIB=$FT/lib/libfreetype.a
FW=${AQX_FRAMEWORKS_DIR:-/tmp/aqx-frameworks}
PKG_PREFIX=${AQX_PKG_PREFIX:-$HOME/Development/aqx/pkg-deps}
for lib in libssl.a libcrypto.a liblzma.a libz.a; do
    if [ ! -f "$PKG_PREFIX/lib/$lib" ]; then
        echo "error: native package dependency archive missing: $PKG_PREFIX/lib/$lib" >&2
        echo "Run: sh scripts/build-pkg-deps.sh --target ... --host ..." >&2
        exit 1
    fi
done
# Archive symbol indexes copied across hosts with unusual/pre-1970 clocks
# (e.g. the G3's 1958 clock) can look stale to 10.1's old ld; refresh them.
RANLIB_BIN=/usr/bin/ranlib
if [ ! -x "$RANLIB_BIN" ]; then RANLIB_BIN=ranlib; fi
for lib in libssl.a libcrypto.a liblzma.a libz.a; do
    "$RANLIB_BIN" "$PKG_PREFIX/lib/$lib" 2>/dev/null || true
done
PKG_INC="-I$PKG_PREFIX/include"
PKG_LIBS="$PKG_PREFIX/lib/libssl.a $PKG_PREFIX/lib/libcrypto.a $PKG_PREFIX/lib/liblzma.a $PKG_PREFIX/lib/libz.a"

SDK=""
SDK_FLAGS=""
CORE_CC=$GCC
if [ "$TARGET" = "10.4" ]; then
    SDK=${AQX_SDK:-/Developer/SDKs/MacOSX10.4u.sdk}
    if [ ! -d "$SDK" ]; then
        echo "error: Mac OS X 10.4u SDK not found at $SDK (set AQX_SDK)" >&2
        exit 1
    fi
    SDK_FLAGS="-isysroot $SDK -mmacosx-version-min=10.4"
    CORE_CC=${AQX_CORE_CC:-$CC}
else
    if [ ! -x "$GCC" ]; then
        echo "error: GCC 3.3.6 not found at $GCC (set AQX_GCC)" >&2
        exit 1
    fi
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

if [ -f assets/icon/AquaTeX.svg ] && command -v sips >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    sh scripts/build-icon.sh >/dev/null
fi
if [ ! -f assets/icon/AquaTeX.icns ]; then
    echo "error: assets/icon/AquaTeX.icns missing (run scripts/build-icon.sh on macOS)" >&2
    exit 1
fi

rm -rf "$APP" "$OBJ"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OBJ"

cp Info.plist "$APP/Contents/Info.plist"
cp -p assets/icon/AquaTeX.icns "$APP/Contents/Resources/AquaTeX.icns"
if [ -f assets/certs/cacert.pem ]; then
    cp -p assets/certs/cacert.pem "$APP/Contents/Resources/cacert.pem"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [ "$TARGET" = "10.4" ]; then
    CORE_CFLAGS="-w -std=gnu99 -DAQX_PUMA=1 -DAQX_HEADLESS=1 -O2 -g $SDK_FLAGS -I$FW \
        -I$ROOT/compat/mupdf-shim/include \
        -I$ROOT/vendor/texpresso/src/include \
        -I$ROOT/vendor/texpresso/src/dvi \
        -I$ROOT/vendor/texpresso/src/frontend \
        -I$ROOT/src -I$FTINC $PKG_INC -D_DARWIN_C_SOURCE"
else
    CORE_CFLAGS="-w -std=gnu99 -D__APPLE_CC__=1 -DAQX_PUMA=1 -DAQX_HEADLESS=1 -O2 -g -I$FW \
        -I$ROOT/compat/mupdf-shim/include \
        -I$ROOT/vendor/texpresso/src/include \
        -I$ROOT/vendor/texpresso/src/dvi \
        -I$ROOT/vendor/texpresso/src/frontend \
        -I$ROOT/src -I$FTINC $PKG_INC -D_DARWIN_C_SOURCE"
fi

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
    src/aqx_xdv.c
    src/aqx_sync.c
    src/aqx_compile.c
    src/aqx_format.c
    src/aqx_log.c
    src/aqx_policy.c
    src/aqx_cache.c
    src/aqx_tlpdb.c
    src/aqx_pkg.c
    src/aqx_http.c
"
if [ "$TARGET" = "10.1" ]; then
    CORE_SRCS="$CORE_SRCS
    compat/puma-libc/compat.c"
fi

DEBUG_FLAGS=""
if [ "${AQX_PKG_DEBUG:-0}" = "1" ]; then DEBUG_FLAGS="-DAQX_PKG_DEBUG"; fi
if [ "$TARGET" = "10.4" ]; then
    OBJ_CFLAGS="-O2 -g -Wall $DEBUG_FLAGS $SDK_FLAGS -Isrc -I$AQT_DIR/src -I$FW -Icompat/mupdf-shim/include"
    AQT_CFLAGS="-O2 -g -Wall -DAQT_EMBEDDED=1 $SDK_FLAGS -I$AQT_DIR/src -Isrc -I$FW -Icompat/mupdf-shim/include"
else
    OBJ_CFLAGS="-O2 -g -Wall $DEBUG_FLAGS -DAQX_PUMA=1 -Isrc -I$AQT_DIR/src -I$FW -Icompat/mupdf-shim/include"
    AQT_CFLAGS="-O2 -g -Wall -DAQT_PUMA=1 -DAQT_EMBEDDED=1 -I$AQT_DIR/src -Isrc -I$FW -Icompat/mupdf-shim/include"
fi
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
    src/AQXPackagePanel.m
    src/AQXProgressSheet.m
"

CORE_OBJS=""
for f in $CORE_SRCS; do
    o="$OBJ/core_$(basename "$f" .c).o"
    echo "CC(core) $f"
    "$CORE_CC" $CORE_CFLAGS -c "$ROOT/$f" -o "$o"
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
"$CC" $SDK_FLAGS -o "$APP/Contents/MacOS/AquaTeX" $OBJC_OBJS $CORE_OBJS $AQT_OBJS "$FTLIB" $PKG_LIBS \
    -framework Cocoa -framework Carbon -framework ApplicationServices -framework CoreFoundation -lpthread -lm
# Mark the bundle as an app package for Classic/Puma Finder.
if [ -x /Developer/Tools/SetFile ]; then
    /Developer/Tools/SetFile -a B -t APPL -c '????' "$APP"
elif command -v SetFile >/dev/null 2>&1; then
    SetFile -a B -t APPL -c '????' "$APP"
fi
echo "Built $APP"
