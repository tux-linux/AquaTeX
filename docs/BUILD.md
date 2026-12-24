# Building AquaTeX

AquaTeX builds natively on Mac OS X 10.1 (Puma) and 10.4 (Tiger) PowerPC
hosts (VM, G3 iMac, PowerBook) and can also be cross-deployed from a modern
Mac over SSH.  The build is self-contained: it needs no Git on the target.


### Application icon

`assets/icon/AquaTeX.svg` is the icon source. On a modern Mac with `sips` and
`python3`, both `build.sh` and `scripts/deploy-ppc.sh` automatically regenerate
`assets/icon/AquaTeX.icns` via `scripts/build-icon.sh` before building or
packing the source. The generated ICNS contains legacy 16/32/48/128 px chunks
with masks for Puma/Tiger as well as modern PNG chunks. On the Puma/Tiger
build host itself, where `sips`/`python3` are unavailable, the already-generated
`AquaTeX.icns` from the source tree is used.

## Requirements

On a 10.1 Puma build/run host:

- Mac OS X 10.1 with the stock developer tools (`cc` 2.95.2, headers,
  frameworks).  AquaTeX uses stock `cc` for Objective-C and final linking.
- The Puma build toolchain archive: GCC 3.3.6 + FreeType 2.6.5 + headers/libs
  (`aqx-toolchain-darwin10.1-ppc.tgz`).  Only `build.sh` and native tests need
  it; the installed app does not.
- About 200 MB of free disk space while building/packaging.

On a 10.4 Tiger build/run host:

- Mac OS X 10.4 with Xcode / system GCC 4.0.1 and the 10.4u SDK
  (`/Developer/SDKs/MacOSX10.4u.sdk`, override with `AQX_SDK`).
- FreeType 2.6.5 headers/static lib: either the staged toolchain prefix or
  the system `/usr/X11R6` X11 FreeType (`build.sh` checks both).  Do not rely
  on MacPorts.
- `sh build.sh 10.4` selects Tiger mode automatically from the architecture;
  the same engine binary and `texmf` tree work on Tiger.

For a complete running app, also stage:

- the `texpresso-xetex` engine binary (PPC 10.1 build), and
- the staged TeX Live subset (`texmf`).

The package manager also needs static LibreSSL, zlib and xz/liblzma under
`~/Development/aqx/pkg-deps` on each target.  `scripts/deploy-ppc.sh` builds
them automatically via `scripts/build-pkg-deps.sh` when missing; it also
refreshes the bundled CA roots (`assets/certs/cacert.pem`) with
`scripts/update-cacerts.sh --force` before packing the source.
`build-pkg-deps.sh` saves successful target builds to the ignored host cache
`build/pkg-deps-artifacts/<target>-libressl-...-zlib-...-xz-...-v1.tar.gz`
(and populates it from an already-built target on first use).  Deploys to a
fresh Puma/Tiger host upload and verify that artifact instead of spending
15-40 minutes rebuilding LibreSSL; `--force` still rebuilds from pinned
sources.

On the modern Mac used to prepare/deploy:

- Git to check out AquaTeX and fetch the pinned AquaTerm source.
- Optional: `sshpass` if deploying with password auth (`AQX_SSH_PASS`).

## Source setup (modern Mac)

AquaTerm is a separate repository, fetched at a pinned commit into the ignored
`third_party/aquaterm/` directory (not vendored, no submodule):

```sh
cd /path/to/AquaTeX
sh scripts/fetch-aquaterm.sh
```

Default local artifact paths used by the deploy script and examples below:

| Artifact | Default path |
|---|---|
| Toolchain archive | `~/Development/aqx/aqx-toolchain-darwin10.1-ppc.tgz` |
| Engine binary | `~/Development/aqx/texpresso-xetex-2026-12-19` |
| TeX data archive/install | `~/Development/aqx/aqx-texmf.tgz` -> `~/Development/aqx/texmf` |

If the engine/texmf are on the Puma VM, copy them to the modern Mac:

```sh
ssh puma 'cd ~/Development/aqx && COPYFILE_DISABLE=1 tar czf /tmp/aqx-texmf.tgz texmf'
scp puma:/tmp/aqx-texmf.tgz ~/Development/aqx/aqx-texmf.tgz
scp puma:~/Development/aqx/builds/texpresso-xetex-2026-12-19 \
    ~/Development/aqx/texpresso-xetex-2026-12-19
```

## Option 1: deploy from a modern Mac to a Puma or Tiger PPC host (recommended)

```sh
AQX_SSH_PASS=password \
sh scripts/deploy-ppc.sh user@host
```

Examples (tested):

```sh
# G3 iMac, Mac OS X 10.1
AQX_SSH_PASS=abcde sh scripts/deploy-ppc.sh nicolas@192.168.1.62

# PowerBook G4, Mac OS X 10.4.11 (password "a")
AQX_SSH_PASS=a sh scripts/deploy-ppc.sh nicolas@192.168.1.32
```

The script:

1. packs the current source tree including `third_party/aquaterm/`;
2. opens one legacy SSH connection (old 10.1/10.4 sshd needs legacy
   Kex/cipher options) and uploads the source, toolchain, engine and texmf
   when missing;
3. extracts the toolchain to `~/Development/aqx/toolchain` and sets
   `/tmp/aqx-prefix` to point at it;
4. extracts the engine to `~/Development/aqx/builds/`, texmf to
   `~/Development/aqx/texmf/`, and source to `~/Development/AquaTeX/`;
5. detects the remote OS from `uname -r` and runs `build.sh 10.1` on Puma or
   `build.sh 10.4` on Tiger with `AQX_TOOLCHAIN`/`AQX_GNUPREFIX` set;
6. runs `scripts/package-ppc-app.sh` to embed the engine and texmf;
7. installs the app to `~/Applications/AquaTeX.app`.

Useful overrides:

```sh
AQX_TOOLCHAIN_TGZ=/path/to/aqx-toolchain-darwin10.1-ppc.tgz
AQX_ENGINE=/path/to/texpresso-xetex-2026-12-19
AQX_TEXMF_TGZ=/path/to/aqx-texmf.tgz
AQX_FORCE_ASSETS=1        # re-upload engine/texmf even if present remotely
AQX_SKIP_TOOLCHAIN=1      # keep existing remote toolchain
AQX_REMOTE_SRC=/path      # remote source dir (default ~/Development/AquaTeX)
AQX_REMOTE_APP_DIR=/path  # remote app dir (default ~/Applications)
```

Toolchain/engine/texmf are uploaded only if missing remotely; later
source-only deploys are small.

## Option 2: build directly on a Puma/Tiger host

On the 10.1 host (VM, PowerBook, or G3 iMac):

```sh
mkdir -p ~/Development/aqx
cd ~/Development/aqx
tar xzf /path/to/aqx-toolchain-darwin10.1-ppc.tgz
mv aqx-toolchain toolchain

rm -f /tmp/aqx-prefix
ln -s ~/Development/aqx/toolchain /tmp/aqx-prefix
```

The `/tmp/aqx-prefix` symlink is required because the copied GCC 3.3.6 was
configured with that prefix.  Stage the engine/texmf (if not already there):

```sh
mkdir -p ~/Development/aqx/builds
cp /path/to/texpresso-xetex-2026-12-19 ~/Development/aqx/builds/
chmod 755 ~/Development/aqx/builds/texpresso-xetex-2026-12-19
tar xzf /path/to/aqx-texmf.tgz -C ~/Development/aqx
```

Extract the source (it must include `third_party/aquaterm/`; on a no-Git 10.1
machine use a tarball prepared on the modern Mac):

```sh
mkdir -p ~/Development/AquaTeX
tar xzf /path/to/AquaTeX-src.tgz -C ~/Development/AquaTeX
cd ~/Development/AquaTeX

env AQX_TOOLCHAIN=$HOME/Development/aqx/toolchain \
    AQX_GNUPREFIX=$HOME/Development/aqx/toolchain \
    sh build.sh 10.1
```

`build.sh` auto-detects the toolchain at `~/Development/aqx/toolchain` and
FreeType via `/tmp/aqx-prefix` or the toolchain path.  It compiles the C core
with GCC 3.3.6 and the Objective-C shell/AquaTerm sources with stock `cc`.

