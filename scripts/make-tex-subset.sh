#!/bin/bash
# make-tex-subset.sh -- copy the TeX files actually used by a document into a
# small self-contained texmf tree with an ls-R database.
#
# Usage:
#   scripts/make-tex-subset.sh <document.fls> <texmf-dist-root> <output-texmf> \
#       [extra-relative-file ...]
#
# <document.fls>      recorder file from `xelatex -recorder document.tex`
# <texmf-dist-root>   e.g. $HOME/texlive/2026/texmf-dist
# <output-texmf>      output tree root (its ls-R is generated at the end)
# extra files         paths relative to <texmf-dist-root>, for files or
#                     directories that are not read at compile time but are
#                     needed later, e.g.
#                       tex/latex/tex-ini-files/xelatex.ini
#                       fonts/opentype/public/lm
#
# To expand the subset: add packages to the TeX installation, recompile the
# document with -recorder, and rerun this script.

set -eu
FLS=${1:?usage: make-tex-subset.sh document.fls texmf-dist out-texmf [extra...]}
TLROOT=${2:?}
OUT=${3:?}
shift 3

mkdir -p "$OUT"

# Unique input files under texmf-dist (format files under texmf-var are
# excluded: TeXpresso generates its own format).
grep '^INPUT ' "$FLS" | sed 's/^INPUT //' |
    grep "^$TLROOT/" | sort -u > /tmp/aqx-subset-files.$$

for rel in "$@"; do
    if [ -d "$TLROOT/$rel" ]; then
        find "$TLROOT/$rel" -type f >> /tmp/aqx-subset-files.$$
    else
        echo "$TLROOT/$rel" >> /tmp/aqx-subset-files.$$
    fi
done

sort -u /tmp/aqx-subset-files.$$ | while IFS= read -r f; do
    [ -f "$f" ] || { echo "missing: $f" >&2; continue; }
    rel=${f#"$TLROOT"/}
    case "$(basename "$f")" in
        ._*|PaxHeader) continue ;;
    esac
    mkdir -p "$OUT/$(dirname "$rel")"
    cp -p "$f" "$OUT/$rel"
done
rm -f /tmp/aqx-subset-files.$$

# ls-R in the format TeX's kpathsea and TeXpresso's provider expect:
#   ./relative/dir:
#   filename
cd "$OUT"
find . -type f ! -name 'ls-R' ! -name '._*' | sed 's|^\./||' | sort |
    awk -F/ '{
        n = NF; dir = "";
        for (i = 1; i < n; i++) dir = dir (i > 1 ? "/" : "") $i;
        if (dir != cur) { print "./" dir ":"; cur = dir }
        print $n;
    }' > ls-R

echo "subset files: $(grep -vc ':$' ls-R)"
echo "subset size:  $(du -sk "$OUT" | awk '{print $1 " KB"}')"
echo "wrote $OUT/ls-R"
