# AquaTeX design and feasibility notes

This file records the feasibility/architecture analysis done before
implementation and is kept as historical design context.  Current features,
limitations and build instructions live in [README.md](README.md),
[docs/BUILD.md](docs/BUILD.md) and [docs/PORTING-LOG.md](docs/PORTING-LOG.md).
Read [AGENTS.md](AGENTS.md) for current handoff rules.

## 1. Conclusion

Building a useful native LaTeX editor for Puma and Tiger with TeXpresso live
preview is realistic, but it must be split into separate problems:

1. **Editor application** — very realistic. AquaTerm already proved that a
   plain Objective-C 1.0 / C AppKit application can be developed for 10.1
   Puma and 10.4 Tiger and maintained from a modern Mac over SSH.
2. **Editor ↔ TeXpresso integration** — very realistic. TeXpresso already has
   an asynchronous, documented editor protocol designed for VFS sync and live
   updates. The graph is not request/response; the editor writes commands to
   stdin and independently reads messages from stdout.
3. **Tiger TeXpresso** — user reports TeXpresso already works on Tiger after
   the `tiger` branch work. Treat that as the working baseline.
4. **Puma TeXpresso** — the hardest part. The frontend currently relies on
   SDL2 + MuPDF and the engine needs FreeType, HarfBuzz, graphite2, fontconfig
   and libpng. **M0 measurement update:** despite the Makefile's
   `-std=c++17`/`gcc-mp-16`, the engine's C++ source is C++98-style and
   compiles with Puma's stock GCC 2.95.2 except one cast; the C sources need
   C99-to-C89 cleanup. See [docs/PORTING-LOG.md](docs/PORTING-LOG.md) for the
   full probe and dependency version choices. The native viewer must not
   depend on SDL2.
5. **Full TeX Live 2026 on Puma** — not realistic and not required. The
   correct target is TeX Live 2026 *data files* (architecture-independent
   `.sty`, fonts, etc.) plus TeXpresso's own XeTeX engine and a `kpsewhich`
   shim.
6. **SageTeX computation on Puma** — out of scope. The LaTeX package can be
   present and preview can use pre-generated `.sout` files, but running Sage
   on 10.1 is not a realistic dependency.

The practical strategy is to prove the risky Puma backend path early with a
minimal document, then build the native editor and productivity features
around it. Keep the Tiger compatibility path buildable from the same sources.

## 2. Target environment and constraints

- **Puma:** Mac OS X 10.1, PowerPC. Development/test VM at the Puma guest;
  the G3 iMac test machine now has developer tools installed and can build
  natively via `scripts/deploy-ppc.sh` (also supports copy-only deployment).
  System `cc` is GCC 2.95.2; the C core is built with the staged GCC 3.3.6
  toolchain, and older C99/library assumptions still require care.
- **Tiger:** Mac OS X 10.4.11, PowerPC, gcc 4.0.1 +
  `MacOSX10.4u.sdk`, access via the existing Tiger G4.
- **Host:** modern arm64 Mac at `/Users/nicolas/Development`; can compile pure
  C core modules and host-side tools/tests locally, but real app builds must
  run on the target OSes (or via a deliberate cross-toolchain).
- **UI stack:** Objective-C 1.0, manual retain/release, no ARC, no GC, no
  Swift, no AppKit APIs introduced after 10.1 that are not shimmed/tested.
- **Puma quirks learned in AquaTerm:**
  - Puma SSH uses old algorithms and needs legacy negotiation options and
    timeout/cleanup discipline; stale masters can stall.
  - Old `scp` does not truncate an existing destination file; remove target
    first and compare byte counts.
  - Puma shell is `tcsh`; use `>&` for stderr redirection in `tcsh`.
  - Some AppKit selectors/APIs either do not exist or misbehave (e.g. detached
    view repaint, `NSTabView` hiding, `NSColor`/Quartz details). Prefer direct
    invalidate/display paths where needed and verify with `/tmp` logs.
  - The G3 machine can compile natively once developer tools are installed,
    but it is slow; prebuilt copy-only deployment remains useful for quick
    tests (see `docs/BUILD.md`).
  - Do not leak credentials into a committed repository. Machine access
    details live with the local environment/AquaTerm notes.
