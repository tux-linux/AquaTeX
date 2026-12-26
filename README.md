# AquaTeX

A native LaTeX editor for **Mac OS X 10.1 Puma** and **Mac OS X 10.4 Tiger**
on PowerPC, with live preview through a TeXpresso backend.

The project is **Puma-first**: every feature, dependency and UI choice must
work on Mac OS X 10.1 / PowerPC first. Tiger support is a compatibility target
using the same source tree, in the same spirit as sibling project
[AquaTerm](../AquaTerm).

![AquaTeX live preview demo](docs/screenshots/aquatex-demo.gif)

## Status

AquaTeX is a working native application on Mac OS X 10.1 (Puma) and
10.4 (Tiger) PowerPC (not just a design spike), powered by the TeXpresso backend:

- Native AppKit editor with line numbers, visible-range syntax highlighting,
  current-line highlight, tab-aware line wrapping with hanging indents,
  horizontal scrolling when wrapping is off, undo/redo, and open/save/save-as.
- Live preview in a native split pane using the bundled `aqx_xdv` renderer
  (FreeType + CoreGraphics/TeXpresso DVI interpreter). No SDL2 or MuPDF runtime
  dependency is needed.
- TeXpresso engine integration: bundled `texpresso-xetex`, persistent warm
  preamble snapshot, per-edit forked compilation, in-memory unsaved buffer
  serving, and no prebuilt format cache bundled in the app.
- First run builds the XeLaTeX format cache in the engine cache directory
  (or `$XDG_CACHE_HOME` if set), with status-bar progress such as
  `Building TeX format cache (first run; may take several minutes)...`.
  This can take several minutes on a PowerBook and is expected.  Rebuilds
  are fingerprint-gated by the engine/bundled-texmf stat plus format-affecting
  installed packages, so ordinary package/font/doc installs reuse the cache.
- **Toolbox / Packages tab**: native AppKit package browser backed by the
  weekly-cached `texlive.tlpdb` and CTAN caption list, with a compressed
  in-memory runfile index (zlib blocks, ~2 MB instead of ~12 MB text).
  Installs and removes packages in the user tree
  `~/Library/Application Support/AquaTeX/texmf`, tracks dependencies in a
  plist inventory, offers orphan removal, and supports inline installation
  when a `.sty`/`.cls` is missing (confirmation sheet grows in place into a
  native `NSProgressIndicator` progress sheet, then recompiles).  Downloads
  use a native LibreSSL HTTPS client with bundled CA roots (refreshed by the
  deploy script) and an HTTP fallback; fonts/maps/runtime files are installed
  by default, docs/source via the checkbox, and scripts/binaries packages
  show a warning.
- Completion popup for commands, environments, labels, citations, packages,
  macros/images; auto-pairing and `\begin{...}`/`\end{...}` expansion.
- Error panel with jump-to-line, Shift+Alt+F formatting (uses `latexindent`
  when available, else the native formatter), and a native sheet Settings
  dialog with **Text Editing** and **Maintenance** tabs.  Text Editing
  controls font, size, line spacing, indent width, wrapping, preview text
  thickness and debounce delays; Maintenance resets installed user packages
  to a clean default inventory.
- Docked panel also has a **Terminal** tab backed by an embedded AquaTerm
  terminal widget (`AQTTerminalView` + PTY session).  It spawns one login
  shell lazily per window in the document directory, keeps it alive while
  switching tabs/panels, and terminates it silently on window close/quit.
  Terminal preferences use the separate `AQXTerminal*` keys in AquaTeX's
  defaults, and custom themes live in
  `~/Library/Application Support/AquaTeX/Terminal/Themes`.
- Async preview: XDV parsing/rasterization runs on a worker thread; viewport
  updates do not block typing. Preview supports zoom, fit, panning, and
  multi-page navigation.
- Native builds and deployment verified on Puma 10.1 (VM and G3 iMac) and
  Tiger 10.4.11 (PowerBook G4); dirty-document close/quit prompts, engine
  crash containment, and engine process-group shutdown are in place.

Packaged builds ship the staged TeX Live subset and can fetch additional
TeX Live/CTAN packages online through the Toolbox/Packages tab; the
reproducible host-side TeX Live bootstrap/import script is still pending.
The TeX format cache is built on first launch rather than bundled.

## Current limitations / next work

