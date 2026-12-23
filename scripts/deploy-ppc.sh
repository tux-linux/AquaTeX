#!/bin/sh
# deploy-ppc.sh -- push the current AquaTeX source tree plus toolchain,
# engine and TeX data from a modern Mac to a Mac OS X 10.1 Puma or 10.4 Tiger
# PowerPC host, build there, package the app, and install it into
# ~/Applications/AquaTeX.app.
#
# The target needs stock developer tools (Puma cc 2.95.2 or Tiger Xcode /
# gcc 4.0.1 + 10.4u SDK) and a user account with write permission in $HOME and
# /tmp.  No git is needed on the target.
#
# Usage:
#   sh scripts/deploy-ppc.sh [user@host]
#   AQX_SSH_PASS=password sh scripts/deploy-ppc.sh nicolas@192.168.1.62
#   AQX_SSH_PASS=a sh scripts/deploy-ppc.sh nicolas@192.168.1.32   # Tiger
#
# Local asset overrides:
#   AQX_TOOLCHAIN_TGZ  toolchain archive (default ~/Development/aqx/aqx-toolchain-darwin10.1-ppc.tgz)
#   AQX_ENGINE         texpresso-xetex binary (default ~/Development/aqx/texpresso-xetex-2026-12-19)
#   AQX_TEXMF_TGZ      staged texmf archive (default ~/Development/aqx/aqx-texmf.tgz)
#   AQX_FORCE_ASSETS=1 re-upload engine/texmf even if already on the target
#   AQX_SKIP_TOOLCHAIN=1  don't upload the toolchain even if missing remotely
#   AQX_REMOTE_SRC     remote source dir (default $HOME/Development/AquaTeX)
#   AQX_REMOTE_APP_DIR remote install dir (default $HOME/Applications)
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
HOST=${1:-${AQX_DEPLOY_HOST:-}}
if [ -z "$HOST" ]; then
    echo "usage: $0 [user@host]" >&2
    echo "or set AQX_DEPLOY_HOST=user@host" >&2
    exit 2
fi
case "$HOST" in
    -*) echo "usage: $0 [user@host]" >&2; exit 2 ;;
esac

TOOLCHAIN_TGZ=${AQX_TOOLCHAIN_TGZ:-$HOME/Development/aqx/aqx-toolchain-darwin10.1-ppc.tgz}
ENGINE=${AQX_ENGINE:-$HOME/Development/aqx/texpresso-xetex-2026-12-19}
TEXMF_TGZ=${AQX_TEXMF_TGZ:-$HOME/Development/aqx/aqx-texmf.tgz}
FORCE_ASSETS=${AQX_FORCE_ASSETS:-0}
SKIP_TOOLCHAIN=${AQX_SKIP_TOOLCHAIN:-0}
PKG_DEBUG=${AQX_PKG_DEBUG:-0}
REMOTE_SRC=${AQX_REMOTE_SRC:-}
REMOTE_APP_DIR=${AQX_REMOTE_APP_DIR:-}

if [ ! -f "$ROOT/third_party/aquaterm/src/AQTEmbeddedTerminal.m" ]; then
    echo "error: third_party/aquaterm is missing; run: sh scripts/fetch-aquaterm.sh" >&2
    exit 1
fi
if [ ! -f "$ENGINE" ]; then
    echo "error: engine binary not found: $ENGINE" >&2
    echo "set AQX_ENGINE=/path/to/texpresso-xetex-2026-12-19" >&2
    exit 1
fi
if [ ! -f "$TEXMF_TGZ" ]; then
    echo "error: texmf archive not found: $TEXMF_TGZ" >&2
    echo "set AQX_TEXMF_TGZ=/path/to/aqx-texmf.tgz" >&2
    exit 1
fi

