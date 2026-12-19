#!/bin/bash
# install-tex-deps.sh -- make a TeX Live installation able to compile a document.
#
# Usage:
#   scripts/install-tex-deps.sh /path/to/document.tex [max-iterations]
#
# Requires a TeX Live installation with xelatex and tlmgr on PATH (or in
# $HOME/texlive/2026/bin/universal-darwin). The script repeatedly runs
#   xelatex -interaction=nonstopmode -halt-on-error -recorder document.tex
# and, for every "File `X' not found" error, finds the TeX Live package that
# owns X with `tlmgr search --global --file` and installs it. It stops when
# xelatex reports no missing files.
#
# Not handled automatically (install manually, then rerun):
#   - missing package *options*, e.g. babel's `french`:
#       tlmgr install babel-french
#   - packages not in TeX Live (e.g. sagetex was removed from TL 2026;
#     get it from CTAN and put it in TEXMFHOME)
#   - missing commercial fonts (e.g. MinionPro)
#
# Everything installed lives in the TeX Live tree; nothing is written next to
# the document except xelatex's normal aux/log/pdf/fls files.

set -u
DOC=${1:?usage: install-tex-deps.sh document.tex [max-iterations]}
MAX=${2:-120}
DIR=$(cd "$(dirname "$DOC")" && pwd)
BASE=$(basename "$DOC")
NAME=${BASE%.tex}

if ! command -v xelatex >/dev/null 2>&1; then
    PATH=$HOME/texlive/2026/bin/universal-darwin:$PATH
    export PATH
fi

cd "$DIR" || exit 1
for i in $(seq 1 "$MAX"); do
    xelatex -interaction=nonstopmode -halt-on-error -recorder "$BASE" > "$NAME.run.log" 2>&1
    rc=$?
    missing=$(grep -o "File \`[^']*' not found" "$NAME.run.log" | sed "s/File \`//; s/' not found//" | sort -u)
    if [ -z "$missing" ]; then
        echo "iteration $i: no missing files (xelatex rc=$rc)"
        break
    fi
    echo "iteration $i missing: $missing"
    for f in $missing; do
        base=$(basename "$f")
        pkg=$(tlmgr search --global --file "/$base" 2>/dev/null |
              sed -n 's/^\([A-Za-z0-9._-]*\):$/\1/p' | head -1)
        if [ -z "$pkg" ]; then
            echo "  no TeX Live package owns $base (install manually)"
        else
            echo "  installing $pkg for $base"
            tlmgr install "$pkg" >> "$NAME.tlmgr.log" 2>&1
        fi
    done
done
