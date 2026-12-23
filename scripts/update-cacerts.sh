#!/bin/sh
# update-cacerts.sh -- maintain the bundled CA root bundle.
#
# The CA bundle is cached in assets/certs/cacert.pem with a timestamp in
# assets/certs/cacert.stamp.  It is refreshed when older than
# AQX_CACERT_MAX_AGE_DAYS (default 30) or with --force; deploy-ppc.sh runs it
# with --force so every deployment gets a freshly downloaded bundle (falling
# back to the cached one if the network is unavailable).
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIR="$ROOT/assets/certs"
CERT="$DIR/cacert.pem"
STAMP="$DIR/cacert.stamp"
MAX_AGE_DAYS=${AQX_CACERT_MAX_AGE_DAYS:-30}
URL=${AQX_CACERT_URL:-https://curl.se/ca/cacert.pem}
FORCE=0
CHECK_ONLY=0

for arg in "$@"; do
    case "$arg" in
        --force) FORCE=1 ;;
        --check) CHECK_ONLY=1 ;;
        -h|--help)
            sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "error: unknown argument: $arg" >&2; exit 2 ;;
    esac
done

valid_bundle() {
    [ -f "$1" ] && [ "$(grep -c '^-----BEGIN CERTIFICATE-----' "$1" || true)" -ge 50 ] && \
        grep -q '^-----END CERTIFICATE-----' "$1"
}

age_days() {
    if [ ! -f "$STAMP" ]; then echo 999999; return; fi
    now=$(date +%s)
    then=$(cat "$STAMP" 2>/dev/null || echo 0)
    case "$then" in ''|*[!0-9]*) then=0 ;; esac
    echo $(( (now - then) / 86400 ))
}

is_fresh() {
    valid_bundle "$CERT" && [ "$(age_days)" -lt "$MAX_AGE_DAYS" ]
}

if [ "$CHECK_ONLY" = "1" ]; then
    if is_fresh; then
        echo "CA bundle is fresh ($(grep -c '^-----BEGIN CERTIFICATE-----' "$CERT") certificates)"
        exit 0
    fi
    echo "CA bundle needs refresh"
    exit 1
fi

if [ "$FORCE" != "1" ] && is_fresh; then
    echo "CA bundle is fresh ($(grep -c '^-----BEGIN CERTIFICATE-----' "$CERT") certificates)"
    exit 0
fi

mkdir -p "$DIR"
TMP="$CERT.tmp.$$"
rm -f "$TMP"
if command -v curl >/dev/null 2>&1 && \
   curl -fsSL --connect-timeout 20 --max-time 60 -o "$TMP" "$URL"; then
    if valid_bundle "$TMP"; then
        mv "$TMP" "$CERT"
        date +%s > "$STAMP"
        echo "updated CA bundle: $(grep -c '^-----BEGIN CERTIFICATE-----' "$CERT") certificates"
        exit 0
    fi
    echo "warning: downloaded CA bundle failed validation" >&2
else
    echo "warning: could not download CA bundle from $URL" >&2
fi
rm -f "$TMP"
if valid_bundle "$CERT"; then
    echo "keeping cached CA bundle ($(grep -c '^-----BEGIN CERTIFICATE-----' "$CERT") certificates)" >&2
    exit 0
fi
echo "error: no valid CA bundle at $CERT and download failed" >&2
exit 1
