# AGENTS.md — AquaTeX handoff

AquaTeX is a native LaTeX editor for Mac OS X **10.1 Puma** and **10.4
Tiger** PowerPC, with live preview through a vendored TeXpresso headless
backend, SyncTeX, an embedded AquaTerm terminal tab, and a native AppKit
editor/preview UI.

**Current state:** working application, not a design spike.  It has been built
and run natively on Puma 10.1 (QEMU VM and G3 iMac) and Tiger 10.4.11
(PowerBook G4).  Repository remote: `tux-linux/AquaTeX` branch `main`.

## Implemented

- Native AppKit editor: line numbers, visible-range syntax highlighting,
  current-line highlight, tab-aware wrapping with hanging indents, horizontal
  scrolling when wrapping is off, undo/redo, open/save/save-as/recent files.
- Live preview in a native split pane via `aqx_xdv` (TeXpresso DVI parser,
  FreeType + CoreGraphics); async preview worker, zoom/fit, crop-to-content
  with fit-width scroll preservation, multi-page pager, SyncTeX marker with
  source-aware align/display-math row mapping.
- TeXpresso headless engine integration: bundled engine binary/texmf,
  persistent warm preamble snapshot, in-memory unsaved buffer serving,
  debounced/adaptive live compiles, stale-result suppression, engine crash
  trap and restart cooldown, process-group SIGKILL on quit.
- Completion popup (commands/environments/labels/citations/packages/macros/
  images), auto-pairing/`\begin...\end` expansion, auto-indent; Shift+Alt+F
  formatting with `latexindent` fallback and native formatter.
- Docked panel tabs: `Errors | Build Log | Terminal`.  Terminal embeds
  AquaTerm's `AQTTerminalView`/PTY session (single pane), lazily spawns one
  login shell per window in the document directory, keeps it alive while
  hidden, and terminates it on close/quit.  Terminal prefs are separate
  `AQXTerminal*` defaults; themes live in
  `~/Library/Application Support/AquaTeX/Terminal/Themes`.