- Reproducible host-side TeX Live bootstrap/import script (declarative
  package/font profiles + probe `.fls` closure, staged outside git); a staged
  TeX tree is currently packaged into the app.  Package updates are not yet
  offered in the Packages tab (install/remove/search are implemented).
- Editor/preview light/dark theme synchronization is not implemented yet.
- The embedded Terminal tab is single-pane; AquaTerm split panes and a
  terminal preferences UI are future work.
- Further typing/latency validation on G3/PowerBook with very large documents.
- Full TeX Live is not built on Puma; SageTeX is out of scope for live
  execution (pre-generated `.sout` files can be used).

## Building (Puma 10.1 and Tiger 10.4)

Full step-by-step build, deploy and troubleshooting instructions are in
[`docs/BUILD.md`](docs/BUILD.md).

AquaTerm is kept as a separate repository and fetched at a pinned commit into
the ignored `third_party/aquaterm/` directory (not vendored):

```sh
sh scripts/fetch-aquaterm.sh
# optionally: AQX_AQUATERM_DIR=/path AQX_AQUATERM_REPO=/url sh scripts/fetch-aquaterm.sh
```

On a Puma host, the build uses the stock Objective-C/Cocoa compiler plus the
staged GCC 3.3.6/FreeType toolchain (`~/Development/aqx/toolchain`); on Tiger
it uses system GCC 4.0.1 and the 10.4u SDK with FreeType from the staged
prefix or `/usr/X11R6` (no MacPorts required):

```sh
sh build.sh 10.1   # Puma 10.1 -> build/AquaTeX.app
sh build.sh 10.4   # Tiger 10.4 -> build/AquaTeX.app
```

The package manager needs static native LibreSSL, zlib and xz/liblzma on
each build host.  `scripts/build-pkg-deps.sh` fetches pinned sources into
the ignored `build/pkg-deps-cache/`, builds them on the target host with the
AquaTerm Puma LibreSSL compatibility patch, and installs to
`~/Development/aqx/pkg-deps` (deploy runs it automatically when missing).
It also caches the built tree on the modern host under ignored
`build/pkg-deps-artifacts/<target>-<versions>.tar.gz`, so later deploys to a
new/reinstalled Puma or Tiger host restore the static libs in seconds instead
of recompiling LibreSSL.  The artifact is validated against its marker and
libssl/libcrypto/libz/liblzma entries before use; changing pinned versions or
the cache marker invalidates it automatically.
CA roots are cached in `assets/certs/cacert.pem`; `scripts/update-cacerts.sh`
refreshes them monthly and `scripts/deploy-ppc.sh` refreshes them on every
deployment before packaging.

```sh
sh scripts/build-pkg-deps.sh --target puma --host nicolas@192.168.64.2
sh scripts/update-cacerts.sh --force
```

From a modern Mac, `scripts/deploy-ppc.sh` uploads source/toolchain/engine/
texmf to any Puma or Tiger PowerPC host, builds, packages, and installs
`~/Applications/AquaTeX.app`:

```sh
AQX_SSH_PASS=abcde sh scripts/deploy-ppc.sh nicolas@192.168.1.62   # G3 Puma
AQX_SSH_PASS=a     sh scripts/deploy-ppc.sh nicolas@192.168.1.32   # Tiger
```

For a one-command build + install to `~/Development/aqx/AquaTeX.app` +
optional launch:

```sh
sh scripts/build-current.sh                       # build + install
sh scripts/build-current.sh --launch              # build + install + launch
sh scripts/build-current.sh --fresh --launch ~/Desktop/aqx-big/exercices.tex
```

`--fresh` stops any running AquaTeX/TeXpresso engine first.  `AQX_APP_DEST`
overrides the install path.  To override dependencies explicitly:

```sh
AQX_TOOLCHAIN=/path/to/toolchain \
AQX_GNUPREFIX=/path/to/freetype-prefix \
AQX_FRAMEWORKS_DIR=/path/to/framework-headers \
sh build.sh 10.1
```

This produces `build/AquaTeX.app`. To embed the engine and staged TeX tree and
create a clean archive without bundled cache or macOS metadata:

```sh
sh scripts/package-ppc-app.sh
# -> build/AquaTeX.app.tar.gz
```