SSH_OPTS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=15 -o PreferredAuthentications=password,keyboard-interactive -o PubkeyAuthentication=no -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group-exchange-sha1 -o HostKeyAlgorithms=+ssh-rsa -o Ciphers=+aes128-cbc,3des-cbc -o MACs=+hmac-sha1"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/aqx-deploy.XXXXXX")
SOCK="${TMPDIR:-/tmp}/aqx-deploy-$$.sock"
cleanup() {
    if [ -S "$SOCK" ]; then
        ssh -S "$SOCK" -O exit "$HOST" >/dev/null 2>&1 || true
        rm -f "$SOCK"
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT

# Reuse one authenticated connection; old 10.1 sshd can throttle rapid
# repeated password authentications.
if [ -n "${AQX_SSH_PASS:-}" ]; then
    sshpass -p "$AQX_SSH_PASS" ssh $SSH_OPTS -M -S "$SOCK" -fN "$HOST"
else
    ssh $SSH_OPTS -M -S "$SOCK" -fN "$HOST"
fi
SSH="ssh -S $SOCK $SSH_OPTS"
SCP="scp -O -o ControlPath=$SOCK $SSH_OPTS"

echo "== building icon =="
if [ -f assets/icon/AquaTeX.svg ] && command -v sips >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    sh scripts/build-icon.sh
fi

echo "== updating CA bundle =="
sh scripts/update-cacerts.sh --force

echo "== packing source =="
(
    cd "$ROOT"
    COPYFILE_DISABLE=1 tar czf "$TMP/aquatex-src.tgz" \
        --exclude ./.git --exclude ./build .
)
SRC_SIZE=$(ls -l "$TMP/aquatex-src.tgz" | awk '{print $5}')
echo "source archive: $SRC_SIZE bytes"

# Check remote prerequisites and decide what needs uploading.
echo "== checking $HOST =="
NEED_TOOLCHAIN=0
NEED_ENGINE=0
NEED_TEXMF=0
if [ "$SKIP_TOOLCHAIN" != "1" ] && \
   ! $SSH "$HOST" 'test -x "$HOME/Development/aqx/toolchain/bin/gcc"' >/dev/null 2>&1; then
    NEED_TOOLCHAIN=1
fi
if [ "$FORCE_ASSETS" = "1" ] || \
   ! $SSH "$HOST" 'test -x "$HOME/Development/aqx/builds/texpresso-xetex-2026-12-19"' >/dev/null 2>&1; then
    NEED_ENGINE=1
fi
if [ "$FORCE_ASSETS" = "1" ] || \
   ! $SSH "$HOST" 'test -f "$HOME/Development/aqx/texmf/ls-R"' >/dev/null 2>&1; then
    NEED_TEXMF=1
fi
REMOTE_OS=$($SSH "$HOST" 'uname -r | cut -d. -f1' 2>/dev/null || echo 7)
if [ "$REMOTE_OS" = "8" ]; then PKG_TARGET=tiger; else PKG_TARGET=puma; fi
if ! $SSH "$HOST" 'test -f "$HOME/Development/aqx/pkg-deps/.complete" && grep -q "libressl-4.4.1 zlib-1.3.1 xz-5.6.4 v1" "$HOME/Development/aqx/pkg-deps/.complete"' >/dev/null 2>&1; then
    echo "== building native package dependencies on $HOST ($PKG_TARGET) =="
    sh "$ROOT/scripts/build-pkg-deps.sh" --target "$PKG_TARGET" --host "$HOST" \
        --ssh-opts "-S $SOCK $SSH_OPTS"
fi
echo "upload: source=1 toolchain=$NEED_TOOLCHAIN engine=$NEED_ENGINE texmf=$NEED_TEXMF"

# Old 10.1 sshd/scp can occasionally return success without leaving the file
# in /tmp.  Verify each upload and fall back to a direct SSH stream if needed.
upload_file() {
    src=$1
    dest=$2
    label=$3
    $SCP "$src" "$HOST:$dest" >/dev/null || true
    if ! $SSH "$HOST" "test -s '$dest'" >/dev/null 2>&1; then
        echo "== retrying $label upload over ssh =="
        $SSH "$HOST" "sh -c 'cat > "$dest"'" < "$src" || true
    fi
    if ! $SSH "$HOST" "test -s '$dest'" >/dev/null 2>&1; then
        echo "error: failed to upload $label to $dest" >&2
        exit 1
    fi
}

echo "== uploading source =="
upload_file "$TMP/aquatex-src.tgz" /tmp/aquatex-deploy-src.tgz source
if [ "$NEED_TOOLCHAIN" = "1" ]; then
    echo "== uploading toolchain ($(ls -l "$TOOLCHAIN_TGZ" | awk '{print $5}') bytes) =="
    upload_file "$TOOLCHAIN_TGZ" /tmp/aquatex-deploy-toolchain.tgz toolchain
fi
if [ "$NEED_ENGINE" = "1" ]; then
    echo "== uploading engine ($(ls -l "$ENGINE" | awk '{print $5}') bytes) =="
    upload_file "$ENGINE" /tmp/aquatex-deploy-engine engine
fi
if [ "$NEED_TEXMF" = "1" ]; then
    echo "== uploading texmf ($(ls -l "$TEXMF_TGZ" | awk '{print $5}') bytes) =="
    upload_file "$TEXMF_TGZ" /tmp/aquatex-deploy-texmf.tgz texmf
fi

echo "== remote extract, build, package, install =="
$SSH "$HOST" sh <<REMOTE
set -e
SRC_DIR="\${AQX_REMOTE_SRC:-$REMOTE_SRC}"
if [ -z "\$SRC_DIR" ]; then SRC_DIR="\$HOME/Development/AquaTeX"; fi
APP_DIR="\${AQX_REMOTE_APP_DIR:-$REMOTE_APP_DIR}"
if [ -z "\$APP_DIR" ]; then APP_DIR="\$HOME/Applications"; fi
ASSET_DIR="\$HOME/Development/aqx"
mkdir -p "\$ASSET_DIR/builds"

if [ "$NEED_TOOLCHAIN" = "1" ]; then
    echo "-- installing toolchain --"
    cd "\$ASSET_DIR"
    rm -rf aqx-toolchain
    tar xzf /tmp/aquatex-deploy-toolchain.tgz
    if [ -d aqx-toolchain ]; then
        rm -rf toolchain
        mv aqx-toolchain toolchain
    fi
    rm -f /tmp/aquatex-prefix
    ln -s "\$ASSET_DIR/toolchain" /tmp/aqx-prefix
    rm -f /tmp/aquatex-deploy-toolchain.tgz
fi
if [ ! -x "\$ASSET_DIR/toolchain/bin/gcc" ]; then
    echo "error: \$ASSET_DIR/toolchain/bin/gcc missing" >&2
    exit 1
fi
rm -f /tmp/aqx-prefix
ln -s "\$ASSET_DIR/toolchain" /tmp/aqx-prefix

if [ "$NEED_ENGINE" = "1" ]; then
    echo "-- installing engine --"
    cp -p /tmp/aquatex-deploy-engine "\$ASSET_DIR/builds/texpresso-xetex-2026-12-19"
    chmod 755 "\$ASSET_DIR/builds/texpresso-xetex-2026-12-19"
    rm -f /tmp/aquatex-deploy-engine
fi
if [ "$NEED_TEXMF" = "1" ]; then
    echo "-- installing texmf --"
    rm -rf "\$ASSET_DIR/texmf"
    mkdir -p "\$ASSET_DIR/texmf"
    tar xzf /tmp/aquatex-deploy-texmf.tgz -C "\$ASSET_DIR"
    rm -f /tmp/aquatex-deploy-texmf.tgz
fi

echo "-- extracting source to \$SRC_DIR --"
if [ ! -s /tmp/aquatex-deploy-src.tgz ]; then
    echo "error: source archive missing on target (/tmp/aquatex-deploy-src.tgz)" >&2
    exit 1
fi
if ! tar tzf /tmp/aquatex-deploy-src.tgz >/dev/null 2>&1; then
    echo "error: source archive is corrupt on target (/tmp/aquatex-deploy-src.tgz)" >&2
    exit 1
fi
rm -rf "\$SRC_DIR"
mkdir -p "\$SRC_DIR"
tar xzf /tmp/aquatex-deploy-src.tgz -C "\$SRC_DIR" || exit 1
rm -f /tmp/aquatex-deploy-src.tgz

cd "\$SRC_DIR"
OS_MAJOR=\`uname -r | cut -d. -f1\`
TARGET=10.1
if [ "\$OS_MAJOR" = "8" ]; then TARGET=10.4; fi
echo "-- building AquaTeX (\$TARGET) --"
env AQX_TOOLCHAIN="\$ASSET_DIR/toolchain" \
    AQX_GNUPREFIX="\$ASSET_DIR/toolchain" \
    AQX_PKG_DEBUG="$PKG_DEBUG" \
    sh build.sh "\$TARGET" > /tmp/aquatex-build.log 2>&1 || {
        echo "build failed; last log lines:" >&2
        tail -80 /tmp/aquatex-build.log >&2
        exit 1
    }
tail -3 /tmp/aquatex-build.log

echo "-- packaging app with engine + texmf --"
env AQX_ENGINE="\$ASSET_DIR/builds/texpresso-xetex-2026-12-19" \
    AQX_TEXMF="\$ASSET_DIR/texmf" \
    AQX_ARCHIVE="\$SRC_DIR/build/AquaTeX.app.tar.gz" \
    sh scripts/package-ppc-app.sh > /tmp/aquatex-package.log 2>&1 || {
        echo "package failed; last log lines:" >&2
        tail -80 /tmp/aquatex-package.log >&2
        exit 1
    }
tail -3 /tmp/aquatex-package.log

echo "-- installing to \$APP_DIR/AquaTeX.app --"
mkdir -p "\$APP_DIR"
rm -rf "\$APP_DIR/AquaTeX.app"
cp -Rp "\$SRC_DIR/build/AquaTeX.app" "\$APP_DIR/AquaTeX.app"
if [ -x /Developer/Tools/SetFile ]; then
    /Developer/Tools/SetFile -a B -t APPL -c '????' "\$APP_DIR/AquaTeX.app"
    /Developer/Tools/SetFile -a B -t APPL -c '????' "\$SRC_DIR/build/AquaTeX.app"
fi
echo "Installed: \$APP_DIR/AquaTeX.app"
du -sk "\$APP_DIR/AquaTeX.app"
REMOTE
echo "== done =="