- Dirty-document close/quit prompts (Save / Cancel / Don't Save) on both the
  window close button and Cmd+Q; first-run TeX format cache is built on demand
  and never bundled.
- Build/deploy: `build.sh 10.1` (Puma), `build.sh 10.4` (Tiger),
  `scripts/package-ppc-app.sh`, `scripts/deploy-ppc.sh` (modern Mac to a
  Puma/Tiger host over legacy SSH), `scripts/fetch-aquaterm.sh` (pinned
  AquaTerm commit into ignored `third_party/aquaterm/`),
  `scripts/build-pkg-deps.sh` (static LibreSSL/zlib/xz on target hosts) and
  `scripts/update-cacerts.sh` (monthly/deploy-time CA root refresh).
- Package manager: Toolbox/Packages tab backed by cached TeX Live tlpdb +
  CTAN captions, zlib-compressed runfile index, native LibreSSL HTTPS+HTTP
  downloader, user texmf tree + ls-R, plist inventory, dependency/orphan
  tracking, inline missing-.sty/.cls install with growing native progress
  sheet, and fingerprint-gated format-cache rebuilds; 37 package core tests
  plus the existing 75 checks (112 total) in `tests/run_tests.sh`.

## Read these first

1. [docs/BUILD.md](docs/BUILD.md) — step-by-step native builds, modern-Mac
   deployment to Puma/Tiger hosts, packaging, tests, G3/Tiger notes and
   troubleshooting.
2. [README.md](README.md) — project overview, features, limitations and
   repository layout.
3. [docs/PORTING-LOG.md](docs/PORTING-LOG.md) — chronological engineering log
   (every porting step, command results, measured timings, fixes).
4. [DESIGN.md](DESIGN.md) — original feasibility/architecture analysis
   (historical; current status lives in README/PORTING-LOG).
5. `~/Development/AquaTerm/DEVELOPMENT.md` — Puma/Tiger AppKit and SSH
   workflow notes.
6. `vendor/texpresso/EDITOR-PROTOCOL.md`, `SERVER-PROTOCOL.md`,
   `vendor/texpresso/UPSTREAM.md`.

## Hard rules / invariants

- **Puma-first.** Every feature must keep working on Mac OS X 10.1 PPC; Tiger
  support comes from the same source tree via small compatibility paths.
- Use **Objective-C 1.0 + C**, manual retain/release, no ARC/GC/Swift, no
  modern-only AppKit APIs. Keep source Tiger-compatible (no Puma-only API in
  shared paths; guard differences with `AQX_PUMA`/`AQT_PUMA`).
- **No secrets/passwords in the repository.** Machine access details stay in
  local environment notes; do not commit temporary logs, test artifacts,
  build trees or `third_party/aquaterm/`.
- Do not rely on MacPorts on Tiger; use system GCC 4.0.1 + 10.4u SDK and the
  staged FreeType prefix or `/usr/X11R6`.
- Do not attempt full TeX Live 2026 on Puma; use the staged architecture-
  independent TeX subset + TeXpresso `texpresso-xetex` + `kpsewhich` shim.
- Do not introduce SDL2 or MuPDF runtime dependencies; preview uses the
  native AppKit/CoreGraphics renderer.
- Keep UI responsive on single-CPU G3/G4: compiles/preview parse/raster stay
  off the main thread; avoid per-keystroke heavy work; keep engine child
  processes at background priority.
- Never bundle the TeX format cache (`texlive-xelatex.ini.fmt`/`.deps`); the
  engine creates it on first run and status shows cache progress.  A changed
  engine/cache layout rebuilds it (minutes on G3/G4); that is not a hang.
- Do not overwrite unknown user changes in `~/Development/texpresso`,
  `~/Development/latex-docs`, or other local repos.
- AquaTerm is a separate repository (`tux-linux/AquaTerm`); AquaTeX pins a
  commit in `scripts/fetch-aquaterm.sh` and compiles its embeddable sources.
  Make AquaTerm changes there first and bump the pin; do not vendor it into
  AquaTeX git.
- Commit author/committer convention: author is the current model's own
  authoring identity per the model system prompt; committer is
  `Nicolas Mailloux <nicolecrivain@gmail.com>`. Set both explicitly on every
  commit; do not amend another model's identity.
- Keep `docs/PORTING-LOG.md` updated with significant changes, verification
  results and workarounds.

## Remaining / next work

- Reproducible host-side TeX Live subset bootstrap/import script and
  manifest (current staged subset is packaged separately).
- Editor/preview light/dark theme synchronization.
- Embedded Terminal: optional split panes (no AquaTerm multi-tab UI) and a
  terminal preferences UI if desired; currently single pane with separate
  `AQXTerminal*` defaults/themes.
- Release packaging/versioning checklist (Puma/Tiger archives, plist
  `LSMinimumSystemVersion`, checksums, tags) and broader Tiger/G3 regression
  sweeps beyond the verified build/preview/close/quit flows.
- Further latency validation on G3/PowerBook with very large documents.

## Known pitfalls

- Puma/Tiger SSH uses legacy algorithms; use the option set in
  `scripts/deploy-ppc.sh` and clean stale ControlMaster sockets.  Old `scp`
  does not truncate destination files (`-O` legacy protocol; remove target
  first where needed).
- Shells differ: Puma default shell is `tcsh` (`>&` stderr redirect); use
  `ssh host sh <<'EOF'` for reliable POSIX snippets.
- `deploy-ppc.sh` needs `third_party/aquaterm` populated locally
  (`scripts/fetch-aquaterm.sh`) and stages toolchain/engine/texmf on the
  remote host under `~/Development/aqx/`.
- On Puma/Finder, app bundles need `SetFile -a B -t APPL -c '????'` in
  addition to `Info.plist`/`PkgInfo`; scripts set it.
- On Tiger, Apple tar emits `._*` AppleDouble entries for bundles/resources;
  `package-ppc-app.sh` sets `COPYFILE_DISABLE=1` and
  `COPY_EXTENDED_ATTRIBUTES_DISABLE=1`.
- AppKit: avoid unavailable selectors on Puma; explicitly invalidate/display
  detached/re-attached views; do not use Puma's private `NSTabView._layoutTabs`
  offset trick on Tiger (guarded).
- Dirty-document sheets: use `NSBeginAlertSheet(title, default, alt, other,
  window, delegate, didEndSelector, didDismissSelector, contextInfo, msg)`
  with the 3-argument `...:returnCode:contextInfo:` callback in the
  `didEndSelector` slot.  Wrong argument order crashed Tiger in
  `_NXDoLocalRunAlertSheet`.
- G3 iMac has developer tools and builds natively via `deploy-ppc.sh`, but
  builds are slow; avoid leaving integration tests (`test_compile_synctex` /
  `texpresso-xetex`) running in the background on G3.
- Tiger PowerBook has MacPorts installed; ignore it for AquaTeX builds.
- Clean up test PIDs, temp logs and remote `/tmp` tarballs after validation.
