#!/bin/sh
# build-pkg-deps.sh -- fetch and build the static native package-manager
# dependencies (LibreSSL, zlib, xz/liblzma) on PowerPC build hosts.
#
# Sources are pinned, verified and cached under build/pkg-deps-cache/ on the
# modern host (ignored by git).  Binaries are built on the target Puma/Tiger
# machine and installed under ~/Development/aqx/pkg-deps; no prebuilt binaries
# or archives are committed to the repository.  After a successful build (or
# when an existing target already has a matching cache) the result is saved to
# build/pkg-deps-artifacts/ on the modern host, keyed by target + versions; a
# fresh target restores that artifact instead of recompiling LibreSSL.  The
# AquaTerm Puma LibreSSL compatibility patch and license texts are kept as
# source in tools/pkg/.
#
# Usage:
#   sh scripts/build-pkg-deps.sh --target puma --host nicolas@192.168.64.2
#   AQX_SSH_PASS=a sh scripts/build-pkg-deps.sh --target tiger \
#       --host nicolas@192.168.1.32 --ssh-opts "-S /tmp/tiger2.sock ..."
#   sh scripts/build-pkg-deps.sh --target all --force
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CACHE=${AQX_PKGDEPS_CACHE:-$ROOT/build/pkg-deps-cache}
LIBRESSL_VERSION=4.4.1
LIBRESSL_SHA256=290cdf1b53c086255dc302f118b98602a444e9ae6d11e9bfdd8c9b1b60aa3a22
LIBRESSL_URL=http://ftp.openbsd.org/pub/OpenBSD/LibreSSL
ZLIB_VERSION=1.3.1
ZLIB_SHA256=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23
ZLIB_URL=https://zlib.net/fossils/zlib-1.3.1.tar.gz
XZ_VERSION=5.6.4
XZ_SHA256=269e3f2e512cbd3314849982014dc199a7b2148cf5c91cedc6db629acdf5e09b
XZ_URL=https://tukaani.org/xz/xz-5.6.4.tar.gz

TARGET=all
HOST=
SSH_OPTS=${AQX_SSH_OPTS:-}
FORCE=0
JOBS=1

usage() {
    sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --target) TARGET=$2; shift ;;
        --target=*) TARGET=${1#--target=} ;;
        --host) HOST=$2; shift ;;
        --host=*) HOST=${1#--host=} ;;
        --ssh-opts) SSH_OPTS=$2; shift ;;
        --ssh-opts=*) SSH_OPTS=${1#--ssh-opts=} ;;
        --jobs) JOBS=$2; shift ;;
        --jobs=*) JOBS=${1#--jobs=} ;;
        --force) FORCE=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done
case "$TARGET" in puma|tiger|all) ;; *) echo "error: --target must be puma, tiger or all" >&2; exit 2 ;; esac
[ -n "$HOST" ] || { echo "error: --host is required" >&2; exit 2; }

sha256_file() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        openssl dgst -sha256 "$1" | awk '{print $NF}'
    fi
}

fetch() {
    url=$1; dest=$2; want=$3
    mkdir -p "$(dirname "$dest")"
    if [ -f "$dest" ] && [ "$(sha256_file "$dest")" = "$want" ]; then
        return 0
    fi
    rm -f "$dest.tmp"
    echo "fetching $url"
    curl -fsSL --retry 3 -o "$dest.tmp" "$url"
    got=$(sha256_file "$dest.tmp")
    if [ "$got" != "$want" ]; then
        rm -f "$dest.tmp"
        echo "error: checksum mismatch for $url" >&2
        echo "  expected $want" >&2
        echo "  got      $got" >&2
        exit 1
    fi
    mv "$dest.tmp" "$dest"
}

