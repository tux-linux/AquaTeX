#!/bin/sh
# regen-lsr.sh -- regenerate the ls-R database of a texmf tree.
# Usage: scripts/regen-lsr.sh /path/to/texmf
#
# ls-R format (as expected by kpathsea and TeXpresso's provider):
#   ./relative/dir:
#   filename
set -e
DIR=${1:?usage: regen-lsr.sh texmf-dir}
cd "$DIR"
find . \( -name 'PaxHeader' -o -name '._*' \) -prune -o -type f ! -name 'ls-R' -print | sed 's|^\./||' | sort |
    awk -F/ '{
        n = NF; dir = "";
        for (i = 1; i < n; i++) dir = dir (i > 1 ? "/" : "") $i;
        if (dir != cur) { print "./" dir ":"; cur = dir }
        print $n;
    }' > ls-R.new
mv ls-R.new ls-R
echo "ls-R entries: $(grep -vc ':$' ls-R)"
