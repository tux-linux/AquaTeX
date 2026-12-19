# AGENTS.md — AquaTeX handoff

You are picking up **AquaTeX**, a planned native LaTeX editor for Mac OS X
**10.1 Puma** and **10.4 Tiger** (PowerPC) with live preview via TeXpresso.

**Current state:** this repository contains design documentation only. No app
source, build script, TeX tree, or TeXpresso fork exists here yet. The branch
is `main`, local only (no remote configured).

## Read these first

1. [README.md](README.md) — project overview.
2. [DESIGN.md](DESIGN.md) — full feasibility analysis, architecture, protocol
   notes, TeX package plan, risks and milestones.
3. `~/Development/AquaTerm/DEVELOPMENT.md` — proven Puma/Tiger AppKit,
   build/debug/SSH workflow and caveats. Reuse its patterns and lessons.
4. `~/Development/texpresso/EDITOR-PROTOCOL.md` — exact editor protocol.
5. `~/Development/texpresso` branch `tiger` — tested Tiger/PPC TeXpresso
   branch and its local modifications.
6. `~/Development/latex-docs/sagetex-functions/_preamble.tex` — target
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
- Do not overwrite unknown user changes in `~/Development/texpresso` or
  `~/Development/latex-docs`; these are existing working repos. Prefer a fork
  or clearly documented branch/patch for backend changes.
- Commit author/committer convention used in sibling repos:
  author `DeepSeek v4.1 Flash 1214 <deepseek@users.noreply.github.com>`,
  committer `Nicolas Mailloux <nicolecrivain@gmail.com>` (or current user
  convention if told otherwise).

## Ordered next tasks

Work top to bottom; record findings/blockers in this repo (e.g. a
`NOTES.md` or update `DESIGN.md`) as you go.

### 1. M0 — Puma environment and TeXpresso backend spike

- [ ] Check Puma VM reachability and inventory the guest:
  `uname -a`, `cc --version`, `which c++ g++ make perl python ...`, available
  libraries/headers, disk/RAM, any existing `/usr/local` or TeX trees.
  Use legacy SSH options and short timeouts; kill stale SSH masters if a
  connection stalls (see AquaTerm `DEVELOPMENT.md`).
- [ ] Record exact Puma toolchain capabilities and blockers here/in DESIGN.md.
- [ ] Determine what is required to compile `texpresso-xetex` (C++17) and the
  frontend/driver (MuPDF, FreeType, HarfBuzz, graphite2, fontconfig, libpng)
  for 10.1 PPC. Test the existing tiger-branch Makefiles as a starting point,
  noting hard-coded `gcc-mp-16`/`/opt/local` assumptions.
- [ ] Decide/try the toolchain path: modern PPC 10.1 cross toolchain vs. newer
  compiler on Puma vs. reduced/minimal backend. Document the decision and
  evidence before investing in UI dependencies.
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

## Current open questions for user

- Confirm final project name `AquaTeX` and remote repo destination later.
- Where should TeXpresso backend modifications live (fork/branch)?
- Is a network/remote backend acceptable only as fallback for Puma, or must
  Puma be fully offline/self-contained? (Current design assumes self-contained
  is the goal.)
- SageTeX documents: is shipping pre-generated `.sout` acceptable for preview?
- Is exporting final PDF / running full `pdflatex` on Puma in scope later, or
  is live TeXpresso preview the primary Puma target?