On Tiger, use the 10.4 target instead:

```sh
env AQX_GNUPREFIX=$HOME/Development/aqx/toolchain \
    sh build.sh 10.4
```

On Tiger `build.sh` compiles everything with system GCC 4.0.1 and
`-isysroot /Developer/SDKs/MacOSX10.4u.sdk -mmacosx-version-min=10.4`; it
omits the Puma-only libc compat object and uses native Tiger dispatcher/AppKit
paths for the ObjC and AquaTerm sources.  The staged FreeType prefix works, and
if no staged prefix is present it falls back to `/usr/X11R6` FreeType.

Package the engine and texmf into the app and install it:

```sh
env AQX_ENGINE=$HOME/Development/aqx/builds/texpresso-xetex-2026-12-19 \
    AQX_TEXMF=$HOME/Development/aqx/texmf \
    sh scripts/package-ppc-app.sh

mkdir -p ~/Applications
rm -rf ~/Applications/AquaTeX.app
cp -R build/AquaTeX.app ~/Applications/AquaTeX.app
```

### Tiger PowerBook notes

Tested on a PowerBook G4 running 10.4.11 (`nicolas@192.168.1.32`):

- `AQX_SSH_PASS=a sh scripts/deploy-ppc.sh nicolas@192.168.1.32` uploaded the
  Puma toolchain/engine/texmf, built with target `10.4`, packaged and
  installed `~/Applications/AquaTeX.app` (~59 MB).
- The app previews and edits normally.  On a new engine/cache layout, the
  first launch may rebuild the TeX format cache (about 1-2 minutes on the
  1.25 GHz G4; status shows `Compiling...` while the engine builds
  `~/.cache/texpresso/format`).  Subsequent launches use the 3403-byte `.deps`
  cache and compile in ~0.1 s.
- Closing window (`windowShouldClose:`) and quitting (`applicationShouldTerminate:`)
  with an edited document show the native Save / Cancel / Don't Save sheet.
  Choosing Don't Save exits and shuts down the terminal/engine child processes;
  Cancel keeps the window open.
- On Tiger, GNU tar otherwise creates a `._AquaTeX.app` AppleDouble entry for
  the app bundle; `package-ppc-app.sh` now sets both `COPYFILE_DISABLE=1` and
  `COPY_EXTENDED_ATTRIBUTES_DISABLE=1` when archiving.

### G3 iMac notes

The same native procedure was used successfully on a G3 iMac running 10.1
(5G64) with the stock developer tools installed:

- `cc` is Apple GCC 2.95.2; there is no Git or Python, so prepare
  `third_party/aquaterm` and the source tarball on the modern Mac (or use
  `scripts/deploy-ppc.sh`).
- The build installs to `~/Applications/AquaTeX.app` (about 60 MB with
  embedded engine/texmf).  The first launch builds the TeX format cache and
  may take several minutes; later launches reuse `~/.cache/texpresso/format`.
- For source-only updates, `deploy-ppc.sh` skips the already-present
  toolchain/engine/texmf and only uploads the small source archive.

## Running

Open `~/Applications/AquaTeX.app` (or whichever app path you installed).  The
bundled app finds its embedded `Contents/Resources/texpresso-xetex` and
`Contents/Resources/texmf`.  The TeX format cache is deliberately not bundled;
the status bar shows first-run cache progress.

### Launching from an SSH session (test scripts) vs. Finder/`open`

Launch the app through LaunchServices (`open -a
~/Applications/AquaTeX.app /tmp/demo.tex`) when driving it from automated
tests over SSH.  Starting the bundle executable directly from an SSH session
takes about 30 seconds before the first window becomes usable: on Mac OS X
10.1 AppKit's first text layout asks the pasteboard server (`pbs`) for its
`RulebookServer` object via `_NSLookupPBServer`, and because the SSH session
cannot reach that GUI-session service the lookup fails and AppKit retries
six times at 5 s intervals before falling back to its internal glyph
generator.  The same delay hits every Cocoa process launched that way (even
a trivial tool), logs lines such as `Lookup in pbs of server
"RulebookServer" failed.` to stderr, and does not occur on Tiger or when the
app is launched normally from the VM's GUI session.  Mouse/keyboard events
posted while the app is blocked in that loop queue up and are applied later
(or lost), which produces the "flaky click" behaviour in naive scripts; use
`open -a` and let the window appear before sending input.

