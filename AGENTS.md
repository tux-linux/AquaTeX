# AGENTS.md — AquaTeX handoff

You are picking up **AquaTeX**, a planned native LaTeX editor for Mac OS X
**10.1 Puma** and **10.4 Tiger** (PowerPC) with live preview via TeXpresso.

**Current state:** M0 (Puma backend spike) is in progress. The repository still
contains documentation only; no app source, build script, TeX tree, or
TeXpresso fork exists here yet. The branch is `main`, local only (no remote
configured).

**M0 findings so far (2026-12-18):** the Puma VM is a QEMU PowerPC 10.1 VM
with stock GCC 2.95.2 (`cc`/`c++`), GNU Make 3.79, Perl 5.6, zlib 1.1.3, and
no Python/git/TeX/ICU. The TeXpresso engine's C++ is C++98-compatible and
6/7 `.cpp` files already compile with stock GCC 2.95 (the 7th needs one
`static_cast` fix); 12/22 probed engine/main C files compile, the other 10
need C99-to-C89 cleanup. ICU usage is small and replaceable by a shim.
Dependency versions selected (FreeType 2.6.5, libpng 1.2.59, fontconfig
2.8.0, HarfBuzz 1.6.0, expat 2.0.1) and expat is built on Puma. **Read
[docs/PORTING-LOG.md](docs/PORTING-LOG.md) before continuing**; it records
every command, result, version rationale and open item.

## Read these first

1. [README.md](README.md) — project overview.
2. [DESIGN.md](DESIGN.md) — full feasibility analysis, architecture, protocol
   notes, TeX package plan, risks and milestones.
3. [docs/PORTING-LOG.md](docs/PORTING-LOG.md) — M0 running log, measurements,
   dependency choices and exact Puma state.
4. `~/Development/AquaTerm/DEVELOPMENT.md` — proven Puma/Tiger AppKit,
   build/debug/SSH workflow and caveats. Reuse its patterns and lessons.
5. `vendor/texpresso/EDITOR-PROTOCOL.md` — exact editor protocol.
6. `vendor/texpresso` — vendored TeXpresso hard fork at base commit
   `213d3aa8fd6d8d3ee34bd2a327b211df87d7089f` (branch `tiger`), already
   containing the user's Tiger/PPC work. Provenance in
   `vendor/texpresso/UPSTREAM.md`. This is the working source tree now.
7. `~/Development/latex-docs/sagetex-functions/_preamble.tex` — target
   package set.

## Hard rules / invariants

- **Puma-first.** Build and verify everything on Mac OS X 10.1 PPC first.
  Tiger support must come from the same source tree via small compatibility
  shims; never assume a Tiger-only API is okay on Puma.
- Use **Objective-C 1.0 + C**, manual retain/release, no ARC/GC/Swift, no
  modern-only AppKit APIs. Follow AquaTerm's build style and `build.sh`.
- **No secrets/passwords in this repo.** Machine credentials/SSH details stay
  in the local environment notes, not in git. Do not commit temporary logs or
  test artifacts.
- Do **not** attempt to build full TeX Live 2026 on Puma. Use TeX Live 2026
  *data files* subset + TeXpresso's own `texpresso-xetex` + a `kpsewhich`
  shim.
- Do not depend on SDL2 for the Puma viewer. Plan a native AppKit preview
  path; the existing Tiger SDL viewer is only an interim fallback.
- Keep the UI responsive on G3 hardware: no blocking compiles on the main
  thread; debounce TeXpresso edits (~150–300 ms); background project scanning.
  XDV parsing and preview rasterization must stay off the main thread so
  viewport updates never make typing lag.
- Never bundle the TeX format cache (`texlive-xelatex.ini.fmt`/.deps) in a
  production app.  The engine builds it on first run, and the status bar must
  clearly say it is building the cache (with elapsed time); it may take several
  minutes on a PowerBook.
- Do not overwrite unknown user changes in `~/Development/texpresso` or
  `~/Development/latex-docs`; these are existing working repos. TeXpresso is
  now vendored at `vendor/texpresso` (base `213d3aa`): make fork changes there
  and keep `vendor/texpresso/UPSTREAM.md` accurate. `~/Development/texpresso`
  stays as historical reference.