- Reference: `~/Development/AquaTerm/DEVELOPMENT.md` has the full Puma
  build/debug/SSH playbook and release checklist.

## 3. TeXpresso baseline facts

Repositories/files inspected:

- `~/Development/texpresso` on branch `tiger`.
- Key commits: `7c2d18e Make it compile`, `4feb3e2 Non-working fix`,
  `5e05bc8 Working`, `ea25f43 Remove debug logs`,
  `213d3aa Make it work with nvim`.
- Tiger branch changes include:
  - little-endian protocol marshalling on PPC in `sprotocol.c`,
    `texpresso_protocol.c`, `fork.c`;
  - removal of `execinfo`/backtrace use;
  - `src/engine/Makefile` disables CoreText (`Darwin_CoreText_Disabled`) and
    builds against fontconfig/freetype/harfbuzz/graphite2/libpng;
  - SDL software renderer fallback and texture format fallback;
  - stdio buffering/stdio sync fixes for bidirectional socket on Tiger/PPC;
  - xetex engine format/socket details and `-texpresso` mode.
- Caveat: `Makefile`, `src/engine/Makefile` currently hard-code
  `gcc-mp-16`, `g++-mp-16`, `/opt/local`, and `-lMacportsLegacySupport`,
  which are development-machine/MacPorts specifics. They need cleanup or a
  documented Puma toolchain story. The user has tested TeXpresso working on
  Tiger.

### TeXpresso architecture

1. **Custom XeTeX engine:** `texpresso-xetex`, forked from Tectonic's XeTeX.
   It generates/loads a format on first use (`xelatex.ini` in
   `src/engine/main/main.c`) and reads TeX files through a provider.
2. **Driver/frontend:** `build/texpresso` maintains the incremental VFS and
   document state, parses XDV/DVI, manages backtracking, rollback, reruns and
   SyncTeX.
3. **Renderer/viewer:** currently SDL2 window drawing MuPDF display lists.
   MuPDF is used not only for PDF includes but also by the DVI interpreter's
   `fz_device`/`fz_display_list` APIs.
4. **Providers:**
   - TeX Live provider runs `popen("kpsewhich --all -engine=xetex ls-R")`
     (see `src/common/texlive_provider.c`) and builds an in-memory file map
     from the listed `ls-R` files. It checks dependencies via size/mtime.
   - Tectonic provider uses a Tectonic installation/cache.
5. **Engine dependencies:** `src/engine/Makefile` links `freetype2 harfbuzz
   graphite2 fontconfig libpng` (plus ICU when CoreText is enabled), and
   compiles C++ with `-std=c++17`.
6. **Headless mode:** the Makefile already tests headless runs with
   `SDL_VIDEODRIVER=dummy build/texpresso -test-initialize ...`; the driver
   logic is separable from SDL.

### Editor protocol summary (`EDITOR-PROTOCOL.md`)

Start TeXpresso as a child process:

```sh
texpresso -json -lines -texlive [-I path] [-stream] root.tex
```

Recommended flags for AquaTeX:

- `-json` (JSON arrays/strings; or SEXP if simpler parser preferred)
- `-lines` (line-based `append-lines`/`truncate-lines`)
- `-texlive` (our custom TeX tree + `kpsewhich` shim)
- optionally `-stream` + `register` + `open` + `resume` at startup to prime
  VFS before engine launch.

Editor → TeXpresso commands:

- `open "path" "contents"` / `open-base64` / `close "path"`
- `change-lines "path" offset count "data"` (line/column)
- `change-range "path" start-line start-column end-line end-column "text"`
  (UTF-16 code-unit columns; matches `NSTextView` `NSRange` naturally)
- `change "path" offset length "data"` (UTF-8 byte offsets)
- `theme (bg_r bg_g bg_b) (fg_r fg_g fg_b)`
- `previous-page` / `next-page`
- `move-window x y w h` — useful to auto-position an external viewer window.
- `rescan`, `stay-on-top`, `register`, `pause`, `resume`
- `rerun t` / `rerun nil` / `rerun-once` for idle convergence.
- `synctex-forward "path" line`

TeXpresso → editor messages:

- `truncate-lines out|log count`, `append-lines out|log ...`, `flush`
  (or byte-based `truncate`/`append`/`flush` without `-lines`)
