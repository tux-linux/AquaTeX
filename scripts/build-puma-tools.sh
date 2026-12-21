#!/bin/sh
# build-puma-tools.sh -- compile the Puma GUI test helpers into build/puma-tools.
#
# Run on the Puma VM (uses the stock Apple Objective-C/Cocoa compiler for the
# framework links, and cc for the plain C helpers):
#   sh scripts/build-puma-tools.sh
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${AQX_PUMA_TOOLS_DIR:-$ROOT/build/puma-tools}
CC=${CC:-cc}
mkdir -p "$OUT"
for t in puma-capture puma-sendkeys puma-mouse puma-drag puma-move; do
    echo "CC(tool) tools/$t.c"
    "$CC" -O2 -o "$OUT/$t" "$ROOT/tools/$t.c" \
        -framework Carbon -framework ApplicationServices -framework CoreFoundation
done
echo "Built Puma tools in $OUT"