LIBRESSL_TGZ="$CACHE/libressl-$LIBRESSL_VERSION.tar.gz"
ZLIB_TGZ="$CACHE/zlib-$ZLIB_VERSION.tar.gz"
XZ_TGZ="$CACHE/xz-$XZ_VERSION.tar.gz"
fetch "$LIBRESSL_URL/libressl-$LIBRESSL_VERSION.tar.gz" "$LIBRESSL_TGZ" "$LIBRESSL_SHA256"
fetch "$ZLIB_URL" "$ZLIB_TGZ" "$ZLIB_SHA256"
fetch "$XZ_URL" "$XZ_TGZ" "$XZ_SHA256"

MARKER="libressl-$LIBRESSL_VERSION zlib-$ZLIB_VERSION xz-$XZ_VERSION v1"

TARGET_KEY=$TARGET
case "$TARGET" in
    10.1) TARGET_KEY=puma ;;
    10.4) TARGET_KEY=tiger ;;
esac
CACHE_VERSION="libressl-$LIBRESSL_VERSION-zlib-$ZLIB_VERSION-xz-$XZ_VERSION-v1"
ART_CACHE=${AQX_PKGDEPS_ARTIFACTS:-$ROOT/build/pkg-deps-artifacts}
ARTIFACT="$ART_CACHE/${TARGET_KEY}-${CACHE_VERSION}.tar.gz"
WORK=/tmp/aqx-pkgdeps-build

# Upload/download helpers through ssh (old scp is flaky).
upload() {
    ssh $SSH_OPTS "$HOST" "cat > '$2'" < "$1"
}
download() {
    ssh $SSH_OPTS "$HOST" "cat '$1'" > "$2"
}

remote_has_deps() {
    ssh $SSH_OPTS "$HOST" "test -f \"\$HOME/Development/aqx/pkg-deps/.complete\" && grep -qxF '$MARKER' \"\$HOME/Development/aqx/pkg-deps/.complete\" && test -f \"\$HOME/Development/aqx/pkg-deps/lib/libssl.a\" && test -f \"\$HOME/Development/aqx/pkg-deps/lib/libcrypto.a\" && test -f \"\$HOME/Development/aqx/pkg-deps/lib/libz.a\" && test -f \"\$HOME/Development/aqx/pkg-deps/lib/liblzma.a\"" >/dev/null 2>&1
}

artifact_valid() {
    f=$1
    [ -s "$f" ] || return 1
    tar tzf "$f" 2>/dev/null | grep -q '^pkg-deps/.complete$' || return 1
    tar tzf "$f" 2>/dev/null | grep -q '^pkg-deps/lib/libssl.a$' || return 1
    tar tzf "$f" 2>/dev/null | grep -q '^pkg-deps/lib/libcrypto.a$' || return 1
    tar tzf "$f" 2>/dev/null | grep -q '^pkg-deps/lib/libz.a$' || return 1
    tar tzf "$f" 2>/dev/null | grep -q '^pkg-deps/lib/liblzma.a$' || return 1
    tar -xOzf "$f" pkg-deps/.complete 2>/dev/null | grep -qxF "$MARKER" || return 1
    return 0
}

remote_pack_deps() {
    ssh $SSH_OPTS "$HOST" "rm -f /tmp/aqx-pkg-deps-artifact.tgz; cd \"\$HOME/Development/aqx\" && env COPYFILE_DISABLE=1 COPY_EXTENDED_ATTRIBUTES_DISABLE=1 tar czf /tmp/aqx-pkg-deps-artifact.tgz pkg-deps" >/dev/null 2>&1
}

# Download the remote pkg-deps tree into the local host-side artifact cache.
cache_remote_deps() {
    mkdir -p "$ART_CACHE"
    tmp="$ARTIFACT.tmp.$$"
    rm -f "$tmp"
    if remote_pack_deps && download /tmp/aqx-pkg-deps-artifact.tgz "$tmp" && artifact_valid "$tmp"; then
        mv "$tmp" "$ARTIFACT"
        echo "cached host artifact: $ARTIFACT"
        ssh $SSH_OPTS "$HOST" "rm -f /tmp/aqx-pkg-deps-artifact.tgz" >/dev/null 2>&1 || true
        return 0
    fi
    rm -f "$tmp"
    ssh $SSH_OPTS "$HOST" "rm -f /tmp/aqx-pkg-deps-artifact.tgz" >/dev/null 2>&1 || true
    return 1
}