- `synctex "path" line` — user clicked preview; jump editor.
- `reset-sync` — VFS lost; re-open open files before sending changes.
- `input-file index "path"` — track which source files matter; index changes
  on backtracking can invalidate higher indices; batch updates.

Protocol and UX implications:

- It is asynchronous and best-effort; ignore unknown messages safely.
- Debounce editor edits (~150–300 ms on Puma/G3), coalesce changes, and avoid
  update storms while TeX is still processing.
- Prefer `change-range` or `change-lines` over byte offsets to avoid UTF-8
  conversion mistakes, especially with NSTextView's UTF-16 indices.
- Maintain a log/output panel from `out` and `log` buffers; parse common TeX
  error lines (`file:line: message`) for quick jump.
- Handle `reset-sync` by re-opening all open buffers and resending state.
- On exit/close, terminate child safely; if using `-stream`, pause/resume
  around initial registration.

References:

- `~/Development/texpresso/EDITOR-PROTOCOL.md`
- `~/Development/texpresso/SERVER-PROTOCOL.md`
- `~/Development/texpresso/src/frontend/README.md`

## 4. Application architecture

A single native Cocoa application, working name **AquaTeX**, in the same
style as AquaTerm:

```
AquaTeX.app
  AQTAppDelegate        application lifecycle, menus, settings
  AQTMainWindow         editor + preview split, tabs/panels
  AQTEditorView         NSTextView subclass/controller + overlays
  AQTSyntaxHighlighter   LaTeX lexer/tokenizer + temporary attributes
  AQTCompletion         popup window + candidate provider
  AQTProjectIndex       async scan of .tex/.bib/.aux files
  AQTFormatter          latexindent subprocess + native fallback
  AQTTeXProcess         TeXpresso child process, protocol parser/writer
  AQTPreviewView        AppKit viewer rendering pages from TeXpresso
  AQTLogPanel           TeX out/log/error list
  AQTDocument           open file/buffer model and VFS edit bridge
  C core                UTF-8/index/highlighter/parser helpers (portable)
```

### Puma-first UI rules

- Build and validate all AppKit code on Puma 10.1 before assuming Tiger.
- Use manual retain/release and explicit `NSAutoreleasePool` discipline.
- Avoid 10.2+ assumptions; test every selector on Puma.
- Use `NSView` custom drawing and direct invalidation where helpful, mirroring
  AquaTerm's lessons (explicit `displayIfNeeded` on root/window in Puma paths,
  guard against detached-view stale frames).
- Keep the hot path in C where practical (syntax lexer, indexing, protocol
  parsing, bitmap handling).

### Editor implementation direction

Start with AppKit `NSTextView` + `NSLayoutManager` features rather than
writing a text engine from scratch:

- syntax highlighting with `addTemporaryAttributes:` over visible range;
- line-number gutter as a sibling/custom view tracking glyph rects;
- current-line highlight, bracket matching, `\begin`/`\end` matching;
- standard copy/paste, undo manager, IME, selection;
- test early on Puma whether `NSTextView` has intolerable latency on typical
  `latex-docs` files. If so, optimize/limit highlighting to visible range
  before considering a custom CoreGraphics editor.
- Keep buffers as UTF-8/UTF-16 consistently; bridge to TeXpresso with
  `change-range` (UTF-16) or `change-lines`.

### Split view / viewer UX

Requirements: automatic split view with editor and viewer; optional
auto-positioned separate window fallback; preview navigation.

Puma-first design: implement a **native AppKit preview view** inside the main
window using a custom split container (`NSSplitView` if it behaves on Puma,
otherwise a small custom splitter view). Do not require SDL2.

Tiger interim path: existing TeXpresso SDL viewer can be used while the
native viewer matures, positioned beside the editor using `(move-window ...)`.
The final design should use the native preview path on both systems for
consistency.

## 5. Puma TeXpresso backend plan

### Native viewer protocol (needed change to TeXpresso)

Add a headless/native-viewer mode to the TeXpresso frontend (likely in a
fork/branch of `tux-linux/texpresso`):

- Flag/environment such as `-native-viewer-fd N` or `-no-sdl`; skip SDL
  window, event loop and renderer; read editor protocol commands from
  stdin as usual.