```sh
# preferred for GUI tests: GUI-session launch, instant startup
open -a ~/Applications/AquaTeX.app /tmp/demo.tex
```

### Debug builds and crash instrumentation

The tree intentionally keeps lightweight diagnostics guarded by the
`AQX_PKG_DEBUG` switch (`src/AQXDebug.h`, included by the main controller,
preview view, completion controller, renderer, preferences and `main.m`).
Do **not** remove or revert these instrumented call sites during cleanup;
they are already compiled out in normal builds and are the fastest way to
diagnose a guest-only crash:

```sh
# Puma debug build/deploy: logs to /tmp/aqx-debug.log on the target
AQX_PKG_DEBUG=1 AQX_SSH_PASS=a \
    AQX_REMOTE_SRC=$HOME/Development/aqx/xdv-src \
    sh scripts/deploy-ppc.sh 192.168.64.2
```

With `AQX_PKG_DEBUG=1`:
- `aqx_log()` appends timestamped lines to `/tmp/aqx-debug.log` (main-thread
  edits/status/compile flow, completion updates, preview worker/XdV renders,
  preference/sheet actions, package install/remove/reset activity).
- `main.m` installs `sigvec` handlers for SIGSEGV/SIGBUS/SIGABRT/SIGILL/SIGFPE
  that log the fault PC, stack pointer and saved registers, then sleep for
  180 s so `gdb` or `sample` can attach before the process exits.
- Without `AQX_PKG_DEBUG`, `aqx_log()` is an empty function and no crash
  handlers are installed.  If diagnostics need reducing, guard the extra
  call sites rather than deleting the infrastructure.

## Tests

On the Puma host with the toolchain/engine/texmf staged:

```sh
cd ~/Development/AquaTeX
env AQX_TOOLCHAIN=$HOME/Development/aqx/toolchain \
    AQX_GNUPREFIX=$HOME/Development/aqx/toolchain \
    AQX_ENGINE=$HOME/Development/aqx/builds/texpresso-xetex-2026-12-19 \
    AQX_TEXMF=$HOME/Development/aqx/texmf \
    sh tests/run_tests.sh
```

The suite compiles the core sources and runs policy, engine-crash, SyncTeX,
editor-core and compile/SyncTeX integration checks.

## Troubleshooting

- **`error: FreeType archive not found at ...`** — verify:
  ```sh
  ls ~/Development/aqx/toolchain/lib/libfreetype.a
  ls ~/Development/aqx/toolchain/include/freetype2/ft2build.h
  ls -ld /tmp/aqx-prefix
  ```
  Point both `AQX_TOOLCHAIN` and `AQX_GNUPREFIX` at the prefix directory (the
  one containing `lib/` and `include/`, not `lib/` itself), and keep
  `/tmp/aqx-prefix` pointing at it.
- **`error: AquaTerm source not found at ...`** — run
  `sh scripts/fetch-aquaterm.sh` on the modern Mac before packing/deploying.
- **Legacy SSH failures** — 10.1 hosts need `diffie-hellman-group1-sha1`,
  `ssh-rsa`, `aes128-cbc`/`3des-cbc`, `hmac-sha1` and legacy `scp -O`;
  `deploy-ppc.sh` already uses these.
- **No `/tmp/aqx-prefix` writable** — on a fresh host create it as your user:
  `ln -s ~/Development/aqx/toolchain /tmp/aqx-prefix`.
- **Finder shows `AquaTeX.app` as a folder instead of an application** — on
  10.1 the bundle needs the HFS bundle bit/type as well as `Info.plist` and
  `PkgInfo`.  The build/package/deploy scripts now run
  `/Developer/Tools/SetFile -a B -t APPL -c '????' <app>`; if you copied the
  app manually, run that command on `~/Applications/AquaTeX.app` and reopen
  the folder in Finder.