if [ "$FORCE" != "1" ]; then
    if remote_has_deps; then
        echo "pkg-deps already built on $HOST ($MARKER)"
        if [ ! -f "$ARTIFACT" ]; then
            echo "populating host artifact cache from $HOST..."
            cache_remote_deps || echo "warning: could not cache pkg-deps artifact" >&2
        else
            echo "using host artifact cache: $ARTIFACT"
        fi
        exit 0
    fi
    if [ -f "$ARTIFACT" ]; then
        if artifact_valid "$ARTIFACT"; then
            echo "== restoring cached pkg-deps from $ARTIFACT =="
            upload "$ARTIFACT" /tmp/aqx-pkg-deps-artifact.tgz
            if ssh $SSH_OPTS "$HOST" "rm -rf \"\$HOME/Development/aqx/pkg-deps\" && mkdir -p \"\$HOME/Development/aqx\" && tar xzf /tmp/aqx-pkg-deps-artifact.tgz -C \"\$HOME/Development/aqx\" && /usr/bin/ranlib \"\$HOME/Development/aqx/pkg-deps/lib/libssl.a\" && /usr/bin/ranlib \"\$HOME/Development/aqx/pkg-deps/lib/libcrypto.a\" && /usr/bin/ranlib \"\$HOME/Development/aqx/pkg-deps/lib/libz.a\" && /usr/bin/ranlib \"\$HOME/Development/aqx/pkg-deps/lib/liblzma.a\"" >/dev/null 2>&1 && remote_has_deps; then
                echo "restored pkg-deps from host artifact cache"
                ssh $SSH_OPTS "$HOST" "rm -f /tmp/aqx-pkg-deps-artifact.tgz" >/dev/null 2>&1 || true
                exit 0
            fi
            echo "warning: cached artifact restore failed; rebuilding from source" >&2
            ssh $SSH_OPTS "$HOST" "rm -f /tmp/aqx-pkg-deps-artifact.tgz" >/dev/null 2>&1 || true
        else
            echo "warning: invalid host artifact cache; removing and rebuilding" >&2
            rm -f "$ARTIFACT"
        fi
    fi
fi
ssh $SSH_OPTS "$HOST" "rm -rf '$WORK' && mkdir -p '$WORK/compat/libkern' '$WORK/deps'"
upload "$LIBRESSL_TGZ" "$WORK/libressl-$LIBRESSL_VERSION.tar.gz"
upload "$ZLIB_TGZ" "$WORK/zlib-$ZLIB_VERSION.tar.gz"
upload "$XZ_TGZ" "$WORK/xz-$XZ_VERSION.tar.gz"
upload "$ROOT/tools/pkg/puma/patch-libressl.sh" "$WORK/compat/patch-libressl.sh"
upload "$ROOT/tools/pkg/puma/getentropy_osx.c" "$WORK/compat/getentropy_osx.c"
upload "$ROOT/tools/pkg/puma/libkern/OSByteOrder.h" "$WORK/compat/libkern/OSByteOrder.h"