- Communicate page updates to the editor over a dedicated inherited pipe/socket
  fd (e.g. env `TEXPRESSO_VIEW_FD`), so editor protocol stdout stays clean.
- First version: send a framed binary message containing:
  version/type, page count, current page index, width/height/stride/format,
  generation/sequence number, and raw RGB/RGBA (or grayscale) page bitmap.
  Start with full-page updates; later add dirty rectangles/tiles, zoom requests
  and render-at-DPI.
- The driver can reuse its existing `fz_display_list` → pixmap rasterization
  path in `renderer.c`/`main.c`; `txp_renderer` has code to render the current
  list into a pixel buffer.
- Editor requests page changes/scroll/zoom locally and asks backend only for
  needed page raster when necessary.

### Major backend risk: dependencies on Puma 10.1

- **MuPDF** is currently integral to DVI rendering (`fz_display_list`,
  `fz_device`) as well as PDF includes. Porting a suitable old MuPDF or
  refactoring the renderer to avoid MuPDF is a project risk. Evaluate early.
- **Engine deps:** FreeType, HarfBuzz, graphite2, fontconfig, libpng and ICU
  APIs. **M0 update:** the engine source is C++98 (not C++17), and ICU is
  only used through a small conversion/line-break/bidi subset. Selected old
  compatible versions (HarfBuzz 1.6.0 C++98-clean + built-in UCDN, etc.) and
  probe evidence are tracked in [docs/PORTING-LOG.md](docs/PORTING-LOG.md).
- **Options, in order of preference to evaluate:**
  1. Use the stock GCC 2.95 toolchain with C99 cleanup patches and
     old-compatible support libraries (current M0 direction, after the probe
     showed the engine is C++98-compatible).
  2. Use older compatible source versions for supporting libraries where the
     engine API allows it (likely insufficient for C++17 engine sources).
  3. Reduce frontend dependency: build only `texpresso-xetex` + a slim
     driver/renderer with the minimal dependency subset and native viewer;
     drop or feature-gate PDF rendering features if they are the blocker.
  4. Fallback only if local Puma backend proves impossible: editor runs on
     Puma and talks to a TeXpresso backend on Tiger/Linux over a network
     pipe. This violates offline/standalone goal, so treat as research
     fallback, not default product.
- Acceptance proof: run `simple.tex` through engine on Puma, then one real
  `_preamble.tex` document; measure update latency and memory.

## 6. TeX distribution plan: custom TeX Live 2026 data subset

### Why not full TeX Live 2026

- No official PPC 10.1 binaries; building full TL requires modern C/C++
  toolchain, kpathsea, many libraries, and huge disk/time on G3 hardware.
- TeXpresso does **not** need TeX Live binaries for live preview; it runs its
  own `texpresso-xetex` engine and only uses `kpsewhich` as a file-list
  provider. Package/font files are architecture-independent.
- A large `ls-R` also costs TeXpresso memory/startup because it indexes all
  files from `ls-R` in memory; a curated tree is faster on G3.

### What to ship

1. A curated `texmf` tree copied from TeX Live 2026 containing:
   - `.sty`, `.cls`, `.def`, `.cfg`, `.fd`, `.map`, etc. needed by target
     documents/packages,
   - Type1/OpenType/TFM fonts and metrics used by them,
   - dependencies of `pgfplots`/`tikz`/`circuitikz`/`nicematrix`/`tcolorbox`/
     etc. (these pull a lot; build closure from actual compiles).
2. A tiny `kpsewhich` replacement (script or small C tool) that answers the
   provider's only query pattern, `kpsewhich --all -engine=xetex ls-R`, by
   printing the path(s) to the custom tree's `ls-R` file(s). Confirm format
   expected by `texlive_provider.c` (`process_line` strips the filename to
   get tree root and parses each `ls-R`).
3. Pre-seed or generate TeXpresso's `xelatex.ini` format cache using the
   exact Puma `texpresso-xetex` binary (formats are build/endianness
   dependent). Delete/regenerate when engine changes.

### Package requirements from `latex-docs`

`~/Development/latex-docs/_preamble.tex` is a symlink to
`sagetex-functions/_preamble.tex`. Core target packages include:

`fontenc`, `inputenc`, `amsmath`, `gensymb`, `tabularx`, `xltabular`,
`cancel`, `geometry`, `array`, `siunitx`, `upgreek`, `abbrevs`, `enumitem`,
`babel` (french), `datetime2` (french), `mathtools`, `sagetex`, `caption`,
`nicematrix`, `makecell`, `pdfpages`, `fancyhdr`, `lastpage`, `circuitikz`,
`pdfcomment`, `comment`, `pgfplots`, `pgfplotstable`, `subcaption`,
`changepage`, `hyperref`, `nicefrac`, `newunicodechar`, `xstring`, plus
`tikz` libraries and kernel `expl3`/modern LaTeX features.

Across all `latex-docs` files (70 unique package names) additional important
packages/fonts include:

`amssymb`, `amsthm`, `biblatex` (one document uses `backend=biber`),
`bm`, `booktabs`, `esvect`, `fontenc`, `helvet`, `lmodern`, `makecell`,
`mathalfa`, `mathpazo`, `mdframed`, `newpxtext`, `newpxmath`, `newtx`,
`newtxmath`, `newtxtext`, `newtxsf`, `notomath`, `scalerel`, `scholax`,
`setspace`, `soul`, `stackengine`, `tcolorbox`, `tgschola`, `tkz-euclide`,
`titling`, `upgreek`, and font families `Baskervaldx`, `cochineal`,
`erewhon`, `fouriernc`, `libertinus-type1`, `libertinust1math`, `MinionPro`.

Notes and caveats:

- **SageTeX:** 12 documents input `sage.texinput`/use `\sage`/`\sagestr`.
  `sagetex.sty` comes from TL data, but values come from Sage-generated
  `.sout`. Live recomputation on Puma is not planned. Use pre-generated
  `.sout` or external build flow; mark Sage-dependent docs as previewable only
  with `.sout` present. (TeXpresso live preview never runs Sage itself.)
- **Biber/biblatex:** modern biber has similar Perl/modern-runtime concerns.
  Preview can use existing `.bbl`/aux; actual biber execution is deferred.
- **`latexindent`:** needs Perl + modules; likely too old on stock Puma.
  Plan native formatter fallback and only invoke `latexindent` if present.
- **Using 2026 packages with XeTeX/TeXpresso:** verify each preamble package
  in practice; some Type1/font-map packages or pdfTeX-specific behavior may
  differ under TeXpresso's XeTeX-derived engine. Build a smoke-test suite of
  documents covering every package.

### Deriving the subset

On a modern machine with TeX Live 2026, compile representative documents
(e.g. `cv/cv.tex`, a `_preamble.tex` smoke doc, `ele1600a`, `stages/stgf1.tex`)
with TeX Live's engine and `-recorder`/`.fls` to discover opened files; include
dependencies recursively (fonts, `.map`, `.def`, etc.). Also include useful
extra packages selected manually. Keep a manifest/script in this repo once
implementation starts so the subset is reproducible.

## 7. Autocomplete, snippets and indentation

No LSP needed. Design a pragmatic local engine:

- **Static command/environment database:** curated LaTeX core + package
  command lists; optionally generated offline from TL `.sty` files into a
  compact data file, rather than parsing all packages at runtime on G3.
- **Project index (background):**
  - `\label` definitions and `\ref`/`\eqref`/`\pageref` targets,
  - `\cite` keys from `.bib` files and `\bibitem`,
  - `\newcommand`, `\renewcommand`, `\newenvironment`, `\def`,
  - `\input`/`\include` file names and `\includegraphics` file paths,
  - package names after `\usepackage{`.