- Commit author/committer convention: the **author is the current model's
  own authoring identity**, one per model, as
  `<Model Name> <model@users.noreply.github.com>`. The committer is
  `Nicolas Mailloux <nicolecrivain@gmail.com>`. Never reuse another model's
  or previous session's authoring name.
  - The identity is the one given in the model's own system prompt. Do not
    copy it from `git log` or from a checkpoint: for example, `DeepSeek V4.1
    Flash 1214 Fast` authored an earlier commit and must not be reused.
  - Set both identities explicitly:
    `GIT_AUTHOR_NAME=... GIT_AUTHOR_EMAIL=... GIT_COMMITTER_NAME="Nicolas Mailloux" GIT_COMMITTER_EMAIL=nicolecrivain@gmail.com git commit ...`
  - `git commit --amend` keeps the old author unless `--reset-author` is
    passed.

## Ordered next tasks

Work top to bottom; record findings/blockers in this repo as you go — keep
[docs/PORTING-LOG.md](docs/PORTING-LOG.md) updated with what was tried, why,
commands and results.

### 1. M0 — Puma environment and TeXpresso backend spike

- [x] Check Puma VM reachability and inventory the guest:
  `uname -a`, `cc --version`, `which c++ g++ make perl python ...`, available
  libraries/headers, disk/RAM, any existing `/usr/local` or TeX trees.
  Use legacy SSH options and short timeouts; kill stale SSH masters if a
  connection stalls (see AquaTerm `DEVELOPMENT.md`).
- [x] Record exact Puma toolchain capabilities and blockers in
  `docs/PORTING-LOG.md`.
- [x] Determine what is required to compile `texpresso-xetex` and the
  frontend/driver for 10.1 PPC. Probe result: engine C++ is C++98 and
  compiles with stock GCC 2.95 except one `static_cast`; C files need
  C99-to-C89 cleanup; ICU usage is replaceable; no GCC 16 needed.
- [ ] Finish dependency bring-up on Puma (selected versions and rationale in
  `docs/PORTING-LOG.md`): FreeType 2.6.5, libpng 1.2.59, fontconfig 2.8.0
  (with expat 2.0.1 + freetype), HarfBuzz 1.6.0; probe `dpx/*.c`; implement
  ICU shim, disable/stub Graphite2, patch C99 issues and the `teckit` cast.
- [ ] Prove headless engine on Puma: compile `test/simple.tex` with
  `texpresso-xetex` (and driver if possible with dummy/headless mode).
- [ ] Assess MuPDF port difficulty for Puma and decide native viewer rendering
  approach. Design the minimal TeXpresso native-viewer protocol changes
  (dedicated pipe fd, framebuffer/PPM/raw/tile messages, sequence numbers).
- [ ] Gate: write a clear "Puma backend feasibility report" in this repo and
  only proceed to M2 after a viable preview path is proven or explicitly
  accepted as a fallback.

### 2. M1 — Custom TeX Live 2026 data subset

- [ ] Create a reproducible subset manifest/script (host-side) that copies
      only needed files from a modern TeX Live 2026 install.
- [ ] Cover every package/font used in
      `~/Development/latex-docs/sagetex-functions/_preamble.tex` plus chosen
      useful extras. Use `-recorder`/`.fls` closures from representative docs
      and add dependencies (maps, encodings, fonts, PGF/TikZ libs).
- [ ] Write the `kpsewhich` shim compatible with
      `kpsewhich --all -engine=xetex ls-R` (check
      `~/Development/texpresso/src/common/texlive_provider.c`).
- [ ] On Puma, generate/seed the `xelatex.ini` format cache with the exact
      Puma `texpresso-xetex` build; verify the TeXpresso provider finds files.
- [ ] Create a smoke-test document set covering `_preamble.tex` packages, and
      record results. Treat SageTeX (`\sage`/`\sagestr`) as requiring
      pre-generated `.sout`; biber/latexindent are later/fallback concerns.

### 3. M2 — AquaTeX editor shell

- [ ] Create `build.sh` (Puma/Puma-first; Tiger target later), Info.plist and
      minimal Cocoa app skeleton following AquaTerm's ObjC 1.0 style.
- [ ] Main window with editor (`NSTextView` + overlays), tabs or file list,
      open/save/save-as, recent files, menus, About/Preferences basics.
- [ ] Line-number gutter, LaTeX syntax highlighting over visible range,
      current-line highlight, basic find/replace.
- [ ] Custom split container or verified `NSSplitView` for editor/preview.
- [ ] Test on Puma VM, deploy copy to G3 (copy-only, no compiler there), and
      keep Tiger build working/compatible. Check logs (`/tmp/...`) for hidden
      selector exceptions as AquaTerm learned.

### 4. M3 — TeXpresso live preview integration

- [ ] Implement `AQTTeXProcess`: spawn TeXpresso with
      `-json -lines -texlive` (consider `-stream` + pause/register/open/resume
      at startup), non-blocking stdin/stdout handling on a background thread,
      safe termination.