echo "== building pkg-deps on $HOST ($TARGET) =="
ssh $SSH_OPTS "$HOST" sh <<REMOTE
set -e
WORK=$WORK
JOBS=$JOBS
OS_MAJOR=\`uname -r | cut -d. -f1\`
TARGET=$TARGET
if [ "\$TARGET" = "auto" ]; then TARGET=10.1; [ "\$OS_MAJOR" = "8" ] && TARGET=10.4; fi
if [ "\$TARGET" = "puma" ]; then TARGET=10.1; fi
if [ "\$TARGET" = "tiger" ]; then TARGET=10.4; fi
if [ "\$TARGET" = "10.1" ]; then
    TC="\$HOME/Development/aqx/toolchain"
    if [ ! -x "\$TC/bin/gcc" ]; then echo "error: Puma toolchain missing" >&2; exit 1; fi
    export PATH="\$TC/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    CC="\$TC/bin/gcc"
    AR=/usr/bin/ar
    RANLIB=/usr/bin/ranlib
    EXTRA_CFLAGS=""
    EXTRA_LDFLAGS=""
else
    if [ "\$OS_MAJOR" != "8" ]; then echo "error: Tiger deps must be built on Tiger" >&2; exit 1; fi
    export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
    CC=/usr/bin/cc
    AR=/usr/bin/ar
    RANLIB=/usr/bin/ranlib
    EXTRA_CFLAGS=""
    EXTRA_LDFLAGS=""
fi
cd "\$WORK"
rm -rf deps && mkdir -p deps

echo "-- zlib --"
tar xzf "zlib-1.3.1.tar.gz"
cd zlib-1.3.1
CC="\$CC" AR="\$AR" RANLIB="\$RANLIB" CFLAGS="-O2 \$EXTRA_CFLAGS" \\
    ./configure --static --prefix="\$WORK/deps" > "\$WORK/zlib.log" 2>&1 || {
        tail -80 "\$WORK/zlib.log"; exit 1; }
make -j"\$JOBS" >> "\$WORK/zlib.log" 2>&1 || { tail -80 "\$WORK/zlib.log"; exit 1; }
make install >> "\$WORK/zlib.log" 2>&1 || { tail -80 "\$WORK/zlib.log"; exit 1; }

echo "-- LibreSSL --"
cd "\$WORK"
tar xzf "libressl-4.4.1.tar.gz"
cd libressl-4.4.1
sh "\$WORK/compat/patch-libressl.sh" "\$PWD"
sed -e 's/if (exec 3>&/if (: 3>\&/g' configure > configure.new
mv configure.new configure
chmod +x configure
echo "   configuring LibreSSL..."
CC="\$CC" AR="\$AR" RANLIB="\$RANLIB" CFLAGS="-O1 \$EXTRA_CFLAGS" \\
    ./configure --disable-dependency-tracking --prefix="\$WORK/deps" \\
    --disable-shared --disable-asm --disable-tests --disable-hardening \\
    > "\$WORK/libressl-configure.log" 2>&1 || {
        tail -120 "\$WORK/libressl-configure.log"; exit 1; }
rm -f "\$WORK/libressl-make.log"
echo "   compiling LibreSSL static crypto/ssl (typically 15-40 min on Puma/G3)..."
( while sleep 20; do
    steps=\`grep -c '^  CC ' "\$WORK/libressl-make.log" 2>/dev/null || true\`
    [ -n "\$steps" ] || steps=0
    echo "   ... LibreSSL still compiling (\$steps compiler/link steps completed)"
  done ) &
MON=\$!
make -C include -j"\$JOBS" > "\$WORK/libressl-make.log" 2>&1 || {
    kill \$MON 2>/dev/null || true
    tail -100 "\$WORK/libressl-make.log"; exit 1; }
make -C crypto -j"\$JOBS" >> "\$WORK/libressl-make.log" 2>&1 || {
    kill \$MON 2>/dev/null || true
    tail -100 "\$WORK/libressl-make.log"; exit 1; }
make -C ssl -j"\$JOBS" >> "\$WORK/libressl-make.log" 2>&1 || {
    kill \$MON 2>/dev/null || true
    tail -120 "\$WORK/libressl-make.log"; exit 1; }
kill \$MON 2>/dev/null || true
wait \$MON 2>/dev/null || true
echo "   LibreSSL built; installing..."
make -C include install > "\$WORK/libressl-install.log" 2>&1 || {
    tail -80 "\$WORK/libressl-install.log"; exit 1; }
make -C crypto install >> "\$WORK/libressl-install.log" 2>&1 || {
    tail -80 "\$WORK/libressl-install.log"; exit 1; }
make -C ssl install >> "\$WORK/libressl-install.log" 2>&1 || {
    tail -80 "\$WORK/libressl-install.log"; exit 1; }

echo "-- xz --"
cd "\$WORK"
tar xzf "xz-5.6.4.tar.gz"
cd xz-5.6.4
sed -e 's/if (exec 3>&/if (: 3>\&/g' configure > configure.new
mv configure.new configure
chmod +x configure
CC="\$CC" AR="\$AR" RANLIB="\$RANLIB" CFLAGS="-O2 \$EXTRA_CFLAGS" \\
    ./configure --prefix="\$WORK/deps" --disable-shared --enable-static \\
    --disable-threads --disable-xz --disable-xzdec --disable-lzmadec --disable-lzmainfo \\
    --disable-scripts --disable-nls --disable-doc \\
    > "\$WORK/xz-configure.log" 2>&1 || {
        tail -120 "\$WORK/xz-configure.log"; exit 1; }
# Puma's /bin/sh is an old zsh that advertises itself as modern enough for
# bash-style += in generated libtool, but does not support it; force the
# portable append fallback.
sed -e 's/^  if test set = .*then$/  if false; then/' \\
    -e 's/^if test yes = .*_G_HAVE_PLUSEQ_OP.*then$/if false; then/' \\
    -e 's/^if test yes = .*_G_HAVE_PLUSEQ_OP.*$/if false/' \\
    libtool > libtool.new
mv libtool.new libtool
chmod +x libtool
echo "   compiling xz/liblzma..."
rm -f "\$WORK/xz-make.log"
( while sleep 20; do
    steps=\`grep -c '^  CC ' "\$WORK/xz-make.log" 2>/dev/null || true\`
    [ -n "\$steps" ] || steps=0
    echo "   ... xz still compiling (\$steps compiler/link steps completed)"
  done ) &
MON=\$!
make -C src/liblzma -j"\$JOBS" > "\$WORK/xz-make.log" 2>&1 || {
    kill \$MON 2>/dev/null || true
    tail -120 "\$WORK/xz-make.log"; exit 1; }
kill \$MON 2>/dev/null || true
wait \$MON 2>/dev/null || true
make -C src/liblzma install >> "\$WORK/xz-make.log" 2>&1 || {
    tail -80 "\$WORK/xz-make.log"; exit 1; }

cd "\$WORK"
for f in deps/lib/libssl.a deps/lib/libcrypto.a deps/lib/libz.a deps/lib/liblzma.a; do
    [ -f "\$f" ] || { echo "error: missing \$f" >&2; exit 1; }
done
rm -rf "\$HOME/Development/aqx/pkg-deps"
mkdir -p "\$HOME/Development/aqx/pkg-deps"
cp -Rp deps/include deps/lib "\$HOME/Development/aqx/pkg-deps/"
for lib in libssl.a libcrypto.a libz.a liblzma.a; do
    /usr/bin/ranlib "\$HOME/Development/aqx/pkg-deps/lib/\$lib"
done
printf '%s\n' "$MARKER" > "\$HOME/Development/aqx/pkg-deps/.complete"
echo PKG_DEPS_OK
ls -l "\$HOME/Development/aqx/pkg-deps/lib/libssl.a" "\$HOME/Development/aqx/pkg-deps/lib/libcrypto.a" "\$HOME/Development/aqx/pkg-deps/lib/libz.a" "\$HOME/Development/aqx/pkg-deps/lib/liblzma.a"
REMOTE

echo "== saving host artifact cache =="
if cache_remote_deps; then
    :
else
    echo "warning: built pkg-deps but could not save host artifact cache" >&2
fi
