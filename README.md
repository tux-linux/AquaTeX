# AquaTeX

A native LaTeX editor for **Mac OS X 10.1 Puma** and **Mac OS X 10.4 Tiger**
on PowerPC, with live preview through a TeXpresso backend.

The project is **Puma-first**: every feature, dependency and UI choice must
work on Mac OS X 10.1 / PowerPC first. Tiger support is a compatibility target
using the same source tree, in the same spirit as sibling project
[AquaTerm](../AquaTerm).

## Status

AquaTeX is now a working Puma application (not just a design spike):

- Native AppKit editor with line numbers, visible-range syntax highlighting,
  current-line highlight, tab-aware line wrapping with hanging indents,
  horizontal scrolling when wrapping is off, undo/redo, and open/save/save-as.
- Live preview in a native split pane using the bundled `aqx_xdv` renderer
  (FreeType + CoreGraphics/TeXpresso DVI interpreter). No SDL2 or MuPDF runtime
  dependency is needed.
- TeXpresso engine integration: bundled `texpresso-xetex`, persistent warm
  preamble snapshot, per-edit forked compilation, in-memory unsaved buffer
  serving, and no `~/.cache` format bundled in the app.
- First run builds the XeLaTeX format cache in `~/.cache/texpresso` (or
  `$XDG_CACHE_HOME`), with status-bar progress such as
  `Building TeX format cache (first run; may take several minutes)...`.
  This can take several minutes on a PowerBook and is expected.
- Completion popup for commands, environments, labels, citations, packages,
  macros/images; auto-pairing and `\begin{...}`/`\end{...}` expansion.
- Error panel with jump-to-line, Shift+Alt+F formatting (uses `latexindent`
  when available, else the native formatter), and a Settings dialog for
  font, size, line spacing, indent width, and line wrapping.
- Async preview: XDV parsing/rasterization runs on a worker thread; viewport
  updates do not block typing. Preview supports zoom, fit, panning, and
  multi-page navigation.
- Safe shutdown kills the persistent engine and active compile children.

Tiger build wiring and the online/reproducible TeX Live bootstrap script are
still pending; current packaged builds use the staged Puma TeX subset.

## Current limitations / next work

- Reproducible TeX Live bootstrap/import script (declarative package/font
  profiles + probe `.fls` closure, staged outside git); the staged Puma
  `~/Development/aqx/texmf` tree is currently packaged into the app.
- Tiger validation/build target.
- Requested UI backlog: light/dark theme synchronization, preview
  crop-to-content (`c` toggle), zoom shortcuts/slider, and further PowerBook
  latency validation.
- Full TeX Live is not built on Puma; SageTeX is out of scope for live
  execution (pre-generated `.sout` files can be used).

## Building on Puma

The build runs on the Puma VM using its stock Objective-C/Cocoa compiler plus
the GCC 3.3.6 toolchain and FreeType archive prepared under
`~/Development/aqx/toolchain`:

```sh
cd ~/Development/aqx/xdv-src
AQX_TOOLCHAIN=$HOME/Development/aqx/toolchain \
AQX_GNUPREFIX=$HOME/Development/aqx/toolchain \
AQX_FRAMEWORKS_DIR=/tmp/aqx-frameworks \
sh build.sh
```

This produces `build/AquaTeX.app`. To embed the engine and staged TeX tree and
create a clean archive without bundled cache or macOS metadata:

```sh
sh scripts/package-puma-app.sh
# -> build/AquaTeX.app.tar.gz
```

`scripts/package-puma-app.sh` uses the newest
`~/Development/aqx/builds/texpresso-xetex-*`, `~/Development/aqx/texmf`, and
writes the archive under `build/`. It never bundles the format cache and
rejects archives containing `__MACOSX`, `._*`, `PaxHeader`, `.DS_Store`, or
`cache/texpresso/format`.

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
  on branch `tiger`; provenance in `vendor/texpresso/UPSTREAM.md`). The
  original working repo remains at `~/Development/texpresso` for history.
- `scripts/` — build/packaging, TeX subset and Puma helper scripts.
- `tools/` — small diagnostic/test programs used during porting.
- `docs/PORTING-LOG.md` — chronological porting log: environment probes,
  build experiments, latency measurements, fixes, and current Puma state.

## Related documentation

- **[DESIGN.md](DESIGN.md)** — feasibility analysis, architecture, protocol
  usage, viewer plan, TeX distribution plan, risks and milestones.
- **[docs/PORTING-LOG.md](docs/PORTING-LOG.md)** — running porting log from
  M0 through the current editor/preview work.
- **[AGENTS.md](AGENTS.md)** — starting point for the next AI coding agent:
  current state, rules, ordered next tasks, acceptance gates and known
  pitfalls.
- `vendor/texpresso/EDITOR-PROTOCOL.md` — editor command/message description.
- `vendor/texpresso/SERVER-PROTOCOL.md` — engine/server protocol.
- `~/Development/latex-docs` — sample LaTeX documents and target preamble.

## Name

`AquaTeX` was chosen to match `AquaTerm` and the Aqua-era native Cocoa style.