- [ ] VFS sync: `open`, `change-range` (UTF-16 columns from NSTextView) or
      `change-lines`, debounce/coalesce edits; handle `reset-sync`; send
      `theme` and `synctex-forward`; manage `rerun`.
- [ ] Parse `truncate-lines`/`append-lines`/`flush` for log/output panel and
      `synctex` clicks; `input-file` tracking if useful for project index.
- [ ] Implement native viewer protocol between TeXpresso backend and AppKit
      `NSView` preview; automatic split pane with editor; page navigation,
      zoom/scale, SyncTeX click-to-source.
- [ ] Keep Tiger interim path (existing viewer + `move-window`) if needed,
      but Puma-first native viewer is the target.

### 5. M4 — Productivity features

- [ ] LaTeX command/environment/package completion database; snippets with
      tab stops; popup window anchored at caret; triggers after `\`, `{`,
      `\begin{`, `\ref{`, `\cite{`, `\usepackage{`, `\includegraphics{`.
- [ ] Background project index: labels, refs, citations/bib keys, macros,
      environments, input/image files; invalidate on save/change.
- [ ] Auto-indent (Tab/Enter), brace and `\begin`/`\end` auto-pairing.
- [ ] Shift+Alt+F formatting: call `latexindent` when available, otherwise
      native formatter subset; preserve undo/cursor; handle failure safely.
- [ ] Error list with jump-to-line from TeX log/output.

### 6. M5 — Tiger validation, docs, packaging

- [ ] Verify same source builds on Tiger with gcc 4.0.1 + `MacOSX10.4u.sdk`;
      adapt build.sh without breaking Puma.
- [ ] Update this repo's docs/DEVELOPMENT notes with build/test/release
      workflow for AquaTeX.
- [ ] Add release packaging checklist when ready (zip app, checksums,
      plist versions/LSMinimumSystemVersion 10.1 vs 10.4, test on Puma/G3 and
      Tiger G4).

### 7. Requested UI backlog

- [ ] Light/dark mode support for the editor and preview, including a preview
      theme/palette matching the editor (TeXpresso supports `(theme ...)`).
- [ ] Preview crop-to-content toggle, bound to `c` when the preview has focus,
      with a menu item/indicator.
- [ ] Zoom controls beyond the current menu items: keyboard shortcuts and a
      visible slider/control, plus zoom-to-fit behavior that is easy to reach.
- [ ] Keep first-run cache build status visible for multi-minute builds and
      show completion/errors clearly.

## Known pitfalls distilled from AquaTerm

- Puma SSH old algorithms; use legacy negotiation options and persistent
  socket carefully; clean stale masters/background commands. (See
  `~/Development/AquaTerm/DEVELOPMENT.md` for exact options.)
- Puma `scp` does not truncate existing destination files: `rm -f` target on
  guest before copying and verify byte counts. `tar` transfers use
  `COPYFILE_DISABLE=1` to avoid `._*`/AppleDouble junk; clean remote temps.
- Puma shell is `tcsh`; stderr redirect is `>&`, not `2>&1`.
- Puma GUI testing: launch detached with log redirection; check the log, not
  just "process alive". Use `/tmp/...` logs and clean up test PIDs/files.
  Automated sendkeys/screenshot helper worked on Puma VM, not reliably on G3.
- Puma AppKit: avoid unavailable selectors/APIs; explicitly invalidate/display
  when detached views are reattached; beware zero-initialized palette color 0
  (black) in newly exposed cell/canvas regions if doing custom grids.
- G3 iMac has no developer tools: build on the Puma VM, copy app only.
- Tiger test machine credentials/details are in local environment notes only;
  do not commit them.
- Real PowerBook test deployment: copy the clean packaged app archive to
  `/tmp` on the PowerBook, remove any old `/tmp/AquaTeX.app` before unzipping
  (so a stale cached-format directory cannot survive), kill existing
  `AquaTeX`/`texpresso-xetex` processes, unzip under `/tmp`, then relaunch
  `/tmp/AquaTeX.app`.  Copy the app bundle only, never the build tree.

## Current open questions for user

- Confirm final project name `AquaTeX` and remote repo destination later.
- Where should TeXpresso backend modifications live (fork/branch)?
- Is a network/remote backend acceptable only as fallback for Puma, or must
  Puma be fully offline/self-contained? (Current design assumes self-contained
  is the goal.)
- SageTeX documents: is shipping pre-generated `.sout` acceptable for preview?
- Is exporting final PDF / running full `pdflatex` on Puma in scope later, or
  is live TeXpresso preview the primary Puma target?
