# Vendored TeXpresso

This directory is a **vendored hard fork** of TeXpresso. It is not a
submodule and not a pristine copy: AquaTeX-specific modifications are made
directly here.

## Provenance

| Item | Value |
|---|---|
| Upstream project | TeXpresso (live rendering for LaTeX), MIT licensed |
| Upstream repository | `https://github.com/let-def/texpresso` |
| Local source repository | `~/Development/texpresso` (fork `tux-linux/texpresso`) |
| Branch | `tiger` |
| Base commit | `213d3aa8fd6d8d3ee34bd2a327b211df87d7089f` |
| Base commit date | 2026-12-07 |
| Base commit subject | `Make it work with nvim` |
| Vendored on | 2026-12-18 |
| Method | `git archive 213d3aa \| tar -x -C vendor/texpresso` (tracked files only, no `.git`) |

The `tiger` branch already contains the user's Tiger/PPC port work
(`7c2d18e` Make it compile, `4feb3e2` Non-working fix, `5e05bc8` Working,
`ea25f43` Remove debug logs, `213d3aa` Make it work with nvim).

## Why vendored

The Puma port needs changes in many places at once: C99-to-C89 cleanup of the
engine C sources, replacing ICU with a shim, disabling Graphite2, a Puma
build system that uses GCC 2.95 or the bootstrapped GCC 3.3, and eventually a
native-viewer protocol. Maintaining that as a patch stack rebased on a
fast-moving upstream is fragile. The repository now pins an exact base and
keeps the fork self-contained for reproducible Puma builds and AI handoff.

## Rules for this tree

- Keep `LICENSE` and copyright headers intact.
- Record every local change in a commit message or in the AquaTeX
  `docs/PORTING-LOG.md`; do not silently diverge.
- Third-party library patches (HarfBuzz, FreeType...) stay in
  `../../patches/`, because those are not TeXpresso code.
- AquaTeX's own compatibility code lives in `../../compat/`.
- To compare with upstream later: `git -C ~/Development/texpresso diff
  213d3aa -- src` (or archive the base commit and diff).

## Known local modifications

Applied so far (details in `../../docs/PORTING-LOG.md` and in git history):

- C99-to-C89 cleanup across `src/engine` and `src/common` (mixed
  declarations, `for` declarations, `_Noreturn`, designated initializers,
  anonymous unions/structs, missing `sys/uio.h`, one C++ cast).
- `src/include/common.h` + `src/common/utils.c`: variadic logging/abort
  macros replaced with C89 functions.
- `src/include/providers.h` and call sites: variadic `cache_path` /
  `tectonic_user_cache_path` macros replaced with explicit arrays.

- Puma GCC 3.3 build configuration (`UNAME=Darwin_CoreText_Disabled`,
  `-D__APPLE_CC__=1`, ICU shim include path, HarfBuzz/Graphite2 link line).
- Engine bring-up fixes: upstream `texlive_provider.c` use-after-`realloc`
  fixed; C89-hoist ordering regressions corrected in `xetex-ini.c`
  (`swap_items`/format write), `main.c` (`bootstrap_format` itex order and
  `ttstub_input_getc` local-fallback/refill order), `utils.c`
  (`cache_path_`/`mkdir_path`), `texpresso_protocol.c` (receives after
  sends), `xetex-xetex0.c` (`make_string` after name loop) and
  `dpx-dvi.c` (`parse_ident` after `skip_white`).
- TeXpresso frontend pieces used by AquaTeX (`sprotocol`, engine protocol
  client `engine_tex.c`, `state`/`fs`, `incdvi`, SyncTeX parser, `myabort`
  trap, abort/process-group tracking) are compiled headless into AquaTeX; the
  upstream MuPDF/SDL2 viewer GUI is **not** used.  AquaTeX renders XDV with
  its own native AppKit/CoreGraphics renderer (`src/aqx_xdv.c` + shim).
- Frontend mods for AquaTeX: engine abort trap via `aqx_engine_abort_trap`,
  `SIGPIPE` ignore, select fallback on Puma, engine/group PID tracking,
  snapshot barrier sync, source-aware SyncTeX forward search for align rows
  and trailing lines, and initial-sync owner workarounds in the embedded
  frontend/editor hooks.
- `src/dvi/vstack.c`: replaced anonymous-union designated initializers
  with assignments for GCC 3.3 compatibility (native renderer build).
- `src/dvi/dvi_prim.c` + `mydvi.h`: expose `dvi_set_text_thickness()` so
  AquaTeX's Settings dialog can override the fork's `TEXT_THICKNESS`
  environment variable live (`aqx_xdv_set_text_thickness()` in
  `src/aqx_xdv.c`); the environment fallback remains when no override is
  set.
- Engine `-texpresso` protocol mode is exercised by
  `../../tools/protocol-smoke.c` (see `docs/PORTING-LOG.md` Step 27).