- **Triggers:** typing `\`, `{`, or specific contexts:
  - `\begin{` → environments; `\end{` → match open env;
  - `\ref{`/`\eqref{` → labels;
  - `\cite{` → bib keys;
  - `\usepackage{` → package names;
  - `\includegraphics{` → image files.
- **Popup UI:** borderless `NSPanel`/custom window anchored at caret, showing
  filtered candidate list and short doc hint; arrow keys/Tab/Enter/Escape;
  no heavy table view on Puma if slow.
- **Snippets:** e.g. `\begin{itemize}...\end{itemize}`, `\frac{}{}`,
  `figure`/`table`/`tikz` templates; tab stops and placeholder jumps; Tab
  also advances snippet placeholders and indents when no popup.
- **Auto-pair / auto-indent:**
  - auto-close `{}` and `\begin{env}` with `\end{env}`,
  - indent after `\begin{...}`, `{`, `\item`, and outdent on `\end{...}`,
  - preserve indentation on Enter (and support Tab insertion/soft tabs).
- Keep completion fast and deterministic; avoid blocking the UI thread.

## 8. Formatting (Shift+Alt+F)

- Preferred: invoke `latexindent` on a temp copy/stdout, replace buffer with
  formatted output, preserve scroll and roughly preserve cursor line/column.
- If `latexindent` is unavailable or cannot run on Puma: built-in formatter
  subset covering environment indentation, brace indentation, `\item`, and
  basic alignment; clearly document behavioral difference.
- Must be a no-op-safe/undoable operation; never lose unsaved data if the
  subprocess fails.
- Test key event discovery on Puma/Tiger: Shift+Alt+F is Option+Shift+F on US
  layouts; handle both physical keycodes and menu shortcut.

## 9. Puma toolchain and research spikes

Before writing large amounts of app code, resolve these unknowns in order:

1. Inventory Puma: compiler/version, headers/libraries, disk, RAM, Perl,
   Python, existing `/usr/local` or package trees, network availability.
   (Puma SSH worked for AquaTerm; beware legacy SSH options/timeouts.)
2. Determine if TeXpresso `tiger` branch can build on Puma as-is or what
   fails. Check compiler dialect and dependencies (M0 probe: see
   [docs/PORTING-LOG.md](docs/PORTING-LOG.md)).
3. Evaluate/build a modern PPC 10.1 toolchain on the modern Mac or Puma; if
   impractical, scope a reduced backend. Keep a written result in this repo.
4. Prove `texpresso-xetex` on Puma compiling `test/simple.tex` (headless);
   then regenerate format cache and test a `_preamble.tex` document.
5. Assess MuPDF port effort for Puma; decide whether viewer uses MuPDF in
   driver or an alternative minimal renderer.
6. Only then flesh out editor UI around a known-working preview path.

## 10. Milestones and acceptance gates

Ordered Puma-first, with Tiger checked as compatibility:

1. **M0 — Environment & backend spike**
   - Puma toolchain inventory done; build/blocker report written.
   - `texpresso-xetex` headless compiles `test/simple.tex` on Puma.
   - Decision recorded on native viewer/MuPDF approach.
2. **M1 — Custom TeX tree**
   - Reproducible subset script/manifest covering every package in
     `_preamble.tex` + extras.
   - `kpsewhich` shim and format cache work on Puma; sample documents compile
     with TeXpresso engine. Package smoke-test list passes (modulo Sage/biber
     external outputs).
3. **M2 — Editor shell**
   - AquaTeX.app builds on Puma; opens/saves files, tabs, syntax highlighting,
     line numbers, basic menus/preferences.
   - Runs copy-only on G3; Tiger build works.
4. **M3 — TeXpresso live preview**
   - Child process protocol (`open`, `change-range`, log/output, flush,
     `synctex-forward`), debounced edits.
   - Native AppKit preview pane with split view; page render and update.
   - SyncTeX backward click jumps source.
5. **M4 — Productivity**
   - Autocomplete/snippets/project index/auto-indent/pairing.
   - Shift+Alt+F formatting with fallback.
   - Error list with jump-to-line.
6. **M5 — Tiger validation and polish**
   - Same source builds with Tiger toolchain; `DEVELOPMENT.md` updated;
     release packaging documented.

## 11. Open decisions for the user/future implementation

- Confirm `AquaTeX` as final name and whether/when to publish a remote.
- Decide where TeXpresso modifications live (branch/fork of
  `tux-linux/texpresso` vs. separate local repo); document required diff.
- Choose native viewer transport details (bitmap framing vs display list) and
  whether to invest in MuPDF port for Puma.
- Decide Puma toolchain strategy after the M0 spike.
- Decide SageTeX handling: require pre-generated `.sout`, exclude live Sage
  preview docs, or provide an external build workflow.
- Decide whether actual PDF export/pdflatex on Puma is in scope later (not
  needed for live TeXpresso preview; separate hard project).
