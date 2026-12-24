#!/bin/sh
# Build and run the Puma regression tests from the current source tree.
# Usage: sh tests/run_tests.sh
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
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
PKG_PREFIX=${AQX_PKG_PREFIX:-$HOME/Development/aqx/pkg-deps}
PKG_LIBS="$PKG_PREFIX/lib/liblzma.a $PKG_PREFIX/lib/libz.a"

if [ ! -x "$GCC" ]; then
    echo "missing GCC toolchain at $GCC (set AQX_TOOLCHAIN/AQX_GCC)" >&2
    exit 1
fi
if [ ! -f "$FTLIB" ]; then
    echo "missing FreeType archive at $FTLIB (set AQX_GNUPREFIX)" >&2
    exit 1
fi

mkdir -p "$FW"
for h in /System/Library/Frameworks/*.framework/Headers \
         /System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/*.framework/Headers \
         /System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/*.framework/Headers
do
    [ -d "$h" ] || continue
    name=$(basename "$(dirname "$h")" .framework)
    ln -sfn "$h" "$FW/$name"
done

OUT="$ROOT/build/test-obj"
rm -rf "$OUT"
mkdir -p "$OUT"

CFLAGS="-w -std=gnu99 -D__APPLE_CC__=1 -DAQX_PUMA=1 -DAQX_HEADLESS=1 -O2 -g -I$FW \
    -I$ROOT/compat/mupdf-shim/include \
    -I$ROOT/vendor/texpresso/src/include \
    -I$ROOT/vendor/texpresso/src/dvi \
    -I$ROOT/vendor/texpresso/src/frontend \
    -I$ROOT/src -I$FTINC -I$PKG_PREFIX/include -D_DARWIN_C_SOURCE"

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
    src/aqx_cache.c
    src/aqx_tlpdb.c
    src/aqx_pkg.c
"

CORE_OBJS=""
for f in $CORE_SRCS; do
    o="$OUT/core_$(basename "$f" .c).o"
    echo "CC(test core) $f"
    "$GCC" $CFLAGS -c "$ROOT/$f" -o "$o"
    CORE_OBJS="$CORE_OBJS $o"
done

echo "CC(test) tests/test_synctex.c"
"$GCC" $CFLAGS -c "$ROOT/tests/test_synctex.c" -o "$OUT/test_synctex.o"
"$CC" -o "$OUT/test_synctex" "$OUT/test_synctex.o" \
    "$OUT/core_aqx_sync.o" "$OUT/core_synctex.o" "$OUT/core_shim.o" \
    "$OUT/core_myabort.o" "$FTLIB" \
    -framework ApplicationServices -framework CoreFoundation -lm

echo "CC(test) tests/test_compile_synctex.c"
"$GCC" $CFLAGS -c "$ROOT/tests/test_compile_synctex.c" -o "$OUT/test_compile_synctex.o"
"$CC" -o "$OUT/test_compile_synctex" "$OUT/test_compile_synctex.o" \
    $CORE_OBJS "$FTLIB" $PKG_LIBS \
    -framework ApplicationServices -framework CoreFoundation -lm

echo "CC(test) tests/test_sync_align.c"
"$GCC" $CFLAGS -c "$ROOT/tests/test_sync_align.c" -o "$OUT/test_sync_align.o"
"$CC" -o "$OUT/test_sync_align" "$OUT/test_sync_align.o" \
    $CORE_OBJS "$FTLIB" $PKG_LIBS \
    -framework ApplicationServices -framework CoreFoundation -lm

echo "CC(test) tests/test_sync_lists_math.c"
"$GCC" $CFLAGS -c "$ROOT/tests/test_sync_lists_math.c" -o "$OUT/test_sync_lists_math.o"
"$CC" -o "$OUT/test_sync_lists_math" "$OUT/test_sync_lists_math.o" \
    $CORE_OBJS "$FTLIB" $PKG_LIBS \
    -framework ApplicationServices -framework CoreFoundation -lm

echo "CC(test) tests/test_policy.c"
"$GCC" $CFLAGS -c "$ROOT/tests/test_policy.c" -o "$OUT/test_policy.o"
"$CC" -o "$OUT/test_policy" "$OUT/test_policy.o" "$OUT/core_aqx_policy.o" -lm

echo "CC(test) tools/editor-c-test.c"
"$GCC" $CFLAGS -c "$ROOT/tools/editor-c-test.c" -o "$OUT/test_editor_c.o"
"$CC" -o "$OUT/test_editor_c" "$OUT/test_editor_c.o" \
    "$OUT/core_aqx_format.o" "$OUT/core_aqx_log.o" -lm

echo "CC(test) tests/test_engine_crash.c"
"$GCC" $CFLAGS -c "$ROOT/tests/test_engine_crash.c" -o "$OUT/test_engine_crash.o"
"$CC" -o "$OUT/test_engine_crash" "$OUT/test_engine_crash.o" \
    $CORE_OBJS "$FTLIB" $PKG_LIBS \
    -framework ApplicationServices -framework CoreFoundation -lm

echo "CC(test) tests/test_pkg_core.c"
"$GCC" $CFLAGS -c "$ROOT/tests/test_pkg_core.c" -o "$OUT/test_pkg_core.o"
"$CC" -o "$OUT/test_pkg_core" "$OUT/test_pkg_core.o" \
    "$OUT/core_aqx_tlpdb.o" "$OUT/core_aqx_pkg.o" "$OUT/core_aqx_cache.o" \
    "$PKG_PREFIX/lib/liblzma.a" "$PKG_PREFIX/lib/libz.a" -lm

echo "== policy unit test =="
"$OUT/test_policy"

echo "== package core test =="
"$OUT/test_pkg_core"

echo "== engine crash recovery test =="
"$OUT/test_engine_crash"

echo "== synctex unit test =="
"$OUT/test_synctex"

echo "== editor core test =="
"$OUT/test_editor_c"

ENGINE=${AQX_ENGINE:-$HOME/Development/aqx/builds/texpresso-xetex-2026-12-19}
TEXMF=${AQX_TEXMF:-$HOME/Development/aqx/texmf}
if [ -x "$ENGINE" ] && [ -d "$TEXMF" ]; then
    TMP=/tmp/aqx-tests-$$
    rm -rf "$TMP"
    mkdir -p "$TMP"
    cat > "$TMP/multi.tex" <<'TEX'
\documentclass{article}
\begin{document}
First page alpha.
\newpage
Second page beta.
\newpage
Third page gamma.
\end{document}
TEX
    echo "== compile/synctex integration test =="
    "$OUT/test_compile_synctex" "$ENGINE" "$TMP/multi.tex" "$TEXMF"
    cat > "$TMP/align.tex" <<'TEX'
\documentclass{article}
\usepackage{amsmath}
\begin{document}
\begin{align*}
a &= b\\
c &= d\\
e &= f
\end{align*}
trailing text
\newpage
\section{Page Two}
Second page text.
\end{document}
TEX
    echo "== align SyncTeX source mapping test =="
    "$OUT/test_sync_align" "$ENGINE" "$TMP/align.tex" "$TEXMF"
    cat > "$TMP/lists_math.tex" <<'TEX'
\documentclass{article}
\usepackage{amsmath}
\begin{document}
Before list.
\begin{enumerate}
  \item First item text
  \item Second item text
  \item Third item text
\end{enumerate}
After list.
\[
  a^2 + b^2 = c^2
\]
After display.
\begin{itemize}
  \item Alpha item
  \item Beta item
\end{itemize}
\[
  E = mc^2
\]
End text.
\begin{description}
  \item[Term one] First description
  \item[Term two] Second description
\end{description}
Final text.
\newpage
\section{Page Two}
Second page paragraph.
\[
  x = y
\]
\begin{itemize}
  \item Page two item
\end{itemize}
Page two trailing text.


\end{document}
TEX
    echo "== list/math SyncTeX source mapping test =="
    "$OUT/test_sync_lists_math" "$ENGINE" "$TMP/lists_math.tex" "$TEXMF"
    rm -rf "$TMP"
else
    echo "SKIP compile/synctex integration test: engine/texmf not found"
    echo "  set AQX_ENGINE and AQX_TEXMF to enable it"
fi