`scripts/package-ppc-app.sh` uses the newest engine build from the configured
build directory and the configured staged `texmf` tree, and writes the archive
under `build/`. It never bundles the format cache and rejects archives
containing `__MACOSX`, `._*`, `PaxHeader`, `.DS_Store`, or
`cache/texpresso/format`.

### Tests

On a Puma or Tiger build host, after setting the same toolchain/FreeType
variables as the build (`AQX_GNUPREFIX` etc.), run the regression tests:

```sh
sh tests/run_tests.sh
```

This builds the current core sources, runs the policy, package-core,
SyncTeX, formatter/log-parser tests, and runs the compile/SyncTeX
integration test when an engine and TeX tree are available
(`AQX_ENGINE` / `AQX_TEXMF`).  The full Puma suite and extended
package-core/SyncTeX coverage pass on both Puma 10.1 and Tiger 10.4 builds.

### GUI test helpers

The synthetic input/capture helpers used for automated GUI verification on
Puma 10.1 (and also usable on Tiger 10.4) are in `tools/` (`puma-capture`,
`puma-sendkeys`, `puma-mouse`, `puma-drag`, `puma-move`); build them on a
target host with `sh scripts/build-puma-tools.sh`.  See `tools/README.md` for
usage and limitations.

### TeX subset helpers

- `scripts/make-tex-subset.sh <document.fls> <texmf-dist-root> <out-texmf>`
  copies recorded inputs from a host TeX Live tree and writes `ls-R`.
- `scripts/regen-lsr.sh <texmf-dir>` regenerates `ls-R`.
- `scripts/puma-kpsewhich` is the minimal `kpsewhich` shim used by TeXpresso's
  TeX Live provider on Puma.
- `scripts/install-tex-deps.sh` probes a document with `xelatex -recorder` and
  installs missing TeX Live packages (host-side helper).

## Repository layout

- `src/` — Cocoa/Objective-C 1.0 editor, preview, completion, error panel,
  settings, and the persistent TeXpresso compile client (`aqx_compile.c`).
- `compat/` — Puma/Tiger compatibility shims and minimal MuPDF API shim used
  by the XDV renderer.
- `vendor/texpresso/` — vendored TeXpresso hard fork (base commit `213d3aa`
  on branch `tiger`; provenance in `vendor/texpresso/UPSTREAM.md`).
- `third_party/aquaterm/` — ignored local checkout of AquaTerm fetched by
  `scripts/fetch-aquaterm.sh` at the pinned commit (embedded terminal widget).
- `scripts/` — build/packaging, TeX subset and Puma/Tiger helper scripts,
  including `deploy-ppc.sh` to build/install on a 10.1 Puma or 10.4 Tiger
  PowerPC host (VM, G3, PowerBook) from a modern Mac; see `docs/BUILD.md`.
- `tools/` — small diagnostic/test programs used during porting.
- `docs/PORTING-LOG.md` — chronological porting log: environment probes,
  build experiments, latency measurements, fixes, and current Puma/Tiger
  state.

## Related documentation

- **[docs/BUILD.md](docs/BUILD.md)** — step-by-step native build, Puma/Tiger
  deployment, packaging, tests and troubleshooting.
- **[DESIGN.md](DESIGN.md)** — original feasibility analysis, architecture,
  protocol usage, viewer plan, TeX distribution plan, risks and milestones
  (historical design; current status is in this README and the porting log).
- **[docs/PORTING-LOG.md](docs/PORTING-LOG.md)** — running porting log from
  M0 through the current editor/preview work.
- **[AGENTS.md](AGENTS.md)** — starting point for the next AI coding agent:
  current state, rules, ordered next tasks, acceptance gates and known
  pitfalls.
- `vendor/texpresso/EDITOR-PROTOCOL.md` — editor command/message description.
- `vendor/texpresso/SERVER-PROTOCOL.md` — engine/server protocol.
- Local sample LaTeX documents and the target preamble used during
  development (not vendored in this repository).

## Credits

This project was made with **AI assistance**. The implementation, debugging,
and documentation were produced with **DeepSeek V4.1 Flash** running in the
[OpenCode](https://opencode.ai) coding agent, under human direction, design
feedback, testing, and review. The AppKit editor, preview renderer, package
manager, and Tiger/Puma workarounds were iterated against real PowerPC
Mac OS X 10.1 and 10.4 machines.

## Name

`AquaTeX` was chosen to match `AquaTerm` and the Aqua-era native Cocoa style.
