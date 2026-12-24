# AquaTeX Puma/TeXpresso porting log (M0)

This is the running, chronological record of the M0 backend porting spike.
It documents **what was tried, where, why, and what happened**, including
failed experiments and version choices, so a future developer does not have
to rediscover them. New entries go at the end; keep earlier entries intact
and correct any mistakes explicitly rather than silently rewriting history.

> Repository rule: no machine credentials, passwords or local SSH details in
> git. Logs below use placeholder names (`<puma>`, `<host>`). See the local
> environment notes / `~/Development/AquaTerm/DEVELOPMENT.md` for access.

## Baseline (before M0 work)

- Target ordering is **Puma (Mac OS X 10.1, PowerPC) first**, Tiger (10.4)
  second, one source tree.
- TeXpresso source under study: `~/Development/texpresso`, branch `tiger`,
  HEAD `213d3aa`.
  - Branch commits visible: `7c2d18e` Make it compile, `4feb3e2` Non-working
    fix, `5e05bc8` Working, `ea25f43` Remove debug logs, `213d3aa` Make it
    work with nvim.
  - The user has already tested TeXpresso successfully on a Tiger G4.
  - The `tiger` branch Makefiles hard-code `gcc-mp-16` / `g++-mp-16`,
    `/opt/local` and `-lMacportsLegacySupport`, and `src/engine/Makefile`
    passes `-std=c++17`. **Those are development-machine assumptions, not
    target requirements** (see the language probe below).
- Earlier design assumption (from `DESIGN.md`, before measurement) was that
  the engine likely needed C++17 and a modern compiler on Puma. **That
  assumption is contradicted by the measurements in this log**; see
  "Finding 1".

---

## 2026-12-18 — Step 1: Puma VM inventory

The Puma machine is a **QEMU-emulated PowerPC VM**. It is reachable from the
modern arm64 Mac. Existing AquaTerm notes cover the legacy SSH workflow.

### Reported facts

| Item | Observed |
|---|---|
| OS | Mac OS X 10.1, Build `5G64` (`sw_vers`) |
| Kernel | `Darwin localhost 1.4 ... RELEASE_PPC Power Macintosh powerpc` |
| Model / CPU | `hw.model = PowerMac3,1`; `hw.ncpu = 1` (single PPC CPU) |
| Memory | `hw.physmem = 1073741824` (1 GiB) |
| Disk | root has ~19.5 GB free (`df -k`: 20,969,672 KB total, 1,475,568 KB used at inventory) |
| C compiler | `cc` = `gcc (GCC) 2.95.2` (Apple `gcc-934.3`), driver uses `cpp-precomp` |
| C++ compiler | `c++` = GCC 2.95.2; no `gcc`/`g++` commands in PATH, only `cc`/`c++` |
| `make` | GNU Make 3.79 |
| Perl | 5.6.0 (no YAML::Tiny, Unicode::GCString, File::HomeDir) |
| Python | none (`python`, `python2`, `python3` not found) |
| Git | not installed |
| TeX tools | `pdflatex`, `kpsewhich`, `xetex`, `latexindent`, `sage` not installed |
| curl | 7.7.2 / OpenSSL 0.9.6b. Plain **HTTP works**; HTTPS request failed/returned nothing (old TLS). Download on the host instead. |
| Tar/zip | `/usr/bin/tar`, `/usr/bin/zip`, `/usr/bin/unzip`, gzip/gunzip present; **bunzip2 is missing** |
| `ls` | old `ls` has no `-h` option |
| Headers | `/usr/include` has 133 top-level entries (system headers installed; no `/Developer` directory) |
| zlib | system zlib 1.1.3: `/usr/include/zlib.h`, `/usr/include/zconf.h`, `/usr/lib/libz.1.1.3.dylib` + symlinks |
| ICU | **no** `/usr/lib/libicu*`, no ICU framework found |
| libstdc++ | `/usr/lib/libstdc++.a` present (GCC 2.95-era) |
| Other `~/Development` content | AquaTerm deployment files and a 313 MB `691-3451-A--Mac-OS-X-Developer-Tools--v2001-12--CD-.toast` (Dec 2001 Dev Tools image; same GCC 2.95 era, not a source of newer compilers) |

Notes / quirks confirmed while running commands:

- The login shell is `tcsh`. Shell snippets that use Bourne syntax or
  `2>&1` fail there; run scripts with `ssh <puma> 'sh' <<'EOF' ... EOF`
  (the heredoc is consumed by `/bin/sh`).
- `ls ... 2>/dev/null` in tcsh is parsed as extra arguments, producing
  confusing `ls: 2: No such file or directory`; use `sh` for redirects.
- The existing AquaTerm playbook rules still apply: old `scp` does not
  truncate existing files (remove destination first), use `COPYFILE_DISABLE=1`
  when tarring on macOS, and clean stale SSH masters.
- QEMU resource answer: 1 GB RAM is sufficient for now. Classic PPC machine
  types are effectively single-CPU, so extra vCPUs do not help. CPU speed
  only matters for large source builds (see build timings below).

### Tooling approach for M0 experiments

- Source archives are downloaded on the host (HTTPS) and copied to the Puma
  VM as tar/gzip streams over SSH because the Puma curl cannot do modern
  HTTPS and `bunzip2` is absent.
- Experimental directories on Puma (all under `/tmp`, **not persistent**;
  recreate from the steps here):
  - `/tmp/aqx-stage/` — TeXpresso `src/engine` + `src/include` probe tree
    and probe headers.
  - `/tmp/aqx-deps-src/` — extracted dependency source trees.
  - `/tmp/aqx-prefix/` — static dependency install prefix (`include/`, `lib/`).
  - `/tmp/aqx-build.log` — last build log (overwritten per step; copy/rename
    if a log must be preserved).

---

## 2026-12-18 — Step 2: TeXpresso engine language-level probe

### What was tested and how

Goal: determine how far the stock Puma GCC 2.95.2 can parse TeXpresso's
engine before spending time on a new compiler or large backports.

1. Staged `/Users/nicolas/Development/texpresso/src/engine` and
   `src/include` into `/tmp/aqx-stage` on Puma.
2. **Probe-only headers**: to isolate the language dialect of TeXpresso's own
   source, modern headers from the host's Homebrew (`harfbuzz 15.2.0`,
   `graphite2 3.3.1`, `fontconfig 2.18.4`, `freetype2 26.7.20`,
   `libpng 1.6.59`) were copied alongside minimal stub ICU headers
   (`unicode/{umachine,platform,utypes,ucnv,ubrk,ubidi}.h`).
   **These versions are not the target Puma libraries.** They were just
   parse-time scaffolding. Failures caused by modern headers are called out
   below.
3. Compiled each engine `.cpp` with `c++ -w <includes> -c file -o /tmp/aqx-t.o`
   on the Puma VM, and separately ran a host-side sanity check with
   `clang++ -std=c++98 -fsyntax-only` (Apple clang 21) against the same
   probe headers.
4. Compiled `src/engine/main/*.c` and `src/engine/engine/*.c` (22 files) with
   `cc -w <includes> -c ...` on Puma. `src/engine/dpx/*.c` (the remaining
   `.c` files in `src/engine`, which deal with PDF/PNG/Type1 output) were
   **not** probed in this round.

### Finding 1 — the engine is C++98, not C++17

Static scan of `src/engine`:

- No `nullptr`, `std::unique_ptr`, `std::shared_ptr`, `std::unordered_map`,
  `std::function`, `enum class`, `constexpr`, `decltype`, `std::move`,
  range-for or lambdas in the engine C++ sources.
- `std::` usage is only `string`, `map`, `list`, `pair`, `min`.
- `override`/`= default` grep matches were comments or unrelated identifiers
  (e.g., `default_rule_thickness`), not C++11 syntax.
- `src/engine/Makefile` sets `-std=c++17`, but the sources do not use
  C++11/14/17 language features. The flag can be dropped/replaced for the
  Puma build.

Host check: **7 / 7 `.cpp` files pass `clang++ -std=c++98 -fsyntax-only`**
(with the modern probe headers and stub ICU headers).

Puma stock `c++` (GCC 2.95.2) results:

| File | Result |
|---|---|
| `layout/xetex-XeTeXFontInst.cpp` | OK |
| `layout/xetex-XeTeXFontInst_Mac.cpp` | OK (empty/guarded on this target) |
| `layout/xetex-XeTeXFontMgr.cpp` | OK |
| `layout/xetex-XeTeXFontMgr_FC.cpp` | OK |
| `layout/xetex-XeTeXLayoutInterface.cpp` | OK |
| `engine/xetex-XeTeXOTMath.cpp` | OK |
| `engine/teckit-Engine.cpp` | **1 error**: `static_cast from 'void *' to 'const FileHeader *'` at line 2176; fixable with a C-style cast / corrected cast |

So **6 of 7 C++ files compile with unmodified stock GCC 2.95.2**, and the last
needs one line changed. A modern compiler such as GCC 16 is **not required**
for the engine's C++ dialect.

### Finding 2 — C sources need C99/C11-to-C89 cleanup for GCC 2.95

Tested 22 files in `src/engine/main` + `src/engine/engine`; **12 compiled
cleanly, 10 failed**. Error counts below are compiler diagnostic lines (they
include cascading errors; not all represent distinct fixes):

| File | Diagnostic lines | Root cause observed |
|---|---|---|
| `main/fork.c` | 15 | C99 designated initializers (`{ .iov_base = ... }`) in `struct iovec` array |
| `main/formats.c` | 2 | C99 mixed declaration after statement (`static char buf[80]` after `switch`) |
| `main/main.c` | 48 | C99 mixed declarations (`va_list ap` after `fprintf`), C99 `for (int i = ...)` declarations; some errors likely cascaded from `cpp-precomp` |
| `main/texpresso_protocol.c` | 23 | C11 `_Noreturn`, mixed declarations |
| `main/zlib_md5.c` | 7 | mixed declarations |
| `engine/xetex-ext.c` | 33 | modern graphite2 header uses `__attribute__` syntax GCC 2.95 cannot parse (probe-header artifact); re-check with old/stub header |
| `engine/xetex-ini.c` | 21 | mixed declarations (`ssize_t r` after statements), C99 loop declarations |
| `engine/xetex-output.c` | 16 | mixed declarations |
| `engine/xetex-synctex.c` | 91 | `__attribute__` annotations and C99 constructs (many cascades after first attribute error) |
| `engine/xetex-xetex0.c` | 32 | mixed declarations, C99 loop declarations |

These are mechanical compatibility issues (hoisting declarations, `#define`
fallbacks for `_Noreturn`/attributes, replacing designated initializers), not
algorithmic incompatibilities. A formatting/patch pass is still required and
was **not** done yet. `dpx` C sources still need the same probe.

### Finding 3 — ICU footprint is small and replaceable

Puma 10.1 has no ICU library or headers. ICU usage in the engine:

- `unicode/umachine.h`, `utypes.h`, `platform.h`: scalar types/macros.
- `unicode/ucnv.h`: code-page conversion (`ucnv_open`, `ucnv_close`,
  `ucnv_toUChars`, `ucnv_fromUChars`, `ucnv_toAlgorithmic`) used in
  `xetex-io.c`, `xetex-ext.c`, `xetex-XeTeXFontMgr_FC.cpp`.
- `unicode/ubrk.h`: ICU line-break iterator (`ubrk_open`, `ubrk_setText`,
  `ubrk_next`, `ubrk_close`) in `xetex-ext.c` for XeTeX linebreak locale
  support.
- `unicode/ubidi.h`: bidi paragraph runs (`ubidi_open`, `ubidi_setPara`,
  `ubidi_getDirection`, `ubidi_countRuns`, `ubidi_getVisualRun`,
  `ubidi_close`, constants) in `xetex-ext.c` and direction defaults in
  layout code.
- Probe result: with stub ICU headers declaring these APIs/types, all
  non-graphite C++ files compile; only the probe's modern headers caused
  other errors.

Plan: implement a small native **ICU shim** (in AquaTeX later) with:

- real UTF-8 / UTF-16 / UTF-32 / MacRoman conversion for the encoding names
  the engine requests (enough for TeX input/output), graceful fallback for
  unknown encodings;
- line-break iterator returning simple break positions (newline/space based
  fallback) — target French/LTR documents do not depend on ICU's complex
  script breaking;
- bidi implementation returning single LTR run for Latin/French text (RTL
  stub only if needed later);
- no Unicode normalization dependency there, because XeTeX handles its own
  normalization; note HarfBuzz's Unicode functions are handled separately
  below.

### Finding 4 — HarfBuzz / Graphite2

TeXpresso calls a broad set of HarfBuzz shaping, OT layout and OT math APIs
(including `hb_ot_math_*`, `hb_shape_plan_*`, `hb_buffer_serialize_glyphs`,
`hb_ot_layout_*`, `hb_font_get_face`, `hb_ot_tag_to_script`,
`hb_ot_tag_to_language`, `hb_unicode_funcs_create`).

Source-level check of HarfBuzz release source trees (downloaded to host):

| Version | True C++11 feature matches in `src/` (rough scan) | Has `hb_ot_math_*` | Built-in UCDN (`src/hb-ucdn`) |
|---|---|---|---|
| 0.9.19 / 0.9.40 | low (2, false positives) | no | n/a |
| 1.4.8 | low | yes | yes (7 files) |
| 1.5.1 | 3 (false positives) | yes | yes |
| 1.6.0 | 3 (only Windows `DirectWrite` `nullptr` + `_static_assert` macro text) | yes | yes |
| 1.7.6 | ~595 | yes | yes |
| 1.8.8 | ~616 | yes | yes |
| 2.0.0 | ~632 | yes | yes |

Therefore **HarfBuzz 1.6.0** was selected: newest release checked that is still
C++98-friendly, has the OT math API TeXpresso needs, and includes a built-in
Unicode database (UCDN), so no GLib/ICU Unicode-functions library is needed.
Caveat: TeXpresso's layout interface has `#if !HB_VERSION_ATLEAST(2,5,0)`
code that calls `hb_icu_get_unicode_funcs()` and wraps it; with HarfBuzz
1.6.0 + UCDN this must be patched to use HarfBuzz's default Unicode functions
(or a tiny stub), and the unused hb-icu include path adjusted. (Not patched
yet.)

Graphite2: engine code references `gr_*` APIs in
`layout/xetex-XeTeXLayoutInterface.cpp` and includes graphite2 headers
unconditionally in layout and `engine/xetex-ext.c`. The target documents use
OpenType/Type1 fonts, not Graphite fonts. Options: compile a tiny stub /
guard the Graphite path off, or port an old graphite2 if needed later.
HarfBuzz will be configured without graphite2. Not yet patched.

---

## 2026-12-18 — Step 3: dependency versions chosen

Versions were picked for **old-compiler + old-OS compatibility first**, while
still being modern enough for TeX Live 2026 font/package output. This is a
deliberate trade-off: latest releases expect C++11+ (HarfBuzz), newer
autotools/C99, or features absent in GCC 2.95.

Source archives downloaded on host (`/tmp/aqx-src`), extracted to
`/tmp/aqx-deps-src` and transferred to Puma as a gzipped tar:

| Component | Version | SHA-256 of downloaded archive | Why this version | Status |
|---|---|---|---|---|
| zlib | system 1.1.3 | n/a (preinstalled) | Already present with headers and dylib; API used by engine is stable. Avoids building another copy. | Available on Puma |
| expat | 2.0.1 | `847660b4df86e707c9150e33cd8c25bc5cd828f708c7418e765e3e983a2e5e93` | Only needed by fontconfig; small C89 XML parser; release tarball has a `configure` script; clean build on GCC 2.95. | **Built & installed** to `/tmp/aqx-prefix` (`libexpat.a`, headers) |
| freetype | 2.6.5 | `e20a6e1400798fd5e3d831dd821b61c35b1f9a6465d6b18a53a9df4cf441acf0` | Engine uses FreeType 2 APIs (`FT_Get_Advance`, `FT_Get_Sfnt_*`, etc.); 2.6.5 is a stable 2016 release that covers these and can be configured with no harfbuzz/png/bzip2 deps, while staying old enough for GCC 2.95. Fallback if it fails: 2.4.x. | Selected; build pending |
| libpng | 1.2.59 | `4bd4b5ce04ce634c281ae76174714fa02b053b573ac2181c985db06aa57e1e9e` | Last 1.2.x patch release; TeXpresso's `dpx/dpx-pngimage.c` is written in the pdfTeX-style libpng 1.2 API idiom (1.6 removed/changed several APIs and internals), and 1.2.x is C89-friendly. | Selected; build pending |
| fontconfig | 2.8.0 | `fa2a1c6eea654d9fce7a4b1220f10c99cdec848dccaf1625c01f076b31382335` | Engine uses a small Fc API subset (`FcInit`, `FcConfigGetCurrent`, `FcFontList`, `FcNameParse`, `FcObjectSet*`, `FcPattern*`, ...) that exists in early 2.x. 2.8.0 (2010) is conservative for old toolchains; needs expat + freetype. Fallback: 2.4.x. | Selected; build pending |
| harfbuzz | 1.6.0 | `5037ac0efc85a02a334965e66c1053d9dc9ed6833eae9739bd85bc33c83167c9` | Last C++98-clean era (1.7.6 jumps to heavy C++11), has OT math APIs and built-in UCDN Unicode functions. | Selected; build pending |
| ICU | none — shim | n/a | Puma lacks ICU; usage limited to small conversion/break/bidi set (see Finding 3). | Shim design only |
| graphite2 | none — stub/disable | n/a | Target docs use OpenType/Type1; only optional Graphite paths reference it. | Patch/stub pending |
| MuPDF, SDL2 | deferred | n/a | Needed only for the current frontend/viewer, not for the headless engine M0. Puma viewer will be native AppKit. | Out of M0 engine scope |

HarfBuzz configure intent (Puma): static build, `--with-ucdn=yes`,
`--with-glib=no`, `--with-icu=no`, `--with-graphite2=no`, no cairo/freetype/
fontconfig integration, docs/tests off.

### Why not "newer is better" or "GCC 16"

- Newer HarfBuzz (2.x) would force C++11 and a modern toolchain, while the
  engine itself does not need C++11.
- Building a modern GCC on a 1-CPU QEMU 10.1 PPC VM would be a separate,
  large porting project with uncertain payoff. Measurements show stock GCC
  2.95 already handles the C++ engine; patching the C99 constructs is the
  smaller risk.
- Using modern Homebrew libraries on Puma is impossible (ABI/OS mismatch);
  they were only parse-probe scaffolding, as noted above.

---

## 2026-12-18 — Step 4: expat built on Puma

Command run on Puma (via `sh` over SSH):

```sh
mkdir -p /tmp/aqx-prefix
cd /tmp/aqx-deps-src/expat-2.0.1
./configure --prefix=/tmp/aqx-prefix --disable-shared --enable-static \
  > /tmp/aqx-build.log 2>&1 \
  && make >> /tmp/aqx-build.log 2>&1 \
  && make install >> /tmp/aqx-build.log 2>&1
```

Result: exit 0. Installed:

```
/tmp/aqx-prefix/include: expat.h expat_external.h
/tmp/aqx-prefix/lib:     libexpat.a libexpat.la
```

No patches were needed for expat 2.0.1 with GCC 2.95 on 10.1.

---

## 2026-12-18 — Step 5: FreeType attempt and GNU Make bootstrap

Attempted FreeType 2.6.5 build on Puma with the stock GNU Make 3.79:

```sh
./configure --prefix=/tmp/aqx-prefix --disable-shared --enable-static \
  --without-zlib --without-bzip2 --without-png --without-harfbuzz
make
```

Result: configure completed, `make` stopped immediately in
`builds/toplevel.mk:43`:

```
*** FreeType's build system needs a Make program which supports $(value).  Stop.
```

FreeType's own `ChangeLog.23` confirms it needs GNU make 3.80 or newer for
`$(value ...)` / `$(eval ...)`. GNU Make 3.79 on Puma is too old.

Decision: **bootstrap GNU Make 3.81** into the local prefix
(`/tmp/aqx-prefix/bin/make`) and use it for the dependency builds.

- Why 3.81: it is a small, pure-C, post-3.80 release (3.80 introduced the
  required features; 3.81 is its bugfix release, from 2006); it is the least
  likely to drag in newer C99/gnulib requirements compared with later 4.x
  releases. If 3.81 ever fails on GCC 2.95, the fallback is 3.82/4.x or
  patching FreeType's makefiles.
- Archive: `make-3.81.tar.gz` from `https://ftp.gnu.org/gnu/make/`,
  SHA-256 `16b77de9f013bcd536b7bc1efbe314223aedfe250f9063e33cbb4dfd347215a2`.
- Archive members extract with top-level dir `make-3.81` (be careful: the
  uploaded tar had root `make-3.81`, not an `aqx-make/` wrapper).
- Build command: `./configure --prefix=/tmp/aqx-prefix && make && make install`
  with stock Puma `cc`. **Result: built and installed successfully**
  (`/tmp/aqx-prefix/bin/make`, `GNU Make 3.81`, `BUILD_RC=0`). Note: on
  macOS-created tarballs old `tar` also extracts a `PaxHeader/...` entry; the
  actual source directory here was `/tmp/make-3.81`.
- FreeType was retried with the new make. Configure and compilation setup
  proceeded, but the build then failed in a libtool step — see Step 7.

---

## 2026-12-18 — Step 6: auxiliary Puma developer tools (OpenSSH, bash, git)

User asked whether to also port modern OpenSSH, bash, and git to Puma "for
completeness". Assessment:

| Tool | Recommendation | Rationale / caveats |
|---|---|---|
| GNU Make 3.81 | **Do it now (required)** | Directly blocks FreeType 2.6.5 (and likely modern autotools-generated builds). Small C build; runs from `/tmp/aqx-prefix/bin` and can later move to `/usr/local`. Not a product dependency, a build-host tool. |
| bash (e.g., 3.2/4.x) | **Do it now (build-tool need — finding changed during M0)** | Initially assumed optional, but Step 7 found `/bin/sh` on 10.1 rejects `var+=value`, which modern libtool-generated scripts use (`func_append`). Without a real shell, every autotools dependency needs its generated libtool patched. Bootstrap bash 3.2 as the build shell; likely also convenient for scripts. |
| git | **Not recommended for now** | Modern git needs C99, newer zlib, OpenSSL/LibreSSL, curl, expat, and Perl modules; porting it with GCC 2.95 is its own project. It is not needed for AquaTeX development or deployment: canonical git lives on the modern Mac, and the proven workflow transfers tar/gzip over SSH. Old git 1.6/1.7 for "completeness" is possible later but very low value. |
| modern OpenSSH | **Not recommended as system replacement; defer** | Our legacy SSH client + ControlMaster socket works reliably. Replacing the Puma `sshd` risks losing the only remote-access path (and 10.1 service startup is old/fragile). A modern OpenSSH also needs modern OpenSSL + zlib + portability work on 10.1. If ever wanted, install a separate sshd under `/usr/local` on another port and keep the old sshd intact — never overwrite system sshd during M0. |
| pkg-config | Maybe later, trivial if needed | Puma lacks it; configure scripts can take env overrides. If fontconfig/HarfBuzz configuration becomes painful, build pkg-config or a tiny shim. |
| Python / newer Perl | Deferred | Python is a large port; Perl upgrade is tied to `latexindent`/SageTeX questions already covered by AquaTeX's fallback plans. |

Recommended order: **GNU make 3.81 → bash 3.2 (shell for libtool/autotools)
→ dependency library builds → engine link and `simple.tex` proof**. Optional
git and OpenSSH should not block M0 or the editor project.

### Step 7 — `/bin/sh` is zsh, libtool `+=` failure, bootstrap bash 3.2

After GNU Make 3.81 was built, FreeType 2.6.5 retried and progressed further,
then failed while building its libtool object:

```
func_append: command not found: hookable_fns+=
libtool:   error: 'func_options_prep' does not accept hook functions.
make: *** [.../objs/ftsystem.lo] Error 1
```

Investigation on Puma:

- `/bin/bash` does not exist.
- `/bin/sh` and `/bin/zsh` are the same 449,616-byte binary (zsh, Apple
  2001 build). `/bin/sh -c 'x=1; x+=2'` fails with
  `zsh: command not found: x+=2`.
- FreeType's generated `libtool` uses `func_append` implemented with shell
  `+=` append assignments, which zsh's sh emulation does not accept (POSIX sh
  does not have `+=`). This is a shell limitation, not a FreeType bug.

Options considered:

1. Patch every generated `libtool` (`func_append` → `eval "$1=\${$1}\$2"`).
   Works, but fragile and must be repeated for fontconfig/HarfBuzz/etc.
2. Run libtool with `/bin/zsh` native mode. Risky: generated scripts assume
   Bourne/POSIX sh semantics.
3. Bootstrap **bash 3.2** and use it as `SHELL`/`CONFIG_SHELL` for configure
   and make. Chosen.

Why bash 3.2:

- Bash 3.0 introduced `+=` assignments, so 3.2 supports what libtool needs.
- 2006-era release with a standard `configure` tarball, prior to the newer
  C99/gnulib assumptions of bash 5.x; good fit for GCC 2.95.
- Configure option `--without-bash-malloc` uses system `malloc` rather than
  bash's own allocator (portability/safety on 10.1).

Archive: `bash-3.2.tar.gz` from `https://ftp.gnu.org/gnu/bash/`,
SHA-256 `26c99025b59e30779300b68adb764f824974d267a4d7cc1b347d14a2393f9fb4`.
Extract top-level dir is `bash-3.2`. Status: configure/build started in
background on Puma; result to be recorded in the next update.

### Step 8 — bash 3.2 result

First build failed in `siglist.c`:

```
siglist.c:37: conflicting types for `sys_siglist'
/usr/include/signal.h:66: previous declaration of `sys_siglist'
```

Cause: 10.1's `signal.h` declares
`extern __const char *__const sys_siglist[NSIG];`, while bash's fallback
`siglist.c` declares `char *sys_siglist[NSIG];`. Bash's configure failed to
detect the system `sys_siglist` (it is exported by libSystem; a small test
program linked and printed "Interrupt"), so it compiled its own copy.

Fix: after configure, set `HAVE_SYS_SIGLIST 1` in `config.h` (patch applied to
the local build tree only):

```
sed 's|/\* #undef HAVE_SYS_SIGLIST \*/|#define HAVE_SYS_SIGLIST 1|' \
  config.h.orig > config.h
```

Result: `make && make install` succeeded (`BUILD_RC=0`). Installed
`/tmp/aqx-prefix/bin/bash` (GNU bash 3.2.0), and
`bash -c 'x=1; x+=2'` prints `x=12`, which is what libtool needs.

### Step 9 — FreeType 2.6.5 built

With GNU Make 3.81 and bash as `SHELL`, FreeType compiled until
`fttrigon.c`:

```
fttrigon.c:286: called object is not a function
```

Cause: `FT_PAD_ROUND` expands through `FT_TYPEOF`. GCC 2.95 accepts the
`__GNUC__ >= 2` branch, but its `__typeof__` support is insufficient, so the
macro degrades into a call on a non-function. The effective config header for
the unix build is `builds/unix/ftconfig.h` (not
`include/freetype/config/ftconfig.h`) because the Makefile passes
`-DFT_CONFIG_CONFIG_H="<ftconfig.h>" -I./builds/unix`.

Fix: require GCC 3 for `FT_TYPEOF`:

```
sed 's/#if ( __GNUC__ >= 2 /#if ( __GNUC__ >= 3 /' builds/unix/ftconfig.h
```

(Same edit applied to `include/freetype/config/ftconfig.h` for consistency.)
Documented in `patches/freetype-2.6.5-puma.md`.

Result: `make && make install` succeeded (`BUILD_RC=0`), installing
`libfreetype.a` and headers under `/tmp/aqx-prefix`.

### Step 10 — libpng 1.2.59 built

Configure initially refused to run:

```
configure: error: Your 'rm' program is bad, sorry.
```

This is automake's sanity check against the very old BSD `rm`; the suggested
escape hatch works:

```
ACCEPT_INFERIOR_RM_PROGRAM=yes ./configure ...
```

Full environment: `CONFIG_SHELL=/tmp/aqx-prefix/bin/bash`,
`PATH=/tmp/aqx-prefix/bin:$PATH`,
`./configure --prefix=/tmp/aqx-prefix --disable-shared --enable-static`,
then `make SHELL=... && make install`. There were non-fatal cpp-precomp
diagnostics from configure test programs, but `BUILD_RC=0`. Installed
`libpng.a`, `libpng12.a`, `png.h`, `pngconf.h`.

### Step 11 — fontconfig 2.8.0 built

Environment: bash as `CONFIG_SHELL`, make 3.81, `ACCEPT_INFERIOR_RM_PROGRAM=yes`:

```
./configure --prefix=/tmp/aqx-prefix --disable-shared --enable-static \
  --with-expat=/tmp/aqx-prefix \
  --with-freetype-config=/tmp/aqx-prefix/bin/freetype-config --disable-docs
```

`freetype-config` and expat headers/libs were already installed in the local
prefix. Only a warning (`new_str' might be used uninitialized`) was emitted.
`BUILD_RC=0`, installed `libfontconfig.a` and headers.

### Step 12 — HarfBuzz 1.6.0: GCC 2.95 blockers

Initial build failed on:

1. **Variadic macros** (`#define DEBUG_MSG(WHAT, OBJ, ...)`) — unsupported by
   GCC 2.95 ("badly punctuated parameter list in #define"). Confirmed with a
   minimal test: `#define F(a, ...) a` fails.
2. **`libkern/OSAtomic.h`** does not exist on 10.1 (HarfBuzz's `__APPLE__`
   atomic branch assumes it).

Patch set (saved in `patches/harfbuzz-1.6.0-puma.patch`, 11 files):

- Removed all `DEBUG_MSG`, `DEBUG_MSG_FUNC`, `DEBUG_MSG_LEVEL` call sites
  with a paren-balanced script (they are debug tracing only, compiled out by
  default), and removed their variadic macro definitions from
  `hb-private.hh`. No functional impact.
- Replaced `#define OT_LIST(...) __VA_ARGS__` with `#define OT_LIST(a) a`
  (all uses take a single argument).
- Configured with `CPPFLAGS=-DHB_NO_MT` so no atomic/OSAtomic implementation
  is needed. TeXpresso's engine is single-threaded, so this is safe.
- Passed `CXXFLAGS="-g -O2 -fno-rtti -fno-exceptions"` on the make command
  line to drop `-fvisibility-inlines-hidden` (invalid option in GCC 2.95).
- Guarded `likely`/`unlikely`'s `__builtin_expect` on `__GNUC__ >= 3`.
- Replaced the `ARRAY_LENGTH` array-reference template (not deduced by GCC
  2.95) with a macro returning `unsigned int` (the original template's
  return type; a signed variant broke `MIN` overload resolution).

After these patches, HarfBuzz gets much further but still fails on deeper
GCC 2.95 C++ template limitations, including:

```
hb-open-type-private.hh:688: call of overloaded `CastP (const char[5])' is ambiguous
hb-open-type-private.hh:708: default argument for template parameter for class enclosing ...
hb-open-type-private.hh:775: parse error before `>'
hb-open-type-private.hh:934: wrong number of template arguments (1, should be 2)
hb-open-file-private.hh:161: wrong number of template arguments (0, should be 1)
```

These are compiler-level limitations (default template arguments in nested
contexts, ambiguity resolution, template argument deduction), not simple
patches. Continuing HarfBuzz on GCC 2.95 would require an extensive and
fragile patch tail.

### Step 13 — decision: bootstrap GCC 3.3.6 on Puma

Because HarfBuzz is the critical shaping library, the alternative is a newer
C++ compiler. GCC 3.3.6 was chosen:

- GCC 3.3 is from the Mac OS X 10.2/10.3 era, so it understands old Darwin
  PPC and C++98 well, while being modern enough for HarfBuzz 1.6.
- 3.3.6 is the last 3.3 release (bugfixes).
- It can be bootstrapped by GCC 2.95.

Archive: `gcc-3.3.6.tar.bz2` from `https://ftp.gnu.org/gnu/gcc/gcc-3.3.6/`,
SHA-256 `1c1aa533c67e9da5e55ed4f5736258dc753466bd716bdae3fb88fb66e6ff1d7f`.

Configure (in `/tmp/gcc-objdir`, source `/tmp/gcc-3.3.6`):

```
./configure --prefix=/tmp/aqx-prefix --enable-languages=c,c++ \
  --disable-nls --disable-bootstrap --with-system-zlib --disable-shared
```

Result: configure succeeded for `powerpc-apple-darwin1.4`. `make` (with
`--disable-bootstrap`, i.e. a single stage using GCC 2.95) is running in the
background; log `/tmp/aqx-gcc-build.log`. This keeps Puma's stock linker and
assembler from the Dec 2001 Developer Tools. If the build succeeds, all
subsequent dependency and engine builds can use GCC 3.3, and the GCC 2.95
workarounds above become optional history.

Status: build launched; result pending.

### Step 14 — dpx probe and complete C-source status

Probed `src/engine/dpx/*.c` (71 files) with stock GCC 2.95 and the staged
probe headers:

- with default `cpp-precomp`: 69 pass, 2 fail
  (`dpx-dvi.c`: C99 mixed declaration; `dpx-pngimage.c`: cpp-precomp
  mishandling of `png.h` prototypes).
- Re-probing everything with `-no-cpp-precomp` gives a much more accurate
  picture: **83 of 93 C files compile**; the 10 failures are all mechanical
  C89 issues, not missing APIs:

| File | Issue |
|---|---|
| `main/fork.c` | C99 designated initializers for `struct iovec` |
| `main/formats.c` | mixed declaration |
| `main/main.c` | mixed declaration (`va_list`), C99 `for (int ...)` |
| `main/texpresso_protocol.c` | C11 `_Noreturn`, mixed declarations |
| `main/zlib_md5.c` | mixed declaration |
| `engine/xetex-ini.c` | mixed declaration |
| `engine/xetex-output.c` | mixed declaration |
| `engine/xetex-synctex.c` | mixed declaration |
| `engine/xetex-xetex0.c` | mixed declaration |
| `dpx/dpx-dvi.c` | mixed declaration |

`-no-cpp-precomp` also makes `engine/xetex-ext.c` compile (the earlier
graphite2 `__attribute__` errors came from cpp-precomp, not GCC itself).
Conclusion: the C side is a small, well-defined C99-to-C89 cleanup patch,
independent of the C++ compiler question.

### Step 15 — ICU shim written

Created in this repository:

- `compat/icu-shim/include/unicode/{umachine,platform,utypes,ucnv,ubrk,ubidi}.h`
- `compat/icu-shim/src/icu_shim.c`

Scope: types (`UChar`, `UChar32`, `UBool`, `UErrorCode`), UTF-8/UTF-16/UTF-32
and legacy single-byte converters (US-ASCII, Latin-1, MacRoman, Windows-1252),
`ucnv_toAlgorithmic` for UTF-32 native endian, a space/newline line-break
iterator, and an LTR-only bidi stub. Host-side verification:
`clang -std=c89 -pedantic -Wall -Wextra` compiles it with no warnings. It has
not yet been linked into the engine.

### Step 16 — vendoring TeXpresso

Decision (user-approved): TeXpresso is now a **vendored hard fork** at
`vendor/texpresso` instead of an external checkout plus patches.

- Base: local `~/Development/texpresso`, branch `tiger`, commit
  `213d3aa8fd6d8d3ee34bd2a327b211df87d7089f` (2026-12-07, "Make it work with
  nvim"), copied with `git archive` (tracked files only).
- Provenance and working rules: `vendor/texpresso/UPSTREAM.md`.
- Rationale: the port touches engine C sources, ICU replacement, Graphite2,
  HarfBuzz, build flags and later the viewer protocol. A patch stack rebased
  on fast-moving upstream is fragile; a pinned self-contained tree is
  reproducible for Puma builds and AI handoff.
- Third-party patches (HarfBuzz, FreeType) remain under `patches/`; our
  compatibility sources remain under `compat/`.
- The experimental work copy used for C89 checking (`/tmp/texp-work`) came
  from the same commit, so its diffs apply to the vendor tree.

Commit convention update: the author identity is per-model (this session:
`SubQ Savant 1.4 Free <subq@users.noreply.github.com>`), committer
`Nicolas Mailloux <nicolecrivain@gmail.com>`.

### Step 17 — C99-to-C89 cleanup of the engine and common library

Goal: make the vendored TeXpresso sources compile with stock GCC 2.95 as well
as with newer compilers. Work was done on a copy of the same base commit and
then applied to `vendor/texpresso`; the AquaTeX repo is now the source of
truth.

Method:

- `scripts/fix_c99.py`: drives clang's `-Wdeclaration-after-statement` one
  warning at a time and moves the offending declaration (with initializer) to
  the top of its enclosing block. It refuses to move declarations out of
  `switch` bodies (would change control flow).
- `scripts/fix_forint.py`: rewrites `for (TYPE name = init; ...)` into a C89
  declaration at block top plus `for (name = init; ...)`.
- Every automated move was then re-checked by hand for ordering bugs: a
  hoisted declaration must not move above a declaration or assignment it
  depends on. Several such cases were corrected by hand (e.g. `cached`
  before `fopen`, `strm` before `inflate`, `build_date` before
  `tt_run_engine`).
- Final check: all **93** engine C files and all **3** common C files pass
  clang `-std=gnu89 -Wdeclaration-after-statement` with no diagnostics, and
  the touched files compile with GCC 2.95 on Puma.

Main classes of changes:

- mixed declarations/statements hoisted;
- C99 `for` declarations hoisted;
- C11 `_Noreturn` removed from `texpresso_protocol.c`;
- designated initializers in `main/fork.c` replaced with assignments;
- anonymous union/struct members flattened (`txp_input` in `main/main.c`,
  `picohash_ctx_t` in `main/picohash.h`) keeping member names unchanged;
- `#include <sys/uio.h>` added for `struct iovec`;
- `static_cast<void*>` to `FileHeader*` replaced by `reinterpret_cast`
  (`teckit-Engine.cpp`);
- variadic macros in `src/include/common.h` replaced by functions
  (`do_abortf_`, `log_proc`, `log_func`, `log_result`) implemented in
  `src/common/utils.c` (no caller function name in log output);
- `cache_path(...)` and `tectonic_user_cache_path(...)` variadic macros with
  compound literals removed; call sites build explicit NULL-terminated
  arrays.

Result on Puma: `main.c`, `fork.c`, `picohash.h` users, `texlive_provider.c`,
`utils.c`, `tectonic_provider.c` and all previously fixed engine files compile
with stock GCC 2.95 (`-no-cpp-precomp`).

### Step 18 — GCC 3.3.6 bootstrap: fixes needed to build with GCC 2.95

The bootstrap needed several workarounds. All were applied to the throwaway
build tree on Puma (`/tmp/gcc-3.3.6`, `/tmp/gcc-objdir`); they should be
captured as a patch file before the VM is wiped.

1. **`-no-cpp-precomp`** in `CFLAGS`. With Apple's `cpp-precomp`, GCC's own
   `builtin-attrs.def` / `builtins.def` macro expansion fails
   (`ATTR_FORMAT_SCANF_2_0 undeclared`). The flag switches to the standard
   preprocessor.
2. **`gcc/cppinit.c`**: the trigraph table used character literals as macro
   arguments (`s('(', '[')`), which GCC 2.95's preprocessor mis-parses. It
   was rewritten as explicit assignments (runtime branch) and the
   designated-initializer branch forced off (`#if 0`).
3. **`gcc/cpphash.h`**: with that change the table is non-const, matching the
   `extern unsigned char _cpp_trigraph_map[...]` declaration.
4. **`-DHAVE_DESIGNATED_INITIALIZERS=0`** in stage-1 `CFLAGS`. GCC 2.95 does
   not accept C99 `[index] = value` array designators, which the generated
   configuration otherwise enables (dwarf2asm.c and others).
5. **`SHELL=<bash>` exported** when running make. `fixincludes` otherwise
   invokes `/bin/tcsh` (the login shell) and fails. GNU Make 3.81 and bash 3.2
   from the local prefix are used throughout.

After these, `xgcc` and `g++` were produced and the build moved on to the
runtime libraries (`libgcc`, `libstdc++`).

### Step 19 — GCC 3.3.6 built and installed; HarfBuzz 1.6.0 built

**GCC 3.3.6** finished building on Puma. The install step failed only in the
soft-float multilib (`libsupc++.la` install), but the default multilib
compiler and libstdc++ were complete. Fixes applied to make it usable:

- `ranlib` on the copied `libstdc++.a` / `libsupc++.a` (the linker complained
  the archive table of contents was out of date).
- Manually installed the libsupc++ headers that the failed soft-float install
  had not copied (`exception`, `new`, `typeinfo`, `exception_defines.h`) into
  `/tmp/aqx-prefix/include/c++/3.3.6/`, and the two libraries into
  `/tmp/aqx-prefix/lib/`.
- Smoke test: `g++ t-gpp.cpp && ./t-gpp` with `std::map`, `std::string`,
  `std::cout` prints `g++ 3.3 works 42`.

**HarfBuzz 1.6.0** was then built with GCC 3.3 (pristine release tree plus
patches). The exact patch is saved as
`patches/harfbuzz-1.6.0-gcc33.patch` (198 lines, 3 files). Changes:

1. `hb-buffer-private.hh`: removed `HB_PRINTF_FUNC(3, 4)` from the inline
   `message()` definition. GCC 3.3 cannot parse a printf attribute on an
   in-class inline definition with an ellipsis.
2. `hb-open-type-private.hh`:
   - `CastP`: dropped the const/non-const overload pair (GCC 3.3 cannot rank
     them for const pointers and once ICE'd on the SFINAE workaround) and kept
     one overload using a C-style cast; the const call sites (`_NullPool`,
     `_Null##Type`, `base` in `lock_instance`) use explicit
     `reinterpret_cast<const Type *>`.
   - `CastR` and `StructAfter`: collapsed const/non-const pairs into single
     overloads using C-style casts (49 `StructAfter` uses).
   - `OffsetTo::serialize`: `c->start_embed<Type>()` → `c->template
     start_embed<Type>()` (dependent template name).
   - `operator+`: C-style cast to keep the non-const overload building with
     GCC 3.3.
3. `hb-private.hh`: `HB_INTERNAL` visibility attribute only for `__GNUC__ >= 4`
   (GCC 3.3 on Darwin rejects it in some positions).

Build environment: `CPPFLAGS=-DHB_NO_MT` (no `libkern/OSAtomic.h` on 10.1;
single-threaded engine), `CXXFLAGS="-g -O2 -fno-rtti -fno-exceptions"` (drops
the unsupported `-fvisibility-inlines-hidden`), GNU Make 3.81, bash 3.2.

Result: `BUILD_RC=0`, `/tmp/aqx-prefix/lib/libharfbuzz.a` installed.

### Step 20 — Graphite2 1.2.4 chosen and patched

Graphite2 1.3.14 (current) uses C++11 (`enum flags_t : uint16`, lambdas,
`nullptr`), which GCC 3.3 cannot compile. Earlier releases were checked:
1.3.0 and 1.2.4 have no real lambdas or `nullptr` (apparent matches were
`operator[]` overloads); **1.2.4** was selected as the newest C++98-clean
release. It has no `configure` script, so it is compiled directly:

```sh
g++ -O2 -DGRAPHITE2_NTRACING -DGRAPHITE2_STATIC \
    -Iinclude -Isrc -Isrc/inc -c src/*.cpp
ar cr libgraphite2.a obj/*.o && ranlib libgraphite2.a
```

Patches needed so far for GCC 3.3:

- `src/inc/Segment.h`, `Face.h`, `Font.h`: `struct gr_X : public
  graphite2::Y {}` triggered "base with only non-default constructor in
  class without a constructor". Added a private undefined default constructor
  to `gr_segment`, `gr_face`, `gr_font` (these handle types are never
  constructed directly).
- `src/inc/Main.h`: `GR_MAYBE_UNUSED` set to empty; GCC 3.3 rejects
  `__attribute__((unused))` after a parameter name in these definitions.
- `src/call_machine.cpp`: `reinterpret_cast<ip_t>(*++ip)` → C-style cast;
  GCC 3.3 forbids cast between pointer-to-object and pointer-to-function.

### Step 21 — engine build with GCC 3.3; ICU and Graphite2 integration

The vendored engine was built on Puma with GCC 3.3, HarfBuzz, FreeType,
fontconfig, libpng, expat and the ICU shim. Command summary (from
`src/engine`):

```
make SHELL=<bash> UNAME=Darwin_CoreText_Disabled PKG= \
  _CC=gcc _CXX=g++ _LD=g++ \
  CFLAGS="-O2 -D__APPLE_CC__=1 -Iinclude -Ilayout -Idpx -I<icu-shim> \
          -I<prefix>/include/freetype2 -I<prefix>/include" \
  CXXFLAGS="-O2 -std=c++98 -D__APPLE_CC__=1 ..." \
  LDFLAGS="-L<prefix>/lib -lharfbuzz -lgraphite2 -lfreetype \
           -lfontconfig -lpng -lexpat -lz -lm"
```

Findings and patches:

- `TargetConditionals.h` on 10.1 only recognizes Apple compilers. Adding
  `-D__APPLE_CC__=1` satisfies it for our GCC 3.3 build.
- `graphite2/Font.h`, `Segment.h` are needed by the engine. Graphite2 1.2.4
  was built (Step 20) and installed into the local prefix.
- Engine patch: `xetex-XeTeXLayoutInterface.cpp` used
  `hb_icu_get_unicode_funcs()` (the `!HB_VERSION_ATLEAST(2,5,0)` path). Since
  our HarfBuzz is built without ICU, this was changed to
  `hb_unicode_funcs_get_default()` (UCDN in our build). This is a real
  AquaTeX fork change and is recorded in the vendored tree.
- `hb_graphite2_face_get_gr_face` is undeclared when HarfBuzz is built
  without Graphite2. HarfBuzz is therefore being rebuilt with
  `--with-graphite2=yes`; Puma has no pkg-config, so a tiny shell
  `pkg-config` stand-in (answering only for graphite2) was installed in the
  local prefix.

### Step 22 — texpresso-xetex built and runs on Puma

After HarfBuzz was rebuilt with Graphite2 support and the C dependency stack
was rebuilt with GCC 3.3, the whole engine linked on Puma:

```
/tmp/texpresso-src/build/texpresso-xetex   11,646,748 bytes, BUILD_RC=0
```

Running it prints the usage text; it then reports `kpsewhich` missing, which
is expected because no TeX distribution exists on Puma yet. The engine
executes, so the PPC build is real.

Final fixes that closed the link:

1. **Static link order**: `-lfontconfig` must come before `-lfreetype`
   (fontconfig references FreeType symbols). Final order:
   `-lharfbuzz -lgraphite2 -lfontconfig -lfreetype -lexpat -lpng -lz -lm`.
2. **`extern "C"` in the ICU shim headers** (`ucnv.h`, `ubrk.h`, `ubidi.h`):
   without it, C++ callers expected mangled C++ symbols while `icu_shim.c`
   exported C symbols.
3. **`compat/puma-libc/compat.c`**: 10.1 libc lacks `strtoll`, `stpcpy` and
   `getline` (Tiger libc has them; the `tiger` branch had relied on
   MacPorts' LegacySupport). The compat file implements them for Puma.
4. **Rebuilt all C dependencies with GCC 3.3** (expat, FreeType, libpng,
   fontconfig). Mixing GCC 2.95-built libraries with GCC 3.3 code pulled in
   old-libgcc symbols (`restFP`, `saveFP`). FreeType's
   `FT_CONFIG_OPTION_POSTSCRIPT_NAMES` was enabled for fontconfig's
   `FT_Has_PS_Glyph_Names` reference.
5. **Graphite2 1.2.4** installed to the prefix; HarfBuzz rebuilt with
   `--with-graphite2=yes` using the local `pkg-config` stand-in, and
   `hb-graphite2.h` copied into the prefix.
6. Engine patches in the vendored tree for HarfBuzz 1.6 API differences:
   `hb_unicode_funcs_get_default()` instead of `hb_icu_get_unicode_funcs()`,
   `hb_ot_layout_script_find_language()` instead of
   `hb_ot_layout_script_select_language()`, and dropping the `hb-icu.h`
   include.

Archived patch files (all applied on Puma during this spike):

| Patch | Contents |
|---|---|
| `patches/gcc-3.3.6-puma.patch` | cppinit trigraph table, cpphash constness, libstdc++ `cctype`/`ctype_inline` old-Darwin fixes |
| `patches/graphite2-1.2.4-puma.patch` | private ctors for `gr_segment`/`gr_face`/`gr_font`, empty `GR_MAYBE_UNUSED`, C-style function-pointer cast |
| `patches/harfbuzz-1.6.0-gcc33.patch` | CastP/CastR/StructAfter overload collapses, dependent-template keyword, attribute/visibility guards |
| `patches/harfbuzz-1.6.0-puma.patch` | earlier GCC 2.95 attempt (kept for history) |
| `patches/freetype-2.6.5-puma.md` | `FT_TYPEOF` GCC-version guard |

GCC/bootstrap notes that are commands rather than source patches:

- `-no-cpp-precomp`, `-DHAVE_DESIGNATED_INITIALIZERS=0` for the stage-1
  compiler flags.
- `SHELL` and `CONFIG_SHELL` set to bash 3.2, GNU Make 3.81.
- `ACCEPT_INFERIOR_RM_PROGRAM=yes` for automake-based configure scripts on
  10.1's old `rm`.
- libstdc++ headers/libraries installed manually after the soft-float
  multilib install failure (`ranlib` the archives).
- `-D__APPLE_CC__=1` for 10.1's `TargetConditionals.h` when compiling with
  non-Apple GCC 3.3.

A real PowerBook G4 running 10.1.5 was later made available at the user's
site. It was only inspected (it is a production machine); no builds were
left there yet.

### Step 23 — persisting the Puma toolchain

`/tmp` on the VM is not a durable location, and rebuilding the toolchain every
time is not viable. The installed prefix was moved to:

```
~/Development/aqx-toolchain          (on Puma, durable home directory)
/tmp/aqx-prefix -> ~/Development/aqx-toolchain   (symlink)
```

The symlink matters: GCC and the other binaries were installed with
`--prefix=/tmp/aqx-prefix`, and GCC bakes absolute paths (headers,
`lib/gcc-lib`, ...) into the driver. Restoring means:

```sh
# on Puma
cd ~/Development
tar xzf aqx-toolchain-darwin10.1-ppc.tgz   # if restoring from backup
ln -sfn ~/Development/aqx-toolchain /tmp/aqx-prefix
```

A host-side backup was pulled out of the VM (not committed to git, 22 MB):

```
/Users/nicolas/Development/aqx-toolchain-darwin10.1-ppc.tgz
```

The built engine binary was also saved on Puma at
`~/Development/aqx-builds/texpresso-xetex-2026-12-19` (11.6 MB) so it survives
a `/tmp` cleanup.

Contents of the toolchain: GCC 3.3.6 (`gcc`, `g++`, `cpp`, libstdc++),
GNU Make 3.81, bash 3.2, HarfBuzz 1.6.0 (with Graphite2), Graphite2 1.2.4,
FreeType 2.6.5, fontconfig 2.8.0, libpng 1.2.59, expat 2.0.1, and the
`pkg-config` stand-in.

### Step 24 — M1: TeX Live 2026 subset + kpsewhich shim; simple.tex runs on Puma

**Host TeX Live.** No TeX existed on the development Mac, so TeX Live 2026
was installed user-local (`~/texlive/2026`) with `install-tl` using
`scheme-basic`, then `tlmgr install xetex`. Additional packages were installed
automatically from a smoke document by
`scripts/install-tex-deps.sh`: it runs `xelatex -recorder`, parses
`File \`X' not found`, finds the owner with `tlmgr search --global --file`,
installs it, and repeats (18 iterations for the target preamble). `babel-french`
and `datetime2-french` were installed manually because they are option errors,
not missing files.

**SageTeX.** The user asked to drop it: it is not needed, and it is no longer
in TeX Live 2026 (it exists on CTAN). The real preamble was not modified; a
local copy with `\usepackage{sagetex}` removed is used for the subset work.

**Subset.** `scripts/make-tex-subset.sh` takes one or more `.fls` recorder
files (a document, the `xetex -ini xelatex.ini` format generation, and
`simple.tex`), copies every `INPUT` file under `texmf-dist` preserving its
relative path, supports extra files or directories, and generates a standard
kpathsea `ls-R`. Current tree: **411 files, ~21 MB** (includes the Latin
Modern OTF set, `tex-ini-files/xelatex.ini`, the base `size*.clo` and
`tex-text.tec`).

**kpsewhich shim.** `scripts/puma-kpsewhich` implements exactly what
TeXpresso's provider invokes (`--all -engine=xetex ls-R`) and a simple
filename lookup. It is installed as `~/Development/aqx-texmf/bin/kpsewhich`
on Puma (`AQ_TEXMF` selects the tree).

**Puma result.** With the subset deployed to `~/Development/aqx-texmf` and
the engine binary from M0:

- `texpresso-xetex -texlive simple.tex` generated its own format from
  `xelatex.ini` on first run (into `~/.cache/texpresso`), then compiled the
  document.
- Output: `simple.texsimple.xdv`, 1 page, 3276 bytes, `ENGINE_RC=0`,
  **0 warnings**.
- The XDV was copied to the host and converted with TeX Live's `xdvipdfmx`
  to a valid 17,770-byte PDF.
- The only remaining message is the non-fatal
  `!! No syntax for the current directory could be found` printed once by
  `latex.ltx` during format generation.

**Bugs found and fixed during this bring-up** (all in `vendor/texpresso`,
committed in this repo):

1. `src/common/texlive_provider.c` `add()`: captured a pointer into the
   entries buffer before `realloc`, then wrote through it after the buffer
   could have moved. This was the source of the malloc "modified after
   being freed" corruption. Upstream bug.
2. `src/engine/engine/xetex-ini.c` `do_dump()`: the C89 hoist moved
   `ttstub_output_write` **before** `swap_items`, writing unswapped data on
   big-endian PPC. Restored the original order (endianness regression).
3. `src/engine/main/main.c` `bootstrap_format()`: `tt_run_engine` had been
   hoisted above `in_initex_mode = true`, so the bootstrap ran in normal mode
   and aborted opening a nonexistent format. Restored the order.
4. `src/common/utils.c` `cache_path_()`: `len` was initialized before
   `baselen` was computed, corrupting the cache path.
5. `src/common/utils.c` `mkdir_path()`: `mkdir` was called before the path was
   truncated at each slash. Restored the original order.

Lesson: every automatic C89 hoist whose initializer has side effects must be
checked against the original statement order. The complete engine diff
against the base commit should be reviewed before trusting the tree.

### Step 25 — follow-up audit of every C89 hoist

After the endianness and bootstrap regressions, the complete engine diff
against the base commit was reviewed hunk by hunk, looking for declarations
whose initializer has side effects and was moved above the statements it
depends on. Three more real regressions were found and fixed:

1. **`src/engine/engine/xetex-xetex0.c`** (`start_input` / name-building):
   `str_number Result = make_string();` had been moved above the loop that
   fills `str_pool` with the UTF-16 name. `make_string()` consumes the pool,
   so it must run after the loop. Restored.
2. **`src/engine/main/texpresso_protocol.c`**: in `txp_open`, `txp_read`,
   `txp_gpic`, `txp_mtime`, `txp_size`, the receive
   `enum tag t = txp_io_recv_tag(io);` had been hoisted above the request
   sends. That would block waiting for a reply before sending the request and
   deadlock editor mode (`-texpresso`). All receives now happen after their
   sends (declaration at function/block top, assignment after).
3. **`src/engine/dpx/dpx-dvi.c`** (`scan_special_config`): `parse_ident` had
   been moved above `skip_white` and the empty-input early return. Restored.

After the fixes, `texpresso-xetex -texlive simple.tex` on Puma reports
`Document generation: Spotless execution.`, `ENGINE_RC=0`, 0 warnings,
1 page, 3276-byte XDV.

Caveat: the protocol ordering fix is verified by compilation and code
review only. Standalone runs do not exercise `-texpresso` mode; that needs
the driver/editor and is part of the next milestone.

### Step 26 — unified artifact directory

All AquaTeX build artifacts are consolidated under `~/Development/aqx/`
(both on Puma and for the host backup), instead of several `aqx-*` siblings:

| Path | Contents |
|---|---|
| `~/Development/aqx/toolchain` | GCC 3.3.6 + dependencies + make/bash (`/tmp/aqx-prefix` symlinks here) |
| `~/Development/aqx/texmf` | the minimal TeX Live subset + `bin/kpsewhich` shim |
| `~/Development/aqx/builds` | saved engine binaries (`texpresso-xetex-2026-12-19`) |
| `~/Development/aqx/runs` | smoke/simple document runs, logs and XDV output |
| `~/Development/aqx/aqx-toolchain-darwin10.1-ppc.tgz` | host backup of the toolchain |

`/tmp/aqx-prefix` remains a symlink to `~/Development/aqx/toolchain` because
GCC bakes that absolute path into its driver. `scripts/puma-kpsewhich` now
defaults `AQ_TEXMF` to `$HOME/Development/aqx/texmf`. After the move,
`simple.tex` still runs spotless (`ENGINE_RC=0`, 1 page, 3276-byte XDV).

### Step 27 — Headless protocol-mode test; second C89-hoist regression fixed

Before writing any AquaTeX app shell, the engine's `-texpresso` mode was
tested on Puma without MuPDF/SDL2. The preliminary AquaTeX app scaffold
(`Info.plist`, `build.sh`, `src/`) was removed uncommitted: the original
TeXpresso GUI needs MuPDF and SDL2 (not yet ported to Puma), and testing the
protocol layer first is the cheaper way to find engine-side failures. The
host Homebrew route was not taken: `brew install mupdf sdl2` would pull
MuPDF 41.6 MB plus tesseract/leptonica/glib/openjpeg/SDL3 and upgrades,
likely over the LTE download limit; the Tiger G4 machines were offline
during this test.

**Harness.** `tools/protocol-smoke.c` is a portable C89 test server for the
engine protocol. It creates a socketpair, forks/execs
`texpresso-xetex -texlive -texpresso <file>`, performs the handshake
(`TEXPRESSOS01`/`TEXPRESSOC01`), serves read opens from local files when
present (else `PASS` so the engine falls back to local/kpsewhich lookup),
collects write outputs (`OPWR`/`APND`/`CLOS`) into files, participates in
`READ`/`SIZE`/`MTIM`/`SEEN`, answers `GPIC` with `PASS` and `SPIC` with
`DONE`, and captures stdout (`fid == -1`). Built on Puma with GCC 3.3.6:
`gcc -O2 -Wall -o protocol-smoke protocol-smoke.c`.

**Puma protocol run** (`simple.tex`, output in `protocol-out/`):
`Document generation: Spotless execution.`, exit 0; handshake ok;
OPRD=25, OPWR=4 (`simple.log`, `simple.synctex`, `simple.aux`,
`simple.xdv`), APND=71, CLOS=9, GPIC=0. The captured `simple.xdv` is 3276
bytes (same as standalone), `simple.log` 2115, `simple.synctex` 6105,
`simple.aux` 32, `protocol-stdout.txt` 269.

**Bug found and fixed — `src/engine/main/main.c`, `ttstub_input_getc`.**
A C89 hoist had moved `int result = input->buffer[input->buf_pos++];` above
both `if (input->id == -1) return getc(input->file);` and the buffer refill.
For local-fallback inputs the allocated object is the small
`txp_input_file` (8 bytes), so touching `buffer` was an out-of-bounds read
and crashed the engine on the first primary-document `getc`. For protocol
inputs it also consumed a stale byte before refilling. Restored the original
order: check `id == -1` first, refill when needed, then read the buffered
byte. This is the second regression from the automated hoist pass (after the
ones in Step 25); the rest of the engine should keep being exercised in
`-texpresso` mode as the native frontend is developed.

**Harness-side observation — output id 0.** When every read open is answered
`PASS`, the first output gets id 0, and `txp_as_output(0)` returns `NULL`
because handles are cast to pointers (`(void*)id`), causing "cannot open log
file output". The real frontend resolves the document over the protocol, so
id 0 is consumed by the primary input; the harness now does the same. This
edge case remains in the engine (not hit with a normal frontend) and is
noted for the native viewer implementation.

**`scripts/puma-kpsewhich`.** The `ls-R` branch now prints with external
`/bin/echo` so an early pipe close by the engine does not make the shell
print `write error: broken pipe`; the default comment was also corrected to
`$HOME/Development/aqx/texmf`. After this, both standalone and protocol
runs have zero broken-pipe messages.

**Persisted binary.** `~/Development/aqx/builds/texpresso-xetex-2026-12-19`
updated (11,646,744 bytes) with the `ttstub_input_getc` fix and all earlier
M1 fixes. Standalone `-texlive simple.tex` still reports `Spotless
execution.`, exit 0, 1 page, 3276-byte XDV.

---

## Current state / next steps

Done on Puma:

- [x] GCC 3.3.6 + dependency toolchain in `~/Development/aqx/toolchain`
  (`/tmp/aqx-prefix` symlink), host backup in `~/Development/aqx/`.
- [x] `texpresso-xetex` engine builds with GCC 3.3.6 (saved binary above).
- [x] TeX Live 2026 subset (411 files, ~21 MB) + `kpsewhich` shim in
  `~/Development/aqx/texmf`; format generated on Puma.
- [x] Standalone `-texlive simple.tex` spotless, 1-page XDV → valid PDF on
  host via `xdvipdfmx`.
- [x] Engine `-texpresso` protocol mode spotless through
  `tools/protocol-smoke` on Puma, including handshake, reads/writes, aux,
  log, synctex and XDV; second hoist regression fixed.

Not done / next:

- [ ] Native AquaTeX frontend: no app scaffold committed yet. First decide
  how much of `src/frontend` protocol/state logic to reuse versus replacing
  it; original viewer needs MuPDF+SDL2 (deferred, not ported to Puma).
- [ ] Verify the official TeXpresso GUI reference path: either when the
  Tiger G4 is back online (already-working Tiger build) or by installing
  host MuPDF/SDL2 via Homebrew once a >100 MB LTE download is allowed.
- [ ] Evaluate the protocol harness / XDV with the user, then grow the TeX
  subset to cover the full preamble documents.


Done:

- [x] Puma environment inventory documented.
- [x] TeXpresso engine C++95/C dialect probed on Puma; modern-GCC requirement disproved.
- [x] ICU, Graphite2, HarfBuzz usage mapped.
- [x] Dependency versions chosen with rationale; archives checksummed.
- [x] expat 2.0.1 built.
- [x] GNU Make 3.81 built (`/tmp/aqx-prefix/bin/make`).
- [x] bash 3.2 built (`/tmp/aqx-prefix/bin/bash`) after `HAVE_SYS_SIGLIST` fix.
- [x] FreeType 2.6.5 built (after `FT_TYPEOF` GCC-version patch).
- [x] libpng 1.2.59 built (`ACCEPT_INFERIOR_RM_PROGRAM=yes`).
- [x] fontconfig 2.8.0 built (expat + freetype from local prefix).
- [x] HarfBuzz 1.6.0 patched for variadic macros/atomics; remaining GCC 2.95
  template limitations documented; patch file saved in `patches/`.
- [x] GCC 3.3.6 bootstrap configured successfully; build running in background.
- [x] `dpx` probed; complete C status recorded (83/93 pass, 10 mechanical
  C89 fixes needed).
- [x] ICU shim headers and implementation written under `compat/icu-shim/`
  (compiles cleanly with strict C89 on the host).
- [x] GCC 3.3.6 built on Puma (stage-1 bootstrap with documented patches) and
  installed in `/tmp/aqx-prefix`.
- [x] HarfBuzz 1.6.0 built with GCC 3.3 + Graphite2 support.
- [x] Graphite2 1.2.4 built with GCC 3.3.
- [x] **`texpresso-xetex` built and runs on Puma** (11.6 MB binary).

Next (ordered):

- [ ] M1: build the TeX Live 2026 data subset and `kpsewhich` shim; generate
  the format cache with the Puma `texpresso-xetex`; run `test/simple.tex`
  headless end to end.
- [ ] Persist the toolchain: `/tmp` on Puma is not durable. Save the built
  prefix (or a rebuild script) somewhere stable and document it.
  - [x] Moved to `~/Development/aqx-toolchain` with `/tmp/aqx-prefix` symlink;
    host backup at `/Users/nicolas/Development/aqx-toolchain-darwin10.1-ppc.tgz`;
    engine binary saved to `~/Development/aqx-builds/`.
- [ ] Re-run the engine build from the recorded patch set on a clean tree to
  prove reproducibility.

Open questions:

- `dpx` C sources / libpng API compatibility may force an older libpng
  (e.g., 1.2.5x) or small source patch; confirm during probe.
- fontconfig 2.8.0 configure on Puma has no `pkg-config`; may need to pass
  `FREETYPE_CFLAGS`/`FREETYPE_LIBS` or similar env overrides. Record exact
  command once it succeeds.
- Need to verify actual engine run does not require ICU line-breaking/bidi
  beyond simple fallback behavior for Latin documents.

### Step 28 — Puma-native backend pivot: Cocoa + CoreGraphics (no MuPDF/SDL2)

The original TeXpresso GUI cannot be made to run by replacing SDL2 alone:
in `-texlive` mode (`engine_tex.c`), TeXpresso renders XDV through its own
DVI interpreter (`src/dvi`, `incdvi.c`) whose fonts, glyph outlines, paths,
images and display lists are all MuPDF objects. There is no PDF in that
path (`engine_pdf.c` is only for opening an existing `.pdf` file). Porting
the viewer therefore means replacing both MuPDF and SDL2, or building a
native renderer for the XDV stream.

Puma (10.1) feasibility tests, using only stock system frameworks:

1. **Quartz PDF rendering (`tools/cgpdf-render.c`, host cc GCC 2.95.2).**
   10.1 CoreGraphics has `CGPDFDocumentCreateWithURL`,
   `CGPDFDocumentGetMediaBox`, `CGPDFDocumentGetNumberOfPages` and
   `CGContextDrawPDFDocument` (no `CGPDFPageRef` API). The xdvipdfmx default
   PDF 1.7 is rejected (`Unrecognized PDF version`), but `xdvipdfmx -V 4`
   output renders correctly: `simple.tex` page 1 at 2x was written as a PPM
   and visually matched the reference. 10.1 lacks
   `CGBitmapContextGetData`/`CGBitmapContextCreateImage`, so the bitmap is
   allocated by the caller and wrapped with `CGImageCreate` +
   `CGDataProviderCreateWithData` when a CGImage is needed.
2. **Native Cocoa window (`tools/puma-viewer-test.m`).** Puma's stock
   `/usr/bin/cc` is Apple GCC 2.95.2 with Objective-C (`cc1obj`) and links
   `-framework Cocoa -framework ApplicationServices` directly. A minimal
   `.app` bundle launched with `open` from the SSH session creates a real
   window, receives `drawRect:` with a CGContext (`graphicsPort`), and draws
   the PDF page via `CGContextDrawPDFDocument`. LaunchServices passes
   `-psn_0_xxxxx` as `argv[1]`; the test skips dashed arguments.
   `screencapture` does not exist on 10.1 and `cacheDisplayInRect:` /
   `graphicsContextWithBitmapImageRep:` are absent; the test captures the
   screen from the framebuffer with `CGGetActiveDisplayList` +
   `CGDisplayBaseAddress`/`BytesPerRow`/`BitsPerPixel` (1920x1200, 32 bpp
   ARGB in the VM) and the captured frame shows the AquaTeX test window
   displaying the rendered page.

Decision: do **not** port MuPDF or SDL2. Build the AquaTeX viewer on
CoreGraphics + FreeType (already built for Puma) with a Cocoa UI.

- The existing `src/dvi` interpreter is reused through a small
  `fz_*` compatibility layer (context/alloc/error, buffers/streams,
  FreeType-backed fonts and text, paths, a CoreGraphics device). PDF
  specials (`pdf_*`) are stubbed until needed.
- The XDV subset also needs non-native TeX fonts: `cmmi12`, `cmr12`,
  `cmsy10`, `cmex10`, ... are classic TFM fonts mapped by `pdftex.map`
  to Type1 `.pfb` + `.enc` files (the xetex recorder closure only captured
  the TFM files). These render-time files are being added to the Puma
  `~/Development/aqx/texmf` subset; `lmroman*-regular` is native OTF and
  already present.

### Step 29 — Native XDV renderer on Puma (MuPDF compatibility shim)

Built the first working Puma-native XDV renderer using the existing
TeXpresso DVI interpreter (`vendor/texpresso/src/dvi/*.c` and
`src/frontend/incdvi.c`) without MuPDF or SDL2.

Implementation:

- `compat/mupdf-shim/include/mupdf/fitz.h` and `pdf.h` provide the small
  `fz_*`/`pdf_*` API subset used by `src/dvi` and `incdvi.c`:
  context/error macros, geometry, buffers/streams, FreeType fonts and text,
  paths, images, and a CoreGraphics device.
- `compat/mupdf-shim/src/shim.c` implements it with:
  - `setjmp`/`longjmp` stack for `fz_try`/`fz_always`/`fz_catch`;
  - file and leecher streams plus growable buffers;
  - FreeType 2.6.5 (`FT_New_Memory_Face`, `FT_Load_Glyph` with
    `FT_LOAD_NO_SCALE | FT_LOAD_NO_HINTING | FT_LOAD_NO_BITMAP`,
    `FT_Outline_Decompose`) feeding `CGContext` paths;
  - a `CGContextRef`-backed device for fills, strokes, clips, text and
    image draws. Glyph outlines are scaled by `1/face->units_per_EM` and
    filled/stroked through `CGContextFillPath`/`CGContextStrokePath`.
  - PDF specials (`pdf_open_document_with_stream`, etc.) are stubs; the
    current `simple.tex` XDV needs no embedded PDFs.
- API details matched to this TeXpresso fork:
  - `fz_color_params` is passed by value (as in MuPDF), not as a pointer;
  - `fz_show_glyph` takes the extra trailing argument used by the fork's
    `dvi_prim.c` calls (ignored by the shim).
- `tools/xdv-render.c` renders an XDV page to a PPM headlessly. It finds
  TeX resources via `AQ_TEXMF` and a minimal `ls-R` lookup, maps the XDV
  page CTM into a caller-allocated `CGBitmapContext`, and runs
  `incdvi_update`/`incdvi_page_dim`/`incdvi_render_page`.

Build recipe (working):

- Compile DVI/shim sources with Puma GCC 3.3.6, `-std=gnu99`,
  `-D__APPLE_CC__=1`, `-I/tmp/aqx-frameworks`, FreeType headers, and
  `-w` (GCC 3.3 emits thousands of benign warnings from old Carbon headers).
- Link with stock `/usr/bin/cc` and
  `-framework ApplicationServices -framework CoreFoundation`.
- `scripts/build-xdv-render.sh` records the complete command line and
  builds the framework-header symlink tree at `/tmp/aqx-frameworks`.

Failed experiments / issues found:

- The hand-built GCC 3.3.6 driver does not support Darwin's `-framework`
  option (it passes framework names to the linker as files). Work around by
  linking with stock `/usr/bin/cc` (GCC 2.95.2); object ABI is compatible
  for this test.
- `-F/System/Library/Frameworks` was not honored for header lookup by this
  GCC 3.3 build, so the build script makes a flat directory of symlinks to
  framework `Headers` directories.
- Old framework headers reject GCC 3.3 unless `__APPLE_CC__` is defined;
  include only `<CoreGraphics/CGContext.h>` and `<CoreFoundation/CFBase.h>`
  to avoid the Carbon/QD warning storm.
- GCC 3.3 cannot parse the anonymous-union designated initializer in
  `vendor/texpresso/src/dvi/vstack.c` (`(val){.kind = VAL_BOOL, .b = 1}`).
  Patched those two cases to assign `v.kind`/`v.b` after declaration.
- Puma libc lacks `strtof` (needed by `dvi_prim.c`); added a
  `strtod`-based fallback to `compat/puma-libc/compat.c`.
- `dvi_resmanager.c` references engine-side
  `tectonic_get_file_path`/`texlive_file_path` providers even when our own
  `open_file` hook is used; `tools/xdv-render.c` supplies NULL stubs.
- `dvi_special.c` uses `NAN`; Puma's `math.h` does not define it. The shim
  header provides `NAN`/`INFINITY` fallbacks (framework `fp.h` may redefine
  them, but definitions agree).

Validation on Puma:

- `xdv-render ~/Development/aqx/runs/protocol-out/simple.xdv /tmp/simple-xdv.ppm 1 2`
  produced a 1224x1584 PPM.
- Fonts loaded successfully: `lmroman12-regular` (OTF), and `cmmi12`,
  `cmr12`, `cmsy10`, `cmr8`, `cmex10`, `cmsy8`, `cmmi8` from Type1
  `.pfb`/encoding mappings in `~/Development/aqx/texmf`.
- The rendered page visually matches the `xdvipdfmx -V 4` reference:
  text, math symbols, fractions, integral, equation numbering and page
  number all correct at 2x zoom.

### Step 30 — Native editor + live preview shell on Puma

The XDV renderer was factored into a reusable C core
(`src/aqx_xdv.[ch]`) and `tools/xdv-render.c` was reduced to a thin headless
driver around it.  On top of that, the first integrated AquaTeX app now
builds and runs on Mac OS X 10.1:

- `src/aqx_compile.[ch]`: compact engine-protocol client that forks
  `texpresso-xetex -texlive -texpresso <file>`, serves its file requests,
  collects outputs in memory, and returns XDV bytes plus the TeX stdout log.
  An in-memory source override lets the editor compile unsaved `NSTextView`
  contents without writing the user's `.tex` file.
- `src/AQX*`: Objective-C 1.0 AppKit shell with:
  - editable `NSTextView` in a scroll view;
  - native split view (`NSSplitView`) with editor on the left and
    `AQXPreviewView` on the right;
  - `AQXPreviewView` drawing pages from an `aqx_xdv` document via
    `CGImageCreate` + `CGContextDrawImage`;
  - menus for New/Open/Save/Save As, Edit, page navigation, zoom and Compile;
  - debounced background compile (350 ms) on a detached `NSThread`, with
    main-thread completion delivery, automatic recompile if edits arrive
    while a compile is running;
  - status bar showing `Compiling...`, `Preview ready - page 1 of N`, or the
    first TeX error line.
- `build.sh` builds the bundle for Puma: C99 core objects with GCC 3.3.6,
  Objective-C shell/app and final link with stock Puma `cc`, FreeType 2.6.5,
  Cocoa/ApplicationServices/CoreFoundation.

Key findings:

- **Fresh-document `.aux` reads.** A new document initially has no `.aux`.
  `article.cls` writes `simple.aux` during the run and then reads it back.
  The first protocol client freed write buffers on `CLOS`, so the read fell
  through to `PASS` and XeTeX aborted with `failed to open input file
  "simple.aux"`. Keeping written files readable by path for the duration of
  the compile run (in-memory VFS cache) fixed fresh documents. This was
  tested with no `simple.aux` on disk.
- **Puma Foundation selector gap.** `-[NSString initWithBytes:length:encoding:]`
  does not exist in the 10.1 headers (using it compiled with an implicit-id
  warning). Use `initWithUTF8String:` for the engine transcript instead.
- Puma's 10.1 `NSSplitView` supports `setVertical:`, `setIsPaneSplitter:` and
  `adjustSubviews`, but not `setDividerStyle:`.
- `performSelectorOnMainThread:withObject:waitUntilDone:` is not available in
  10.1 Foundation, so `src/AQXCompat.m` carries the same CFRunLoop work-queue
  shim pattern proven in AquaTerm.
- Launching the raw executable from an SSH shell left the process running but
  no visible AquaTeX window/Dock icon in this test. Launching through
  LaunchServices (`open -a .../AquaTeX.app file.tex`) produced a visible
  window; `application:openFile:` was added so Finder/LaunchServices file
  opens load the document. LaunchServices passes `-psn_...`, which `main.m`
  ignores.
- Fresh compile of `simple.tex` on Puma takes about 4 s wall time
  (~0.6 s user, ~2 s system, mostly engine/process startup) in this
  spawn-per-compile prototype. This is acceptable for the first integrated
  milestone but should later move to a persistent/incremental TeXpresso
  driver path.

Validation on Puma:

- `sh build.sh 10.1` in the synced source tree produced `AquaTeX.app` with no
  warnings. C core objects used GCC 3.3.6; AppKit objects and link used stock
  `cc`; bundle contains no SDL2 or MuPDF.
- `open -a .../AquaTeX.app ~/Development/aqx/runs/simple.tex` showed the
  editor loaded with `simple.tex` and the right-hand preview rendered from the
  live XDV: page 1, all equations and numbering, status
  `Preview ready - page 1 of 1`.
- A live unsaved edit was injected with synthetic keys (`cmd+a`, then a new
  document containing `LIVE EDIT TEST` and `x^2 + y^2 = z^2`). After debounce
  + compile the preview updated to the new content while the file on disk
  remained untouched. Screenshots were captured with `tools/puma-capture.c`
  (framebuffer PPM helper) and inspected.

### Step 31 — Warm engine snapshot compiles and sharp zoom/crop preview

Compile latency and preview sharpness were addressed together:

- **Warm snapshot compiler (`src/aqx_compile.c`).** The engine process is
  started once and its protocol is served by `aqx_compiler_open`.  When the
  engine asks (via `READ`) for byte 0 of the absolute root document, that
  request is left pending; the compiler has recorded a snapshot of all files
  opened/read so far.  Each compile sends `FORK` on the parent channel, reads
  the engine's `CHLD` answer (pid + passed socket fd) with `recvmsg` so the
  `SCM_RIGHTS` control message is preserved, replies `DONE`, clones the saved
  file table, substitutes the editor's in-memory source for the root path,
  and serves the child until it closes the channel.  Generated `.xdv`/`.log`
  bytes are collected exactly as before.  The next compile forks another
  fresh child from the same paused parent.
- The response format is `tag + payload` (no token) while engine queries are
  `tag + uint32 token`; the server code was written against the engine
  `texpresso_protocol.c`.  Plain `read()` silently discards `SCM_RIGHTS`, so
  every engine read goes through `recvmsg`.
- `tools/compile-test.c` and `tools/compile-vary-test.c` exercise repeated
  compiles and verify that changing the in-memory source changes the XDV
  (`cksum /tmp/aqx-vary-*.xdv` yields distinct CRCs).  First compile
  (spawn + format warm-up) measured ~4.45 s wall on Puma; subsequent warm
  forked compiles measured ~2.1–2.5 s wall, versus ~4.2 s for the old
  spawn-per-compile path.  The paused engine parent stays alive with the
  parsed format resident, and `-shutdown`/window close terminates/reaps it.
- **Preview rendering at exact display scale (`src/aqx_xdv.c`,
  `src/AQXPreviewView.m`).** The renderer gained
  `aqx_xdv_render_page_region`, which rasterizes only the requested page
  point rectangle (`x0,y0,x1,y1`) at the current display zoom instead of
  rasterizing the whole page once at a fixed 2x and stretching/scaling it.
  The preview now computes the visible pixel rectangle, snaps the page origin
  to integer pixels, converts that rectangle back to page points, renders a
  bitmap whose dimensions match the destination 1:1, and draws it with
  `kCGInterpolationNone`.  Fit-to-window and zoom changes trigger a fresh
  crop; mouse drag/scroll wheel pan the page; zooming in no longer produces
  blurry upscaled glyphs.
- Puma verification: rebuilt `AquaTeX.app` (C core GCC 3.3.6 + ObjC/link
  stock `cc`), launched `simple.tex` through LaunchServices, captured the
  framebuffer at fit (0.8005 px/pt) and after two Cmd+= zooms (1.2508
  px/pt).  Zoomed screenshots show crop rendered from page points
  (~72,133–540,659 at 1.25x) with crisp text; unsaved live edits update the
  preview while the on-disk document remains untouched.

### Step 32 — Integrated error panel, timing readout, and math font fix

- `AQXErrorPanel` was converted from a floating `NSPanel` to a docked
  `NSView` at the bottom of the editor window.  `Cmd+Shift+E` toggles it;
  clicking an error selects that source line and focuses the editor.  The
  window split view shrinks while the panel is visible, and the panel hides
  automatically when a clean compile returns.  Verified on Puma with a
  document containing two `Undefined control sequence` errors: both rows
  appeared and clicking row 1 jumped to line 3.
- The status bar now reports wall-clock compile time for each request
  (`Preview ready - page 1 of 1 (4.9 s)`), measured from request start to
  main-thread completion.  First compile on Puma measured ~7.5 s (engine
  spawn + format warm-up + first child compile); warm recompiles measured
  ~3–5 s, with the engine running at lower scheduling priority so typing
  remains responsive while the preview catches up.
- Puma test document compilation initially failed on math extension fonts:
  the subset lacked `cmex8.tfm`/`cmex9.tfm`, and old tar transfers had left
  `._*` AppleDouble files plus `PaxHeader/` directories whose copies of
  `cmex8.tfm`/`cmex9.tfm` appeared first in `ls-R`, producing `Bad metric
  (TFM) file`.  Added the two TFM files from TeX Live 2026, removed all
  `._*`/`PaxHeader` entries from the Puma texmf tree, and regenerated
  `ls-R` (525 entries, ~24 MB).  `/tmp/aqx-perf.tex` now compiles with
  `Document generation: Spotless execution.`

### Step 33 — Sub-second warm previews, snapshot invalidation and M4 editor pass

Warm compile latency was brought below one second keystroke-to-preview on Puma:

- **Snapshot just before `\begin{document}`.** `snapshot_split()` finds the
  line containing `\begin{document}` and `warm_snapshot()` feeds the engine
  only up to that line (the root prefix is served by `serve_prefix_read()`);
  the parent pauses at the child hand-off instead of before the preamble.
  Package preamble setup is therefore replayed once per session rather than
  once per keystroke.  Editing any byte before the snapshot point changes the
  stored prefix: `aqx_compiler_compile()` reports
  `preamble changed; rebuilding snapshot`, the cache wrapper closes the
  session and retries from scratch.  Verified in the Puma editor by
  commenting out the `\title{...}` line: compile took ~3.1 s for the rebuild
  and the preview removed the title, after which body edits were warm again.
- **Parent replay race fixed.** When a child ended through EOF before the
  client drained the parent's 20-byte replayed root `READ`, the next compile
  saw `no pending snapshot read` and discarded the session.  `parent_fork_child()`
  now calls `consume_parent_resume()` when `have_parent_read` is clear, and
  the EOF path also consumes the replay.  Headless repeated runs with
  `AQX_PROFILE=1` now stay warm after run 1.
- **kpsewhich cache fix (`vendor/texpresso/src/common/texlive_provider.c`).**
  `texlive_file_path()` previously spawned `popen("kpsewhich --all ...")`
  before checking the static `loaded` cache, so every file lookup during a
  compile forked a shell and on Puma logged `kpsewhich: fork failed:
  resource temporarily unavailable`.  Now the cache is checked before
  `popen`, and `list_texlive_files()` is called before `find()`.  After
  rebuilding `libcommon.a` and relinking `texpresso-xetex` on Puma, warm
  compiles measure ~0.48 s (`serve≈0.47–0.48 s`, `fork≈0.002–0.006 s`,
  `wait≈0.016–0.017 s`, `handle≈0.045–0.07 s`) with no kpsewhich failures.
- **Editor timing and debounce.** `AQX_DEBOUNCE_SECONDS` was reduced from
  0.9 s to 0.2 s; the status timestamps now run from the last edit, not the
  end of debounce.  Typical warm body edit shows `Preview ready - page 1 of 1
  (0.7 s)` (0.2 s debounce + ~0.48 s compile + XDV parse/render).  The first
  load still pays XeTeX format warm-up (~3.1 s status, comparable to the
  headless 2.8 s first run); initial `Compiling...` is ~3.1 s not 5 s after
  the project-index contention fix below.
- **Project index deferred and budgeted.** `AQXCompletionController` now
  runs its initial directory scan only after the first preview completes,
  with a 1500-entry budget in `scan_directory()`.  Previously scanning `/tmp`
  concurrently with the first compile (and spawning kpsewhich forks) made
  the first preview report 5.0 s.  First preview is now 3.1 s and later
  project indexes finish in the background without stealing the compile slot.
- **Shift+Alt+F formatting.** `AQXEditorTextView keyDown:` handles Option+
  Shift+F directly (the AppKit menu key equivalent still carries Command),
  calling `formatDocument:`.  On Puma this formatted the indentation of
  `fmt.tex` (`\item` lines indented two extra spaces), preview refreshed in
  0.7 s, and Cmd+Z restored the original text.
- **M4 UI checks on Puma.** Verified: project label completion
  (`\ref{` → `sec:intro`), citation completion (`\cite{` → `knuth1984` from
  `refs.bib`), package completion (`\usepackage{a` → `amsmath`, `amsfonts`,
  `amssymb`, `amsthm`, `array`), image completion (`\includegraphics{f` →
  `fig1.png`), environment completion (`\begin{it` → `itemize` inserts a
  full `\begin{itemize}...\end{itemize}` template), `\frac` multi-stop
  snippet (`\frac{1}{2}X` with numerator/denominator/final Tab stops),
  docked error panel toggle with Cmd+Shift+E, Cmd+. / Cmd+, error cycling
  (line 3 ↔ line 4), and double-clicking an error row to jump to its line.
  All temporary timing logging was removed before the final build.
- **Shift+Tab outdent on Puma.** Puma's `NSTextView` does not convert
  Shift+Tab into `insertBacktab:`, so `AQXEditorTextView keyDown:` now catches
  keyCode 48 with Shift (and no Command/Option/Control) and calls
  `insertBacktab:` directly.  `outdentSelectedLines` also removes leading
  indentation regardless of where the caret sits inside the whitespace
  (previously a caret at column 0 or mid-indent clamped the cut and left the
  line unchanged), clamping the caret to the new line start.  Verified on
  Puma: Return after `\begin{document}` auto-indents `  z`, Shift+Tab
  outdents it to `z`.  A clean 70-line document also compiled to page 1 of 1
  in 2.8 s, and scrolled/current-line highlight followed a click at line 47.
  (The earlier 4-error "invalid character" run was a zsh `echo` fixture
  escaping `\b`/`\e` in `long.tex`, not an editor bug.)

### Step 34 — After-`\begin{document}` snapshot, font preload, aux persistence, document-relative inputs

Warm preview latency on Puma dropped from ~0.50 s to ~0.40 s in the app
status line (headless warm serve **0.267–0.270 s**, first load ~3.1–3.6 s):

- **Snapshot moved after `\begin{document}`.**  `snapshot_split()` returns
  the end of the active `\begin{document}` marker; the parent engine executes
  the preamble, `\document` setup, `\aqxPreload`, and then pauses at a synthetic
  `\input{aqx-snapshot-barrier}` read.  Each child forks from that state and
  receives the fresh document body over the barrier fid.
- **Fresh aux without rewriting `\@input`.**  During parent warm-up the client
  intercepts the root `\jobname.aux` read and serves an empty file so stale
  labels are not baked into the forked parent.  A small prelude defines
  `\aqxRefreshAux`, which the child runs at the start of the body: locally
  gobbles `\@writefile`, replaces `\@newl@bel` with a warning-free global label
  definer, and calls stock `\@input{\jobname.aux}`.  Child-written files
  (`.aux`, `.toc`, `.out`, etc.) are persisted into the base session by
  `merge_written()` so later children see them.  Verified on Puma:
  - labels/refs resolve on run 2, removed labels become undefined on run 3;
  - citations and `\tableofcontents` resolve on run 2, disappear on removal;
  - `\usepackage{hyperref}` with TOC/labels compiles cleanly after font fixes;
  - synthetic barrier line padding preserves TeX `l.<n>` error line numbers
    (including same-line `\begin{document}Hello \badmacro`).
- **Parent-side font preload.**  `\aqxPreload` typesets a discarded hbox in the
  parent snapshot covering normal/bold/italic/slanted/small-caps LM text,
  common sizes, and display/text/script/scriptscript math.  It uses empty
  `\everyhbox/\everymath/\everydisplay` to avoid user hooks.  Warm serve dropped
  from ~0.35 s to **0.267–0.270 s** as child compiles stopped reopening LM/CM
  fonts and `.tec` files.
- **Document-relative file resolution.**  `open_input_file()` resolves relative
  reads against the document directory before the process cwd, fixing
  `\input{_preamble.tex}` and `\includegraphics{...}` when the app is launched
  from outside the document directory.  `XMAX_FILES` raised to 256.
- **Real-document test (Puma).**  Copied `~/Development/latex-docs/mth2210a/exercices.tex`
  and its linked `_preamble.tex` to `/tmp/aqx-real`, removing `sagetex` and the
  `MinionPro` line in the test copies only.  First failure was missing T1
  Latin Modern metrics (`ec-lmr*.tfm`/`ec-lmss*.tfm` etc.), then missing CM
  sans/math fonts and `newtxsf`/`amsfonts`.  Enlarged the Puma subset from
  host TeX Live 2026:
  - copy LM `tex/latex/lm`, `fonts/tfm/public/lm`, `fonts/type1/public/lm`,
    LM maps/encodings; `newtxsf` (host `tlmgr install newtx newtxsf`,
    ~6 MB download); `amsfonts` (including `msbm10`); `fonts/tfm/public/cm`.
  - A fresh extraction reintroduced stale `PaxHeader/` directories; because
    `PaxHeader/cmex8.tfm` sorts before `cmex8.tfm`, the provider loaded the
    106-byte resource fork and produced `Bad metric (TFM) file` plus an
    app compile hang.  Removed 34 stale `PaxHeader` dirs and updated
    `scripts/regen-lsr.sh` to prune `PaxHeader`/`._*` directories.  Subset is
    now ~43.9 MB / 1873 file entries (`ls-R` 2015 lines).
  - After those fixes `exercices.tex` compiles with no errors: first run on
    Puma `fork=20.75 s` (engine spawn + format + package/font preamble),
    `serve=10.32 s`, XDV 122,751 bytes, log 8,797 bytes.  This validates
    `\input{_preamble.tex}` and the injected prelude against a real custom
    preamble; the huge document's per-keystroke timing is not a <0.5 s target.
- **Bootstrap direction.**  Rather than hand-maintaining subset files, add a
  build-time bootstrap that imports from a host TeX Live tree using declarative
  package/font profiles plus a probe-document `.fls` closure, verifies the
  staged tree in isolation, and writes a generated manifest/`ls-R`.  Do not
  vendor texmf binaries; keep manifest/probes in git and stage output under
  `~/Development/aqx/` or the app bundle Resources.

### Step 35 — UI polish: status bar, sheet-style quit confirmation, compact app menu

- **Status bar.**  Replaced the transparent status label on pinstripes with
  `AQXStatusBarView` (inside `AQXMainWindowController.m`): a 22 px bottom strip
  with a light vertical gradient, top dark separator + highlight, and dark
  11 px status text.  Verified in Puma screenshots; warm edit still reports
  `Preview ready - page 1 of 1 (0.4 s)` with debounce reduced to 0.05 s.
- **Quit confirmation sheet.**  `AQXAppDelegate` now implements
  `applicationShouldTerminate:`; when `[controller isDirty]` it returns
  `NSTerminateLater` and attaches `NSBeginAlertSheet` to the document window
  (slides down from the title bar on Puma) with **Save / Cancel / Don't Save**.
  `quitSheetDidDismiss:returnCode:contextInfo:` saves then replies, or cancels,
  or replies YES for Don't Save.  Verified on Puma via Cmd+Q: sheet appears;
  Esc/Cancel dismisses and keeps app running; Don't Save terminates app and
  engine.
- **Menu-bar app title width fixed.**  Root cause: AppKit's fallback for a
  programmatic main menu lowers extra padding around the bold app title.
  Adopted the AquaTerm/Puma pattern from `~/Development/AquaTerm`:
  - `mainMenu` title `@"AquaTeX"`; first app menu item title `@""`; its
    submenu title `@""`; set submenu with `[appItem setSubmenu:appMenu]`
    (not `setSubmenu:forItem:`), and call `[NSApp setAppleMenu:appMenu]`;
  - create controller/controller menu in `applicationWillFinishLaunching:`
    before `applicationDidFinishLaunching:`;
  - tests with explicit app-menu items confirmed duplicates until both item
    and submenu titles are empty and `setSubmenu:` is used.
  Pixel check: AquaTeX title now spans x=55..117 and File starts x=139,
  matching Terminal (55..117, next menu 139); previously title had +5 px
  padding on each side.  Also fixed launch-file handling (`openFile:` before
  `didFinishLaunching:` stores `initialPath` instead of being wiped by
  `newDocument:`).
- **Latency honesty.**  50–100 ms keystroke-to-preview is not realistic for a
  full LaTeX recompile on this Puma VM.  Current measured warm serve is
  ~0.27 s and end-to-end UI ~0.4 s; remaining time is fork (~6 ms), TeX body
  execution + protocol round-trips + XDV/aux writes (~0.26 s), plus 50 ms
  debounce and preview parse/draw.  Reaching ~0.15–0.2 s may be possible with
  deeper protocol/aux/output optimizations; ~50–100 ms would require a
  different incremental-typesetting architecture, not incremental tweaks.

### Step 36 — Latency floor pass: renderer reuse, protocol/output batching, fast child exit

Rendered preview work turned out to be the dominant visible latency, not just the
engine compile.  Profiling the app with temporary timestamps in
`AQXPreviewView.m`/`AQXMainWindowController.m` showed:

- first/repeated `aqx_xdv_render_page_region` call: **0.50–0.62 s** per draw;
- warm compile+`aqx_xdv_open` path: ~0.25–0.7 s depending on contention.

`aqx_xdv_open()` created a fresh `fz_context`, `dvi_context`, `dvi_resmanager`,
font map and font caches for every compile, so every preview redraw reloaded
`pdftex.map`, TFMs and OpenType/Type1 fonts via linear `ls-R` lookups.  The
first preview also kept the renderer busy for ~0.6 s after the status line
said "Preview ready", and a subsequent keystroke compiled while the previous
draw was still running (causing the observed 1.1 s status and sluggish live
preview).  Fixes:

- **Renderer context reuse.**  Added `aqx_xdv_reopen(doc, xdv, len)` and
  `-[AQXPreviewView loadXdv:length:texmfRoot:]`.  The preview view keeps one
  `aqx_xdv` alive, resets `incdvi` page state, replaces the XDV buffer, and
  keeps the `fz_context`/`dvi_resmanager` font/config caches across edits.
  Warm render dropped from **0.50–0.62 s to 0.057–0.075 s** on Puma; cold
  first render remains ~0.6 s (one-time font/map load).  Verified live edits
  update the preview (typed `ZY` at the end of the demo doc) and app
  quit/menu/status behavior stayed intact.
- **Fast aux refresh in the client.**  When the base session already has the
  root `.aux`, the child body starts with `\aqxRefreshAux{}` using primitive
  `\@@input\jobname.aux` instead of `\@input`'s `\IfFileExists` probe; first
  run skips the refresh command and pads only blank lines.  Saves ~10–20 ms
  and removes extra `SIZE`/`CLOS` round-trips (`queries 82 -> 76 -> 35`).
- **Engine protocol/output batching (vendored source updated).**
  - `texpresso_protocol.c`: per-output-file append buffers (16 slots, 4 KiB
    each), `txp_flush_handle()` for `ttstub_output_flush(handle)` instead of
    flushing every pending file, and `txp_disconnect()` for fast child exit.
    `ttstub_output_flush` no longer flushes unrelated files.  Warm APND count
    dropped **48 -> 15**; `wait` ~6–7 ms, `handle` ~13–16 ms.
  - `xetex-ini.c`: flush `rust_stdout` before return; skip expensive
    `tt_cleanup()` (font-manager/font-engine teardown) in fork children
    (`AQX_FORK_CHILD` marker), since the child process exits immediately.
    This removed ~20–25 ms of per-compile cleanup overhead.
  - `fork.c`: child sets `AQX_FORK_CHILD`; parent and child close the
    socketpair ends they do not need immediately after fork/send.  Combined
    with `txp_disconnect()` and `main.c` `AQX_ENG_FASTEXIT` (`_exit` after
    closing the protocol fd), the client sees child EOF ~50 ms before the
    child process finishes OS teardown.  Headless back-to-back runs report
    ~0.06 s in the next compile's fork waiting for the previous child; an idle
    keystroke (normal typing) gets the benefit directly.
- **Measured results.**  Headless warm serve (idle parent, previous child
  gone): **0.15–0.16 s** (was 0.267 s at Step 35, 0.50 s earlier).  App
  timing after cleanup: `compile ≈ 0.19–0.21 s`, status line **0.3 s** warm
  (was 0.4–0.5 s; observed 1.1 s before renderer reuse due contention), plus
  ~0.06 s paint.  First load remains ~3.7 s status + ~0.6 s cold render on
  Puma.
- **Failed/neutral experiments (not adopted).**  Rebuilding engine C sources
  with `-O3`, `-O2 -mcpu=7400`, or `-O2 -mcpu=7400 -fomit-frame-pointer`
  gave no speedup (O3 slightly slower: ~0.273 s vs ~0.260 s); disabling the
  engine parent `nice(10)` gave no clear gain; removing `txp_io_send_tag`
  pending flush alone gave no APND reduction.  `mmap` is not applicable to the
  socketpair channel; the protocol already uses unbuffered `FILE*` backed by
  direct `read`/`write` syscalls, so per-field 4-byte writes remain a small
  future option (batch a whole query with `writev`/a small out-buffer), but
  output/file batching and renderer reuse were the large wins.
- **Regression pass with final engine (`fc2`).**  On Puma: refs resolve on
  run 2 and removed labels disappear on run 3; citations resolve/disappear;
  TOC resolves on run 2; relative `\input` works; error line `l.1`/`l.2`
  preserved; final compiled app shows 0.3 s warm status, updated preview,
  quit sheet still appears and Don't Save exits app+engine.  Real document
  `/tmp/aqx-real/exercices.tex` recompiles with the new engine: `rc=0`,
  XDV 122,751 bytes, log 8,812 bytes, no errors.
- **PowerBook note.**  Puma reports a single PowerPC 7400 (G4) CPU; a real
  550 MHz Titanium G4 is likely comparable or faster for this CPU-bound warm
  path, though not guaranteed until measured on that machine.  On Puma warm
  keystroke-to-visible-preview is now ~0.3–0.36 s end-to-end.

### Step 37 — Editor line wrapping with tab-aware layout and self-contained Puma app bundle

- **Tab-aware line wrapping.**  `AQXEditorTextView` now creates an explicit
  paragraph style for the editor: tab stops every four monospace character
  widths (512 stops), `NSLineBreakByCharWrapping` when wrapping is enabled,
  and applies it to the text storage and typing attributes.  `setString:` and
  programmatic replacements reapply the style, so loaded, edited, formatted,
  and pasted text all wrap with tabs accounted for.  `View > Wrap Lines`
  (`Cmd+Option+L`) toggles wrapping, persists `AQXWrapLines` in
  `NSUserDefaults` (default ON for fresh installs), and updates a checkmark
  via `validateMenuItem:`.  When wrapping is off, the editor enables the
  horizontal scroller, makes the text view horizontally resizable, stops
  width tracking, and gives the text container a large width so long lines
  scroll horizontally instead of clipping silently.  Verified on Puma with a
  document containing both a leading tab and an embedded tab plus a very long
  unbroken token: wrap ON wraps at the editor edge with continuation lines
  unnumbered; wrap OFF shows the horizontal scroller and keeps each logical
  line on one row.
- **Self-contained app bundle.**  `AQXAppDelegate` now prefers
  `Contents/Resources/texpresso-xetex` and `Contents/Resources/texmf` from
  the app bundle (environment overrides remain first; dev build path is a
  fallback).  Packaged the built Puma app with the final `fc2` engine and the
  staged ~44 MB texmf under `Contents/Resources`: bundle ~57 MB, compressed
  `AquaTeX.app.tar.gz` 23 MB, `AquaTeX.app.zip` 25 MB.  Verified on Puma that
  the launched app runs the bundled engine (`.../AquaTeX.app/Contents/Resources/texpresso-xetex`),
  loads the bundled texmf, defaults to wrapping on, and renders previews.
  Deliverables placed in `~/Development/AquaTeX-dist/AquaTeX.app`,
  `AquaTeX.app.tar.gz`, and `AquaTeX.app.zip`.  This is the staged-tree
  package; the online TeX Live download/bootstrap script remains the next
  build-system task.

### Step 38 — Bundled format cache, first-run status progress and orphan-proof quit

- **Real PowerBook first-compile hang diagnosed.**  On the Titanium PowerBook
  (550 MHz, Mac OS X 10.1.5), opening a document with a fresh TeX cache left
  the app showing `Compiling...` indefinitely while `texpresso-xetex` burned
  98–100% CPU.  A `sample` stack showed
  `main -> bootstrap_format -> tt_run_engine -> main_control`: the engine
  validates and generates the XeLaTeX format *before* `txp_connect`, so the
  client blocked in the protocol handshake and could not report failure or
  track the engine.  Because `aqx_compiler_open()` had not returned, the
  compiler was not cached yet; quitting the app therefore left the engine
  orphaned.  This also explained the surviving `texpresso-xetex` process.
- **Prebuilt format bundled with the app.**  `AQXAppDelegate` now points
  `XDG_CACHE_HOME` at `Contents/Resources/cache` before compiling when the
  environment has not already set it and the bundled
  `texpresso/format/texlive-xelatex.ini.fmt` exists.  The app bundle includes
  the Puma-generated 22,348,120-byte `texlive-xelatex.ini.fmt` and its empty
  `.deps` marker under `Contents/Resources/cache/texpresso/format/`.  The
  engine validates and loads the format immediately with no first-run
  bootstrap and without creating `~/.cache/texpresso`; environment overrides
  remain first and a bundle without the cache still falls back to `HOME`.
- **Status progress while formatting.**  `AQXMainWindowController` checks
  whether the format cache exists before starting a compile.  When it is
  absent, the status bar shows `Preparing TeX format (first run)...` and
  updates elapsed time every 0.5 s (observed: `Preparing TeX format (first
  run)... 2.5 s`); when the bundled cache is present it continues to show the
  normal `Compiling...`.  The wait timer is cancelled on compile completion,
  error, shutdown and dealloc.
- **Quit kills startup and active compile processes.**  `aqx_compile.c`
  records the engine's startup PID in `aqx_starting_pid` from `spawn_engine()`
  until the handshake completes, and records each fork child in
  `aqx_active_child_pid` while it is being served.  `aqx_compile_shutdown()`
  sends `SIGKILL` to both before closing the cached compiler.  Verified on
  Puma: after removing both bundled and home format caches, first launch
  showed `Preparing TeX format (first run)... 2.5 s`, and Cmd-Q during
  bootstrap left no app or engine processes.  A second test extracted the
  packaged archive, launched it, and quit while both engine parent and compile
  child were active; all processes exited (`all-gone`).  With the home cache
  hidden but bundled cache present, the app compiled and rendered the preview
  (`Preview ready - page 1 of 1 (0.5 s)`) without recreating
  `~/.cache/texpresso`.
- **Reusable packaging script.**  Added `scripts/package-ppc-app.sh` for the
  Puma build host.  It copies the newest
  `~/Development/aqx/builds/texpresso-xetex-*` engine, staged
  `~/Development/aqx/texmf`, and `~/.cache/texpresso/format` cache into
  `build/AquaTeX.app/Contents/Resources`, strips `.DS_Store`, `._*` and
  `PaxHeader` entries, writes a clean `build/AquaTeX.app.tar.gz`, and fails if
  the archive contains AppleDouble or metadata entries.  Final Puma bundle is
  80,704 KiB on disk (the extra ~21 MiB is the format cache), with a
  28,459,448-byte `AquaTeX.app.tar.gz` (27.1 MiB) and 29,731,546-byte
  `AquaTeX.app.zip` (28.4 MiB).  Both archives were checked to contain zero
  `__MACOSX`, `._*`, `PaxHeader` or `.DS_Store` entries.  Deliverables in
  `~/Development/AquaTeX-dist/` were replaced with the updated app, tar.gz
  and zip.

### Step 39 — First-run cache policy, async preview, completion-brace and preload fixes

- **Never bundle the format cache.**  Reverted the Step 38 bundle-cache
  behavior at the user's request.  `AQXAppDelegate` no longer overrides
  `XDG_CACHE_HOME`, and `scripts/package-ppc-app.sh` now removes
  `Contents/Resources/cache` and rejects archives containing
  `cache/texpresso/format`.  The first-run status message is now explicit:
  `Building TeX format cache (first run; may take several minutes)... N s`
  with elapsed time updated every 0.5 s.  Verified on Puma by hiding
  `~/.cache/texpresso` and launching the packaged app (which has no bundled
  cache): the status bar displayed the building-cache message at 7.0 s while
  the engine used ~97% CPU, and Cmd-Q during the build left no app or engine
  processes.  Restored the Puma cache afterward.  The cache was removed from
  the distribution bundle; the production app is ~58,900 KiB on disk without
  it (archive 24,405,507 bytes tar.gz / 25,684,722 bytes zip, zero
  AppleDouble/metadata/cache entries).
- **Asynchronous preview rendering.**  `AQXPreviewView` now owns a dedicated
  worker thread and `NSConditionLock`; all `aqx_xdv` parsing/reopen and
  bitmap rasterization happens on that thread (niced to 10), never inside
  `drawRect:` or `loadXdv:`.  The main thread only stores the latest display
  state and draws the cached `CGImage`; render requests are coalesced with a
  serial number and stale worker results are discarded, so resizing, zooming,
  panning, page changes, and new XDV results cannot block typing.  Opening a
  document now reports `Rendering preview...` until the worker finishes, then
  updates the status via a delegate callback.  Verified on Puma with a valid
  article document where a worker-rendered preview appeared and a live edit
  (`LIVE Hello`) updated the preview in 0.4 s status time; the app remained
  responsive and worker shutdown is joined during quit.  Threaded Quartz
  bitmap rendering works on 10.1 Puma.
- **Completion brace duplication fixed.**  `detect_context()` previously left
  `outClose` false, so accepting `\begin{document}` inserted the template's
  closing brace while leaving the auto-paired `}` in place (producing
  `\end{document}}`).  It now records an existing closing `}` immediately
  after the caret and the completion acceptance path consumes it for
  environment/label/citation/package contexts.  On Puma, a headless Cocoa test
  using `AQXEditorTextView` + `AQXCompletionController` produced exactly
  `\begin{document}\n  \n\end{document}` after `\begin{`, `document`, and
  accept; the real UI also expanded the environment with one closing brace.
- **`\normalsize is not defined` investigation/fix.**  The snapshot barrier
  prelude was invoking `\normalsize` to preload body fonts.  LaTeX's kernel
  defines `\normalsize` as an error-reporting fallback until a class loads
  the size file, so `\@ifundefined` does not detect it; documents without a
  `\documentclass` therefore reported this error from the preload even before
  the body.  Removed `\normalsize` from the preload (the class has already
  selected the normal font when its size file loads) and switched the other
  size/shape preload commands to guarded fallbacks.  A proper
  `\documentclass{article}` document using `\normalsize` compiles cleanly
  (`ok=1`, exit 0, XDV 385 bytes); note a document containing only
  `\begin{document}` without any `\documentclass` still gets standard LaTeX's
  own error, which is expected.
- **Todo captured for UI requests.**  Added explicit backlog items in
  `AGENTS.md` for light/dark editor+preview themes, preview crop-to-content
  bound to `c`, zoom shortcuts/slider, and keeping multi-minute cache-build
  progress visible.  Also documented the real PowerBook test deployment
  workflow (clean `/tmp/AquaTeX.app` replacement and relaunch).  Current build
  was deployed to `/tmp/AquaTeX.app` on the test PowerBook after killing old
  instances and removing the old bundle, then relaunched.

### Step 40 — Typing-latency pass, wrapped-indent hanging indent, indent-width option

- **Latency fixes (real PowerBook feedback).**  Completion context detection
  no longer copies the whole document into a `unichar` buffer on every
  keystroke; it scans only a 512-character window before the caret (plus one
  char for auto-paired-brace detection), then adjusts the returned offset.
  Syntax highlighting is deferred by 0.08 s and coalesced via
  `cancelPreviousPerformRequestsWithTarget:` so fast typing does not pay a
  full visible-range highlight/layout pass per key.  Compile debounce raised
  from 0.02 s to 0.20 s to reduce thread/compile churn while keeping live
  preview responsive.  Deployed to `/tmp/AquaTeX.app` on the real PowerBook
  (old app killed, old bundle removed, zip unzipped in `/tmp`, relaunched).
- **Wrapped-line hanging indent.**  When wrapping is enabled, paragraph
  attributes now get a per-line `headIndent` equal to the leading
  space/tab width (tabs measured in configured indent columns) while keeping
  `firstLineHeadIndent` at 0.  Indents are recomputed for affected paragraph
  ranges after edits and when wrap/font/indent settings change.
- **Indent width option.**  Added `AQXIndentWidth` (default 4, choices 2/4/8)
  persisted in `NSUserDefaults`, a View > Indent Width submenu, and wired it
  through tab stops, Tab/auto-indent/outdent/environment templates, and the
  native formatter indent size.

### Step 41 — Settings dialog and further latency measurement

- **Settings dialog.**  Added `AQXPreferencesController` (nibless, AquaTerm-
  style) with font family, font size, line spacing, indent width, and wrap
  toggle.  Settings apply live and persist in `NSUserDefaults`
  (`AQXFontName`, `AQXFontSize`, `AQXLineSpacing`, `AQXIndentWidth`,
  `AQXWrapLines`).  Replaced the View-menu indent-width submenu with
  `AquaTeX > Preferences...` (Cmd-,); wrap is now a settings option.
- **Latency probe on Puma VM.**  A synthetic 80-keystroke burst into the live
  app measured 0.465 s total (5.8 ms/char including 4 ms test sleep), i.e.
  ~1.8 ms app overhead/char on the VM.  Real PowerBook remains the authoritative
  test; the new build was deployed to `/tmp/AquaTeX.app` on 192.168.1.103.

### Step 42 — Second latency pass from VM profiling

- **Profiling.**  Sampled the app on Puma during an 800-keystroke burst.  The
  main thread was dominated by per-keystroke completion/window-server calls,
  current-line temporary-attribute churn, NSTextView spell cleanup/auto-scroll
  inside `insertText`/`didChangeText`, and per-keystroke timer churn.
- **Completion hot path fixed.**  `closePopup` called `orderOut:` on the hidden
  completion window on every keystroke (both text and selection change);
  it now checks `isVisible`.  `selectionDidChange` returns immediately when
  the popup is hidden, and context detection uses a stack buffer (512-char
  window) instead of `malloc`/`free`.
- **Editor redraw/attribute work reduced.**  Removed duplicate current-line
  update from `textDidChange` (selection notification already updates it);
  cached line-number lookups incrementally; cached highlight colors and
  current-line background dictionary; made current-line temporary-attribute
  updates incremental at end-of-line edits; syntax highlighting now removes
  only foreground temporary attributes, preserves current-line background,
  and is coalesced on a 0.25 s timer (including scroll/bounds changes).
  Title updates only on clean->dirty transitions.  Debounce timer is reused
  instead of invalidated/recreated per key.
- **NSTextView fast path.**  Disabled continuous spell checking and smart
  insert/delete.  Overrode `didChangeText` to post the edit notification
  without NSTextView's per-key spelling cleanup/full auto-scroll; single-char
  typing and backspace use our `applyReplacementRange` fast path, with
  auto-scroll deferred to the typing-pause highlight timer.
- **Result/verification.**  Post-change sample shows completion `orderOut:`,
  spelling cleanup, and per-key timer churn gone; editor insert/backspace
  handling dropped to a small fraction of main-thread samples (remaining
  time is normal AppKit glyph/ruler/preview redraw).  VM burst still reports
  ~6.6 ms/char because `CGPostKeyboardEvent` sleep + emulation overhead
  dominates; samples are the meaningful measure.  Verified typing, backspace,
  newline, and Cmd-S produce the expected document text.  Deployed updated app
  to the Puma VM (`~/Development/aqx/AquaTeX.app`); real PowerBook left on the
  previous build per instruction to avoid heavy transfer while away.

### Step 43 — Keep configured editor font after setString

- **Helvetica on default launch fixed.**  `AQXEditorTextView` now stores the
  configured `editorFont` via `setEditorFont:` and applies both
  `NSFontAttributeName` and paragraph style to loaded/empty text and typing
  attributes.  `NSTextView -setString:`/default text initialization could
  otherwise leave the empty/loaded document in Helvetica even though Settings
  showed Monaco; controller font changes and the initial Monaco setup now go
  through the same path.  Verified on Puma with a headless Cocoa test: after
  `setString:@"hello"`, both storage and typing font report `Monaco`.
  Updated VM app deployed to `~/Development/aqx/AquaTeX.app`.

- **Follow-up (new empty document):**  `applyReplacementRange` only added the
  paragraph-style attribute after replacing text, so the first character
  typed into an empty storage inherited AppKit's Helvetica default and
  subsequent text kept it.  It now also applies `NSFontAttributeName` with
  `editorFont`; verified on Puma that after `setString:@""` + first
  `insertText:@"x"` the storage font is `Monaco`, and a fresh GUI launch +
  typing `Hello` renders in Monaco.

### Step 44 — Fix crash when deleting the last character

- **Crash cause.**  The line-number cache added in Step 42 stored a location
  (1) for the single-character document.  On backspace, `textStorage`
  replacement triggered a selection-change notification before
  `applyReplacementRange` invalidated the cache; `lineNumberForLocation:`
  then read the cache location against the now-empty string / iterated past
  its end and crashed.  This also reproduced as `\` + backspace (the document
  became empty and then compiled), but any last-character deletion triggered it.
- **Fix.**  Invalidate the line-number cache before replacing storage when the
  edit occurs before the cached location, and defensively reject/reset the
  cache inside `lineNumberForLocation:` if the cached location exceeds the
  current string length.
- **Verified on Puma VM.**  Fresh launch → type `\` → backspace stays alive;
  type `x` → backspace stays alive; engine/app remain running and show the
  normal empty-document compile error instead of quitting.  Updated VM app
  deployed to `~/Development/aqx/AquaTeX.app`.

### Step 45 — Prevent completion popup flashing at bottom-left

- **Cause:** while the completion window was already visible, each candidate
  refresh called `setFrame:` with origin `(0, 0)` and only then moved the
  popup to the caret, briefly showing it in the bottom-left corner.  The
  popup was also initially created at `(0, 0)`.
- **Fix:** create the popup offscreen, compute the final caret-relative frame
  before changing it, set the final frame in one operation, and only call
  `orderFrontRegardless` when hidden (`displayIfNeeded` when already visible).
- **Verified:** built and deployed to Puma VM; typing `\sec` shows the popup
  at the caret without process errors.

### Step 46 — Read documents as UTF-8

- **Accented characters fixed.**  On Puma 10.1, `NSString +stringWithContentsOfFile:`
  decoded UTF-8 source as MacRoman, turning `é` into two mojibake characters
  in the editor and LaTeX input.  Added a helper that reads file bytes with
  `NSData` and decodes as `NSUTF8StringEncoding` (falling back to the legacy
  API if needed), used for document loading and the completion project index
  (`.tex`/`.bib` scans).
- **Verified on Puma VM** with a UTF-8 document containing
  `Décomposition mathématique: à, é, è, ç, ù, ô, î.`: both editor and preview
  display the accents correctly.  Updated VM app deployed to
  `~/Development/aqx/AquaTeX.app`.

### Step 47 — Stop scrollbar snapping back to caret

- **Cause:** `editorBoundsDidChange:` scheduled the highlight timer on every
  scroll/bounds change, and `highlightTimerFired:` unconditionally called
  `scrollRangeToVisible:[textView selectedRange]`.  Releasing the scrollbar
  fired a bounds notification, then the timer dragged the view back to the
  caret.
- **Fix:** only schedule the caret-follow scroll after actual text edits via
  `pendingCaretScroll`; clear that flag on scroll/bounds changes.  Scrolling
  still schedules deferred syntax highlighting but no longer moves the view.
- Updated VM app deployed to `~/Development/aqx/AquaTeX.app`.

### Step 48 — Feasibility report: porting the full TeXpresso incremental driver

**Why this is needed.**  The custom client in `src/aqx_compile.c` keeps one
snapshot up to `\begin{document}` and re-forks a child that re-reads and
re-typesets the whole body on every edit.  That is why a 25-page document takes
~18 s for an edit deep in the document.  The real TeXpresso incrementality is
in `vendor/texpresso/src/frontend/engine_tex.c` (+ `state.c`, `fs.c`,
`sprotocol.c`, `synctex.c`), which keeps a chain of forked checkpoints along
the file-read trace, rolls back to the nearest checkpoint before an edited
byte offset, and updates XDV/SyncTeX incrementally.  The real driver also
parses the `.synctex` stream that the engine already emits in `-texpresso`
mode, enabling cursor-line -> preview page forwarding.

**Puma build probe (2026-12-20).**  Copied the frontend sources to a temporary
tree and compiled them with the existing Puma GCC 3.3.6 toolchain using the
same flags as the renderer.  Results:

- `state.c`, `fs.c`, `myabort.c`, `synctex.c`, and `engine_tex.c` compile
  cleanly on Puma once the headers are decoupled from the SDL driver.
- `editor.h` only needs its `#include "driver.h"` removed for headless use;
  it then needs `<stdbool.h>` and `<mupdf/fitz/context.h>` plus the two-value
  `enum editor_protocol` (`EDITOR_SEXP`, `EDITOR_JSON`).  Full `editor.c`
  (sexp/json command parser) is not needed because our app can manipulate the
  engine state directly.
- `engine_tex.c` includes `mupdf/fitz/display-list.h` and has an unused
  `engine_render_page()` implementation.  We do not need display lists or
  PDF rendering because `AQXPreviewView` already renders raw XDV via
  `aqx_xdv`.  A tiny display-list typedef/stubs (or a Puma-guarded return
  NULL in `engine_render_page`) is enough.
- `sprotocol.c` compiles except for Puma 10.1 lacking `<poll.h>` and
  `<sys/uio.h>` (the latter only for `struct iovec`).  A 20-line select()
  fallback for `channel_has_pending_query()` plus `<sys/uio.h>` is sufficient.
- Missing MuPDF-shim APIs used by the frontend are small and implementable:
  `fz_append_data`, `fz_keep_buffer`, `fz_new_buffer_from_copied_data`,
  `fz_read_file`, `fz_is_point_inside_irect`/`fz_make_rect`/`fz_maxi`, and
  display-list stubs (`fz_new_display_list`, `fz_new_list_device`,
  `fz_close_device`).  Existing DVI/incdvi/shim objects and the current
  renderer remain usable.
- Missing editor callbacks are stubs or app hooks:
  `editor_append`, `editor_truncate`, `editor_flush`, `editor_synctex`,
  `editor_reset_sync`, `editor_notify_file_opened`, `editor_notify_lookup`.
  Our app will read output/log/XS buffers through small accessors added to
  `engine_tex.c` instead of the editor-protocol stream.

**Integration shape (recommended).**

1. Keep `AQXPreviewView` / `aqx_xdv` as the renderer and keep the existing
   `aqx_compile()` call shape as a bridge while replacing its implementation
   with a persistent `txp_engine` (`engine_tex.c`) driven synchronously in the
   existing compile worker thread.
2. On each call: compare/copy the new UTF-8 source bytes into the root
   `fileentry_t->edit_data`, compute the changed offset, call
   `begin_changes` / `notify_file_changes` / `end_changes`, then step the
   engine to termination.  `end_changes` rolls back to the nearest fork
   checkpoint and replays only the suffix.  Extract XDV bytes (and log) via
   `st.document.entry->saved.data` accessors.
3. Preserve aux convergence (refs/TOC/citations): `engine_tex` already tracks
   `aux_dirty`, `start_finishing`, and `finish_convergence`; the bridge must
   drive the same convergence/rerun loop as TeXpresso's `main.c`, and this
   needs regression tests against the existing ref/cite/TOC fixtures.
4. Expose SyncTeX after incremental compile: the engine already writes
   `.synctex`; `engine_tex` parses it with `synctex.c`.  Add an app query for
   `(source path, line) -> (page, x, y)` and have the preview scroll/switch to
   that page when the caret moves; page-click -> source line can follow later.
5. Verify process/checkpoint behavior on Puma and real PowerBook: number of
   retained forked checkpoints, COW memory on 10.1, quit cleanup killing all
   engine processes, error recovery when a child fails, preamble edits
   rolling back to restart, and first-compile latency.

**Feasibility verdict.**  Feasible with moderate work; no fundamental Puma
blocker was found in the compile probe.  The main risk is behavioral parity
around aux convergence/rerun and fork-checkpoint management on 10.1, not the
building of the driver.  Recommended approach: port the headless
`engine_tex`/`state`/`fs`/`sprotocol`/`synctex` driver with small Puma shims,
keep the existing `aqx_xdv` renderer, then add SyncTeX cursor forwarding and
big-document latency tests.  A full SDL2/MuPDF frontend port is not required.

### Step 49 - Headless TeXpresso driver integrated into aqx_compile

The hand-written protocol client in `src/aqx_compile.c` was replaced by the
vendored TeXpresso driver (`engine_tex.c` + `state.c`/`fs.c`/`sprotocol.c`/
`synctex.c`).  `AQXPreviewView`/`aqx_xdv` remain the renderer.

- `build.sh` compiles the driver sources with `-DAQX_PUMA=1
  -DAQX_HEADLESS=1`; `compat/mupdf-shim` gained display-list stubs and a few
  fitz helpers, and `myabort.c` got an empty `print_backtrace()` for Puma.
- `aqx_compile()` keeps its public API but now drives a persistent
  `txp_engine`: it chdirs to the document directory, seeds the root entry's
  `edit_data`, runs `begin_changes` / `notify_file_changes` / `end_changes`,
  steps until the run terminates, then loops finishing passes until aux files
  are byte-stable (max 5 reruns).
- Engine processes are tracked (`aqx_note_engine_pid`) and killed on
  shutdown so no `texpresso-xetex` is left behind.
- XDV, log and SyncTeX output are read back through small accessors added to
  `engine_tex.c` (`txp_engine_document_data`, `txp_engine_stdout_data`,
  `txp_engine_last_converged`, `txp_engine_clear_aux_dirty`).

### Step 50 - Incremental warm compiles: SEEN regression and convergence fixes

Warm compiles initially returned stale output or restarted from scratch.
Three separate causes were found and fixed:

1. **Dropped SEEN messages (engine protocol).**  The batched-output
   optimisation in `texpresso_protocol.c` stopped flushing `seen_pos`, so the
   frontend never learned how far a file had been read.  Rollback then could
   not find a valid snapshot.  `txp_flush_pending()` sends SEEN again and
   `txp_seen()` flushes when the file changes.  The deployed engine binary
   predates this source fix, so `engine_tex.c` also derives a conservative
   read position from READ requests until the engine is rebuilt.
2. **Dead top process in rollback.**  `process_pending_messages()` returned
   "ready" for a dead process without setting `rollback.flush`, so
   `rollback_end()` skipped the rewind.  It now sets the flag.
3. **Convergence always re-ran the whole document.**  The first finishing
   pass had no aux snapshot to compare against, so it always triggered a full
   re-run.  The converged aux stash now survives edits (it is released with
   the engine), so an edit that leaves aux files unchanged converges at once.
   The convergence branch also no longer pops the final process stack (which
   rolled the VFS back to the restart mark and destroyed the converged XDV,
   forcing yet another run).

Measured on the Puma VM with a 25-page document (`exercices.tex`, 68 KB):

| Case | Before | After |
|---|---|---|
| Cold compile | 81-85 s | 81-85 s |
| Warm edit (aux unchanged) | 42.7 s | **1.27 s** |
| `simple.tex` warm edit | 5.2 s | 2.6 s |

The cold time is unchanged (two full passes are needed for refs/TOC).  When an
edit does change aux files, one full convergence re-run is still needed (the
restarted process has to re-read aux from the beginning).

Correctness check: after a warm edit, the produced XDV is byte-identical to a
fresh compile of the same source (25-page document, 125301 bytes both).

### Step 51 - SyncTeX forward search in the preview

- `aqx_compile_result` now carries the raw `.synctex` records and the TeX
  scale factor (scaled points to 72 dpi points).
- `src/aqx_sync.[ch]` wraps the synctex parser with a small C89 API:
  `aqx_sync_forward(path, line, current_page, &page, &x, &y)` returns the
  page and the position in page points.
- `AQXPreviewView` gained `showPage:atPagePoint:`: it switches page,
  re-centers the target and draws a small triangle in the page margin.
- The controller queries on a 0.25 s debounce after caret moves and after
  each successful compile, matching the root document by base name.
- Verified on the VM with a 3-page document: caret on line 5 selects page 2
  and positions the marker.

### Step 52 - App build, highlighting recheck

- Full `./build.sh` on the Puma VM builds the app with the new driver,
  SyncTeX support and the preview/controller changes; deployed to
  `~/Development/aqx/AquaTeX.app` on the VM.
- The reported syntax-highlighting cutoff could not be reproduced with the
  current build: colors were present around line 600 of the 25-page
  `exercices.tex` and at line 2000 of a synthetic 4000-line document.  It was
  most likely fixed by the earlier highlighting rework (Steps 40-42).

**Open items.**  Rebuild `texpresso-xetex` from the current vendored sources
to drop the READ-position workaround; deploy to the PowerBook when available;
test error recovery and a preamble edit (full restart path) with the new
driver.

### Step 53 - Warm-edit latency breakdown in the app

Instrumented the app (compile thread + preview worker timestamps) on the Puma
VM with a 3-page document:

- Warm edit that can roll back into a live snapshot: compile 0.18 s, page
  rasterization 18 ms, preview updated 0.37 s after the edit.  Meets the
  0.4 s target.
- Warm edit that empties the process stack (for example an edit at the end of
  the document): 2.7 s.  The rollback goes to trace 0, all processes are
  popped, and a fresh `texpresso-xetex` reloads the format before running the
  document again.

The restart cost is engine startup, not rasterization.  Avoiding it would
need a live trace-0 snapshot; forking before fonts are loaded is known to
break TeXpresso on macOS, so no safe cheap fix was found.  The UI stays
responsive either way because compiles run on the worker thread.

### Step 54 - Barrier snapshot: warm edits anywhere in the document

Step 53's conclusion that an edit at the end of a small document must reload
the engine was wrong.  The real cause was the snapshot policy in
`engine_tex.c`: `need_snapshot()` required `incdvi_output_started()` under
`__APPLE__`, so a short document produced its only snapshot after all source
reads had happened.  Any root edit then rewound past trace 0, popped the
entire process stack, and respawned `texpresso-xetex`.

The working design ports the after-`\begin{document}` barrier from the earlier
custom driver into the TeXpresso frontend:

- `aqx_compile.c` splits the root source immediately after the active
  `\begin{document}`.  The synthetic root head carries the preamble, a small
  `\aqxPreload` font/box preload and `\input{aqx-snapshot-barrier}`; the
  synthetic `aqx-snapshot-barrier.tex` carries the document body, starting
  with `\aqxRefreshAux{}`.  That helper probes `\jobname.aux` with
  `\openin`/`\ifeof` and loads it only when present, so no separate VFS
  root-aux probe is needed.  The VFS suppresses the root `.aux` while no
  barrier process is live so the helper reads the previous run's aux instead
  of the half-written current output.
- The frontend hides the root `.aux` while no barrier process is live and
  forces a fork on the barrier's first read.  The paused parent becomes the
  reusable barrier checkpoint.
- The barrier open is deliberately not recorded as a trace entry (its `seen`
  stays `-1`), so the barrier checkpoint's trace position precedes the body
  read.  The first body read records the trace entry with previous `seen = -1`;
  edits at offset 0 of the body therefore roll back cleanly to the barrier
  checkpoint instead of underflowing the trace.
- The barrier read forces a fresh fork from the paused checkpoint; fences and
  later snapshots remain enabled for the body.  Rollback also guards against
  walking past trace 0 and handles an empty previous trace in
  `need_snapshot()`.  Barrier filenames in the result log and SyncTeX are
  rewritten back to the real root document basename so error lines and
  forward-search records never mention `aqx-snapshot-barrier.tex`.

Measured on the Puma VM with the 3-page `multi.tex` (128 bytes unchanged;
the earlier 157-byte note was stale):

| Case | Time |
|---|---|
| Cold compile | 6.2-6.3 s |
| Warm edit at document start | 0.293 s |
| Warm edit at document middle | 0.297 s |
| Warm edit at document end (before `\end{document}`) | 0.297-0.303 s |

Each variant's warm XDV was byte-identical to a fresh compile of the same
source.  `simple.tex` warm edits measured 0.313-0.320 s.  A document using
`\tableofcontents` and `\label`/`\ref`/`\pageref` warmed in 0.49-0.52 s
with aux convergence reached; all three warm outputs (1625, 1616 and 1616
bytes) were byte-identical to fresh compiles of the same sources, with no
undefined-reference warnings.  Filename rewriting was verified: SyncTeX
records `Input:6:multi.tex` / `err.tex` and the error log mentions `err.tex`,
not the hidden barrier name.

Error-recovery and preamble-edit cycles were also exercised with the
persistent engine.  An injected `\undefinedmacro` produced a reported
compile error without a crash, and fixing the source recovered on the next
warm run (6.64 s cold, 0.33 s error run, 0.29 s fixed run, no rerun on the
unchanged source).  Editing the preamble rolled back cleanly (6.62 s cold,
1.22 s warm) without crashing.

A clean large-document end edit on the 25-page `exercices.tex` (68 KB) took
0.69-0.72 s warm after a 95.9 s cold pass, producing a 122,928-byte, 25-page
XDV.  (An earlier test that inserted text in the middle of an `align*` block
injected hundreds of TeX errors and was discarded.)

**App latency pass.**  On the Puma VM the final app build measured 7.53 s for
a cold `multi.tex` open and 0.38-0.44 s from edit to preview for start, middle
and end edits after warm-up.  To get there, the compile debounce was lowered
from 0.20 s to 0.05 s (follow-up compiles now respect the same debounce while
the user is still typing), SyncTeX/error parsing moved to the compile worker
thread, and repeated no-error compiles skip the expensive empty error-table
reload.  The status line now shows two decimal places.  Preview rendering and
compilation remain off the main thread.  The 3-page preview displayed the
correct page text/page count; injecting an undefined macro before
`\end{document}` showed 1 TeX error in the status and `Build > Show Errors`
listed `Line 3: Undefined control sequence.`.

The rebuilt app was deployed to the Puma VM (`~/Development/aqx/AquaTeX.app`)
and the new binary was copied into the existing packaged
`/tmp/AquaTeX.app/Contents/MacOS/AquaTeX` on the real PowerBook (keeping its
bundled engine/texmf resources to avoid a heavy transfer); the old PowerBook
instance was killed and the new app relaunched successfully.

**SSH note.** For the interactive Puma build/test loop, establish one
persistent OpenSSH master socket with the legacy algorithms
(`ssh -M -S <socket> -o ControlPersist=3600 ... -f -N`) and reuse it for
subsequent commands and file copies instead of opening a new authenticated
connection per command.

### Step 55 - Keep typing responsive under warm compiles (VM-only test pass)

Lowering the edit debounce exposed editor typing latency again.  Two causes
were found on the Puma VM:

- `AQXPreviewView`'s worker called `setpriority(PRIO_PROCESS, 0, 10)` to nice
  itself.  On Puma `setpriority` is process-wide, not per-thread: a probe
  confirmed the main thread's nice value became 10 after the worker called
  it, so the UI thread itself was niced to 10.
- With a 0.05 s debounce, slow typing triggered repeated compiles, and the
  frontend compile thread did the full-source UTF-8 conversion on the main
  thread before detaching.

Fixes:

- Added `AQXLowerCurrentThreadPriority()` in `AQXCompat` using Mach
  `thread_policy_set(THREAD_PRECEDENCE_POLICY, importance = -10)` for only
  the calling thread.  It is called by the preview worker, the compile worker
  and the completion project-index worker; the process stays at nice 0
  (verified with `ps -o pid,nice,pri` while the preview worker is running).
  The `texpresso-xetex` child remains a separate nice-10 process.
- Compile debounce is adaptive: 0.05 s for an isolated edit after idle, 0.25 s
  while edits arrive less than 0.40 s apart (typing burst).  Follow-up
  compiles after a busy run schedule only the remaining idle delay instead of
  a fresh full interval.  This keeps edits async without compiling between
  keystrokes; the editor itself never waits for compile or rasterization.
- `AQXCompileJob` now carries an immutable `NSString` snapshot and converts it
  to UTF-8 on the compile worker instead of on the main thread.

VM verification (final build, `multi.tex`):

| Probe | Result |
|---|---|
| App process nice / engine child nice | 0 / 10 |
| Isolated single-char warm edit | 0.33 s preview status |
| Slow typing (120 ms/key, 21 chars) with compiles active during burst | all text entered; preview 0.55 s after last key |
| `sample` during slow typing | main thread idle in CFRunLoop 151/200 samples, drawing ~39/200; no compile/raster stall |

Per instruction, the PowerBook was left untouched this round and all tests
ran on the Puma VM.  The updated build was deployed to the VM's
`~/Development/aqx/AquaTeX.app`; further preview-latency tuning can continue
from here.

### Step 56 - Fix SyncTeX forward search across the barrier and add regression tests

The snapshot barrier split the root document into two SyncTeX inputs: the
synthetic preamble head kept the real document filename, and the barrier body
filename was rewritten to the same basename.  Forward search matched the first
`Input:` entry with that name (the empty preamble head) and stopped, so every
document line reported no match and preview navigation/marker stopped working.

- Fixed `synctex_find_target()` in `vendor/texpresso/src/frontend/synctex.c`
  to keep searching later input entries with the same path when an entry has
  no records, while preserving the best candidate found so far.
- Added `tests/test_synctex.c`: a pure SyncTeX unit test with two inputs named
  `dup.tex` (empty first entry, records in the second) that asserts lines 7
  and 9 map to pages 0 and 1 and unknown paths do not match.
- Added `tests/test_compile_synctex.c`: an integration test that compiles the
  three-page fixture through `aqx_compile`, checks that logs/SyncTeX hide
  `aqx-snapshot-barrier`, verifies lines 3/5/7 map to pages 0/1/2, performs a
  warm edit, rechecks the same mappings, and checks the XDV changed.
- Added `tests/run_tests.sh` to build current core/test objects with the Puma
  toolchain and run the SyncTeX unit test, the existing formatter/log-parser
  test (`tools/editor-c-test.c`), and the engine integration test when
  `AQX_ENGINE`/`AQX_TEXMF` are available (defaults to the VM paths).

VM results: `TESTS_RC=0`; all SyncTeX unit checks and all cold/warm
compile/SyncTeX checks passed.  Rebuilt app verified visually on the VM:
moving the caret to line 7 of `multi.tex` switches the preview to page 3
(`Third page gamma.`) and draws the red forward-search marker.  PowerBook was
left untouched.

### Step 57 - Warm-edit latency pass: glyph cache, aux embedding, snapshot budget

Goal: bring a warm edit in the app from ~0.7 s toward 0.2 s.  Measured on
the Puma VM (`multi.tex`, 3 pages):

- **Snapshot budget for small documents.**  Keeping every snapshot process
  alive after the barrier costs more than replaying a short body.  Warm
  `multi.tex` compiles dropped from 0.30 s to **0.18 s** by suppressing
  additional snapshots when the root document is 16 KiB or less
  (`txp_engine_set_doc_size`).  Larger documents keep the full snapshot
  chain.
- **Embed the root aux in the barrier body.**  Instead of the body opening
  `\jobname.aux` (two protocol opens plus a probe), the previous aux is
  inlined as `\@writefile`-suppressed lines under a group when it is
  present, non-empty and free of `%`/NUL (up to 8 KiB).  `refs.tex` warm
  compiles stayed at ~0.20 s and its warm XDV still matched a fresh compile.
- **Glyph outline cache in the MuPDF shim.**  `cg_build_glyph` re-loaded and
  re-decomposed every glyph outline on every draw.  Outlines are now cached
  per `fz_font` (hash buckets, freed with the font) and each text batch is
  filled as one path.  A `sample` during preview redraws showed
  `FT_Load_Glyph`/CFF decoding dominating before the change.
- **Persistent compile worker thread.**  The controller now keeps one
  worker thread fed by an `NSConditionLock` job slot instead of detaching a
  thread per compile; the job carries an immutable `NSString` snapshot that
  is converted to UTF-8 on the worker.
- **Per-thread worker precedence instead of process nice.**  On Puma
  `setpriority(PRIO_PROCESS, ...)` is process-wide, so nicing the preview
  worker niced the whole app including the UI thread.  `AQXCompat` now uses
  Mach `THREAD_PRECEDENCE_POLICY` on the calling thread only (importance
  -1); `ps` shows the app at nice 0 while the engine child stays nice 10.
- **Adaptive compile debounce.**  0.05 s for an isolated edit after idle,
  0.25 s while edits keep arriving within 0.40 s (typing burst); follow-up
  compiles wait only the remaining idle delay.  A first edit with no burst
  starts compiling immediately, so a single warm keystroke does not pay the
  debounce.

Final VM numbers: headless warm compile 0.17-0.18 s (was 0.30 s); app
single-character warm edit to preview status **0.33 s**; a 7-character
phrase edit 0.59 s; all 25 regression checks (`tests/run_tests.sh`) pass.
The remaining app-side gap over the headless compile is the engine fork plus
preview rasterization.  PowerBook was left untouched per instruction; the
final build is deployed to the VM only.

### Step 58 - GUI vs headless warm-compile gap

The warm compile inside the app was consistently slower than the headless
vary test on the same document (about 0.3 s vs 0.18 s).  Instrumenting the
controller (edit, request, compile start/end, preview callback) and sampling
the app during a compile showed:

- The compile worker spends almost all its time in `select` waiting for the
  engine child: the work is in the child process.
- The child was started with `setpriority(PRIO_PROCESS, 0, 10)`.  On Puma
  the GUI process keeps drawing (the preview page image is decoded and blitted
  on every flush) at nice 0, so the nice-10 engine was starved and ran about
  2x slower than in the headless test, where the frontend is idle.
- The main thread during a warm compile is busy with `AQXPreviewView`
  `drawRect:` (`CGContextDrawImage`/`img_decode_read`) and text drawing.

Setting the engine child to nice 0 removed the starvation: GUI warm compile
dropped from 236-456 ms to **186-229 ms** (headless 176-183 ms), and the
edit-to-preview status from 0.34-0.64 s to about 0.34 s, with preview
rasterization/callback typically 13-135 ms of that.  A 20-character typing
burst at 120 ms/key still processed all keys during compiles.

One launch of the app died right after startup with the system
"unexpectedly quit" dialog and no crash log; it did not reproduce on the
following launches.

### Step 59 - Big-document warm measurements (25 pages)

With the GUI engine child at nice 0, the app and the headless test now agree
on small documents (GUI warm compile 186-229 ms; headless 176-183 ms).  The
25-page `exercices.tex` (68 KB) was then measured in both:

- Headless repeated end edits: cold 95.6 s, **first warm run 27.0 s**, then
  1.03 s, 0.59 s and 0.59-0.61 s for the following runs.
- The first warm run's log shows a rollback from trace 500 to 290 that pops
  the whole snapshot chain (132 engine processes closed, 135 CHLD events,
  zero new forks).  Later runs start from the pruned chain and only handle
  2 processes.
- The same document in the GUI showed a warm compile of 30.2 s for the first
  edit after the cold run, with the main thread taking 17 s before it could
  even reach `requestCompile`, then the steady state again matched the
  headless numbers.

So the long tail is the engine's snapshot chain teardown after a long cold
run, not the GUI: the stack of mid-document checkpoints is expensive to roll
back, and it self-prunes after one compile.  Steady-state warm compiles for
this document are ~0.6 s in both GUI and headless; 0.1-0.2 s for a 25-page
document would need a different snapshot model (fewer, cheaper checkpoints),
not a GUI fix.  A follow-up could decimate the chain more aggressively after
convergence, before the first edit arrives.

### Step 60 - GUI edit path review: one render per compile, deferred SyncTeX,
### snapshot throttling

Reviewed the whole warm-edit path (editor keystroke, compile worker, preview
worker, paint) on the maximized Puma window (`multi.tex`) and the 25-page
`exercices.tex` benchmark.  Findings and fixes:

- **Preview was reset and redrawn several times per compile.**  `loadXdv`
  reset page/zoom/pan to page 1 on every result, then `syncPreviewToCaret`
  called `showPage:` which invalidated the render again (extra XDV parse and
  page raster), and the old pending-target retry in `applyResult:` could
  schedule a third render.  `loadXdv` now keeps page, zoom and pan,
  `compileFinished` passes the page directly, and the worker computes target
  pan and renders once.  A preview load now does exactly one parse
  (`parse-start` -> `render` -> `apply` -> `draw`).
- **Sync preview re-rendered stale XDV during compiles.**  Caret-sync timers
  fired 0.25 s after typing even while a compile was running, re-rasterizing
  the old page and stealing CPU from the engine.  `scheduleSyncPreview` is
  gated on `compiling`/`needsRecompile`/`debounceTimer`; `showPage:` only
  re-renders when the page changes or the target is outside the visible
  viewport, and marker moves use a tiny overlay.
- **Marker overlay on 10.1.**  OS X 10.1 `NSView` has no `-setHidden:` (it
  threw during window setup); the overlay uses its own visibility flag.  The
  preview's `drawRect:` now paints only the dirty rect's background, skips
  the image when the dirty rect does not intersect `imageRect`, and paints
  two thin shadow strips instead of two full-page fills when a bitmap is
  present.  The worker's marker subview also no longer forces a full page
  repaint.
- **Premultiplied-first pixel format.**  The page bitmap context and
  `CGImage` now use `kCGImageAlphaPremultipliedFirst` instead of
  `kCGImageAlphaNoneSkipLast`.  On a maximized window, a full-page draw went
  from ~129 ms of `CGContextDrawImage` decode + ~43 ms fills to ~57 ms
  decode + ~30 ms total fills.
- **Lazy SyncTeX.**  `aqx_compile_preview()` skips the SyncTeX fetch; the
  compile worker posts the preview result first and then requests
  `aqx_compile_fetch_synctex()` only when no newer edit arrived during the
  compile.  The fetched stream is passed through the barrier filename
  rewrite (otherwise forward search looks for `aqx-snapshot-barrier.tex` and
  misses), then `synctexReady:` installs it and moves the preview marker.
  Removes 85-150 ms from the 25-page warm compile critical path.
- **Pause-only preview for large documents.**  Documents over 16 KiB use a
  0.15 s idle debounce and 0.40 s typing-burst debounce (instead of 0.05 s /
  0.25 s), so typing bursts do not queue a 0.6-9 s compile per keystroke.
- **Snapshot forks throttled by wall clock.**  The engine's query timestamps
  are not in ms; the old `time > 500 + last_time` condition created a
  snapshot on almost every file read during a long compile (75 forks in the
  first 30 s).  Each fork of a snapshot process costs a few hundred ms on
  Puma.  `need_snapshot` now grants periodic snapshots only after the
  barrier is live and at most once per second of wall time (small documents
  <=16 KiB still skip periodic snapshots entirely).

Measured on the VM:

| Case | Before | After |
|---|---|---|
| Cold 25-page compile, headless | 95 s | 64.6 s (11 snapshots) |
| Warm top/middle edits, 25 pages, headless | 82 s in GUI, 38-181 s headless | 12-13 s stable |
| Maximized `multi.tex` single-char edit to status | 0.74 s reported / 0.43-0.50 s visual | 0.32 s status, ~0.42 s visual incl. paint |
| Maximized warm compile phase | 330-440 ms | 186-210 ms clean (up to ~390 ms under VM load) |
| Preview page paint (maximized) | ~174 ms | ~87-102 ms |

Remaining bottleneck for the 25-page heavy-math document is that any edit
that changes the root `.aux` makes the barrier body differ near its inlined
aux block, so rollback goes all the way to the barrier and replays the full
body (~9.5 s without snapshot overhead on this VM).  Next candidate: keep
aux refresh out of the barrier body or otherwise avoid re-invalidating the
whole body for aux-only changes, and revisit whether per-page checkpoints
are worth their fork cost.  All 25 regression checks pass (`run_tests.sh`).

### Step 61 - Big-document end edits, marker repaint fix, debounce settings

**Big-document cold stabilization.**  Repeated end edits in the 25-page
`exercices.tex` were fast once the engine had settled (0.48-0.61 s), but the
*first* warm edit after a cold compile took ~13 s: the cold pass changes the
root `.aux`, and because the aux block is inlined at the start of the
barrier body, that first edit rolled back to the barrier start.  The first
compile of a fresh session now checks whether the aux changed during the
pass; if so it runs one hidden warm pass with the stable aux before
returning.  Headless `compile-vary-test` end edits:

| Run | Before warm-up pass | After warm-up pass |
|---|---|---|
| Cold | 62.8 s | 75.0 s |
| 1st warm end edit | 13.1 s | **1.29 s** |
| Next end edits | 0.49-0.55 s | 0.54-0.61 s |

Middle/top edits still replay from the barrier as expected (~12-13 s on the
VM for this heavy 25-page document, ~9.5 s pure TeX pass plus snapshot
overhead); late-document edits resume from the tail checkpoint.

**Marker subview removed.**  The separate transparent marker `NSView` added
in Step 60 was causing extra parent repaints when moved; on OS X 10.1 the
non-opaque child invalidation was expensive (100-160 ms around compiles).
The marker is now drawn directly by `AQXPreviewView` and moves invalidate
only the old/new marker rect; full maximized-preview drawRect runs in
~8-10 ms for the small doc (and no longer fires during typing).

**Configurable debounce.**  Settings now has `Idle delay (s)` and
`Typing delay (s)` fields backed by `AQXIdleDebounceSeconds` (default 0.05)
and `AQXTypingDebounceSeconds` (default 0.35), clamped 0-5 s.  Every edit
goes through `scheduleCompile` using the selected delay; the burst-detection
gap is `max(0.40, typing delay)`.  On the maximized Puma window a warm
`multi.tex` edit now reports **0.26 s** status (50 ms idle delay, ~150 ms
compile, ~42 ms preview parse/render, ~13 ms apply, ~8 ms paint).

**GUI big-document end-edit measurement (maximized, 25 pages):** first warm
end edit after cold reports 1.81 s status; steady end edits report **0.83 s**
(624 ms compile, ~130 ms preview render, ~70 ms apply/notify, ~10 ms paint).
Typing bursts remain responsive; the first key starts a compile and the
follow-up waits the typing debounce.

Clean build deployed to the Puma VM (`~/Development/aqx/AquaTeX.app`) and to
the real PowerBook (`/tmp/AquaTeX.app/Contents/MacOS/AquaTeX`, keeping its
bundled `Resources/texpresso-xetex` and `texmf`); the old PowerBook app and
engine processes were killed, the new binary was started, and the bundled
engine runs on a test document.  All 25 regression checks still pass.

### Step 62 - Sync marker repaint, compile-run timer, settings help

- **Sync marker lag/repaint.**  Arrow-key preview sync updates were marked
  dirty from a timer, but on 10.1 AppKit did not repaint the marker until the
  next input event, so moving between close lines showed the previous line's
  triangle (and rapid moves could leave overlapping marks).  `AQXPreviewView`
  now calls `displayIfNeeded` after marker-only updates and after applying a
  new page result, and hides the old marker immediately when switching pages.
- **Compile status excludes debounce.**  `compileStartTime` was taken from
  `lastEditTime`, so the "Preview ready (0.xx s)" figure included the
  configured idle/typing delay.  It now starts when the compile worker is
  actually given the job; the maximized `multi.tex` status returned to
  0.26-0.28 s with the default delays.
- **Settings help.**  The Settings dialog explains the two fields inline
  ("Idle: wait before compiling an isolated edit." / "Typing: pause required
  after rapid edits.") and provides tooltips on the debounce combo boxes.
  The idle/typing defaults remain 0.05 s / 0.35 s, user-configurable 0-5 s.

### Step 63 - Mid-document delay analysis, toolbar, crop to content, gutter bar

**Mid-document edit analysis (25-page `exercices.tex`).**  Accumulating
headless edits at byte 36806 (inside the math body) roll back to the
checkpoint at trace 360 and replay pages 13-25; pages 1-12 (60 KB of 123 KB
XDV) are retained.  Steady VM timings: 7.2 s with periodic snapshot creation
during replay, 5.6 s with snapshot creation disabled (the same test binary
with a temporary policy switch), so checkpoint forks are ~1.6 s of the cost
on Puma.  On the PowerBook the same suffix takes ~25 s (end edits replay < 1
page: 1.29 s).  The remaining cost is XeTeX executing 13 pages of the
document; TeX page breaking/counters/macros are stateful forward, so a
checkpoint *after* the edit cannot be reused and no snapshot density removes
the suffix execution.  Normal TeXpresso uses the same rollback/replay model;
sub-second mid-doc latency on modern hardware comes from faster TeX
execution, not from avoiding the suffix.  Cutting this on a G4 would require
a different incremental typesetter or unsound page-level reuse.

**UI work in this pass:**
- **Native Aqua toolbar**: Recompile, Previous, Next, SyncTeX (red target /
  grey when off), Crop, and a Zoom popup (Fit/50/75/100/125/150/200%).
  Icons are drawn programmatically, labels appear under each item, and
  toolbar space items add padding; View menu gained Crop to Content
  (Cmd+Shift+C) and Enable SyncTeX (Cmd+Shift+Y).  SyncTeX disabled skips
  lazy SyncTeX fetches and hides the gutter marker; re-enabling recompiles.
- **Crop to content**: the MuPDF shim gained a bounds-only `fz_device`
  (`fz_new_bbox_device`) that tracks path and glyph outline bounds without
  drawing; `aqx_xdv_page_content_bbox()` exposes per-page content bounds.
  The preview worker caches the bbox per page and fits/renders the padded
  content box (capped at 6x zoom) when Crop is on.  Crop state is persisted.
- **Center divider**: replaced NSSplitView pinstripes with a 9 px graphite
  bar (subtle edge lines, no texture).  The SyncTeX marker moved to this
  fixed divider as a bright red-orange triangle with a light outline, so it
  stays visible when zoomed or cropped; the in-margin triangle was removed.
- **Settings layout**: explanations sit above a dedicated centered Close
  button row; opening Settings focuses the Close button so Return closes
  when nothing else is focused.  Confirmed with Return key on the VM.

### Step 64 - Retro Aqua toolbar, fit-width crop, page-sync navigation

- **Toolbar rebuilt around classic glossy Aqua icons** (34 px circular gradient
  orbs, deeper bottom shade + top gloss, muted steel-blue for navigation,
  coral SyncTeX, sage crop, teal zoom).  Icons are fixed-width 76 px custom
  cells with the native toolbar label drawn once beneath them (the earlier
  custom caption duplicated the label and was removed), giving equal icon
  spacing: Prev Page / Next Page / Crop / Zoom on the left, SyncTeX and
  Recompile on the right.  Recompile's circular arrow tip now follows the
  arc tangent; crop brackets pulled inside the orb.  Zoom is a magnifier
  button that opens its preset menu directly (no toolbar update during the
  zoom action, so icons no longer disappear).
- **Crop fits width by default** (capped at 8x) and top-aligns content taller
  than the viewport, so cropped pages use the full viewport width without
  gray side columns.  "Fit Cropped Page to Width" (Cmd+Shift+W, View menu)
  toggles between fit-width and fit-page crop; persisted with the crop flag.
- **Lighter divider**: 12 px light-gray bar (0.77 with edge/highlight lines)
  and a saturated red-orange marker with a white outline for stronger
  contrast; remains fixed on the divider when zoomed/cropped.
- **Prev/Next page sync with the editor cursor**: added
  `synctex_page_first_line()` to find the topmost source line on a page from
  the page's SyncTeX text records, wrapped as `aqx_sync_page_first_line()`.
  When SyncTeX is enabled and fresh, Next/Prev Page move the editor caret to
  the start of that line and scroll it into view; with SyncTeX disabled the
  cursor is left untouched (verified on the VM: Next Page from multi.tex
  moved the caret to line 5 "Second page beta.").  UI tooltips use plain
  ASCII "Command+..." instead of the Unicode command glyph, which OS X 10.1
  tooltips rendered as garbage.

### Step 65 - Toolbar polish, fit-width crop toggle, page-sync inverse, prefs layout

- **Toolbar final polish**: all items use 76 px wide custom cells so icon
  centers are equally spaced with one native caption under each (the extra
  custom caption that caused duplicate labels was removed).  Prev Page /
  Next Page / Crop / Zoom sit on the left; SyncTeX / Recompile on the right.
  Icons are crisp 34 px classic glossy Aqua orbs with subtler steel-blue,
  coral, sage and teal gradients; the recompile arrow tip now follows the arc
  tangent, crop brackets are smaller, and Zoom is a magnifier button whose
  click opens the preset menu (Fit/50/75/100/125/150/200%) without touching
  toolbar items, so icons no longer disappear on zoom changes.  Tooltips use
  plain ASCII "Command+..." because 10.1 rendered the Unicode glyph as junk.
- **Crop fits width by default** (max 8x, top-aligned when taller than the
  viewport) with a View menu toggle "Fit Cropped Page to Width"
  (Cmd+Shift+W) persisted in `AQXPreviewCropFitWidth`.
- **Prev/Next page follows SyncTeX into the editor**:
  `synctex_page_first_line()` scans the page's SyncTeX text records and picks
  the topmost record matching the root document; Next/Prev Page moves the
  editor caret to that line's start and scrolls it into view.  Only active
  when SyncTeX is enabled and fresh; disabled leaves the caret alone.  Added
  page-offset bounds checking in this scan.
- **Gutter**: 12 px light-gray divider with a red-orange marker outlined in
  white.
- **Settings layout mirrors AquaTerm**: right-aligned custom labels in a
  fixed 108 px column, controls on identical 26 px rows at x=126, 440 px
  window, hints above a dedicated bottom row with the Close button
  right-aligned, and equal top/bottom padding.  Enter still closes when
  nothing else is focused.
- **Crop crash report**: one "unexpectedly quit" was reported after page
  turns + Crop but could not be reproduced afterwards (no crash report
  generated).  Reviewed the bbox device bounds and worker paths, added
  bounds guards to the page-line SyncTeX scan and page index check, and
  stress-tested repeated page turns plus crop toggles on the VM without a
  failure.

### Step 66 - Toolbar press feedback, borderless crop, bottom pager, wrapped gutter, SyncTeX page fixes

- **Toolbar pressed state**: `AQXToolbarButton` now dims its icon to 50% while
  the mouse is held down and restores it on release; the menu-backed Zoom
  button dims while opening its menu.  Released outside cancels the action.
- **Crop mode is borderless**: the preview no longer paints the drop-shadow
  strips around the page bitmap in crop mode (including the placeholder
  frame before the first bitmap arrives), so cropping actually reclaims the
  space.  The crop toolbar icon's corner brackets were inset and thinned so
  they no longer touch the orb rim.
- **Recompile icon**: circular arrow redrawn with the arrowhead at the top of
  the arc, slightly wider and following the tangent.
- **Bottom-right page selector**: removed "page N of M" from the Preview
  status messages and added a dedicated pager at the right of the status
  bar: flush left/right arrow caps drawn as classic Aqua/Mac OS 9 buttons
  around an editable page-number field, followed by "of N".  The arrows
  page and run inverse SyncTeX caret sync; typing a page number and pressing
  Return jumps to that page.  Disabled arrows are grayed automatically.
- **Status LED**: a small glossy round indicator at the left of the status
  bar is red while compiling/pending/rendering and green when the preview
  is up to date.
- **Wrapped-line gutter**: line numbers are drawn only at the first visual
  row of a logical line; continuation rows leave the gutter blank.
- **SyncTeX page navigation hardening**:
  - `synctex_page_first_line` now skips the shipout record (the line that
    triggered the page break at the top of each page), which previously
    returned a line from the next page on the big 25-page document.
  - Added `synctex_page_line_position`; `aqx_sync_forward` first checks the
    currently displayed page.  If the requested source line is also
    rendered there (long paragraph continuing across a page break),
    preview stays on the current page instead of jumping back to an
    earlier occurrence ("behind").
  - `syncEditorToPage` verifies the candidate line with forward SyncTeX and
    scans a few continuation lines if needed so the caret lands on the
    requested page.
  - Added page-first-line assertions to `tests/test_compile_synctex.c`
    (31 checks pass on the VM).
- Tested on the Puma VM: settings/UI, borderless crop, toolbar press dim,
  custom pager arrows and typed jump, wrapped-line gutter, 25-page SyncTeX
  mapping for every page, and all 31 regression checks.  Deployed the final
  build to VM and PowerBook.

### Step 67 - Native log tabs, live preview toggle, pager/crop/status polish and resize fixes

- **Native bottom panel tabs**: replaced the Errors/Build Log push buttons
  (whose Puma Aqua bezels were clipped) with a real `NSTabView` using
  `NSTopTabsBezelBorder`.  Puma's native tabs are centred by default; an
  `AQXTabView` subclass overrides `_layoutTabs` (the same Puma trick used
  by AquaTerm) to shift all tab rects left to x=8.  The private layout
  helper is left to AppKit to invoke (calling it manually crashed during
  panel show).  Added a subtle top separator (highlight + dark line) on the
  panel background, increased the docked panel height to 200 px for a larger
  error/log viewport, and kept the window background pinstripes behind the
  tabs.  Log is scrolled to the top, and grows vertically for long logs.
- **Log/Errors toolbar & menu**: added an amber document "Log" toolbar orb
  and `Build > Show Build Log` (Cmd+Shift+L); existing `Show Errors`
  (Cmd+Shift+E) opens the Errors tab; both share the panel.  Toolbar item
  images now update the custom button images too (SyncTeX/Crop/Live state
  colors refresh correctly).
- **Live preview toggle**: new "Live" toolbar orb (bright blue with pause
  bars when auto-compiling, gray with play triangle when paused) and
  `Build > Live Preview` (Cmd+Shift+P), persisted in
  `AQXLivePreviewEnabled`.  When paused, edits do not schedule compiles,
  pending auto-compiles are cancelled and the status bar says
  "Live preview paused - press Recompile"; Recompile still builds manually.
- **Pager polish**: native gradient square bezel buttons
  (`NSRegularSquareBezelStyle`) at full status-bar height, with dark arrow
  images whose triangle area centroid is centred in the button.  The
  "of N" label width is measured from its text (no dead frame padding),
  sits 2 px after the next button and right-aligned 7 px from the window
  edge (matching the left LED's ~9 px visual inset).  Prev Page caption is
  now "Prev. Page".
- **Icons**: Recompile circular arrow rotated 90 degrees left (tip
  upper-left), Live and Log orbs added.
- **Status orb**: layered glossy Aqua orb (contact shadow, dark-to-light
  body gradient, bottom caustic, upper gloss and specular highlight, dark
  rim + inner highlight) instead of the flat dot; red while busy, green
  when ready.
- **Crop uses full viewport width**: crop mode now uses zero outer margin
  in fit-width/fit-page layout, removing the gray side margins.  Preview
  pan resets to zero when the view resizes, so opening the bottom panel
  keeps the cropped page top visible instead of scrolling into blank white
  space.
- **Split-view resizing rewraps text**: controller is the NSSplitView
  delegate and observes `NSSplitViewDidResizeSubviewsNotification`;
  `syncEditorWidth` updates the text container width/inset and forces a
  redraw.  Dragging the divider now rewraps the editor immediately.
- Verified on the Puma VM: native left-aligned tabs, panel height/separator,
  log tab switching, log growing, Live toggle pause/manual build, split
  drag rewrap, pager layout/spacing/arrow centering, borderless crop and
  all 31 regression checks.  Deployed the final build to VM and PowerBook.

### Step 68 - Resizable log panel, yellow error status, completion debounce, recent files, right gutter, shortcuts

- **Docked panel padding/tabs**: `NSTabView` page frame offset so top and
  bottom visual padding match (about 8-9 px including native bottom shadow)
  instead of clipping the shadow at the bottom edge.  Error table height is
  now computed from row count so the error list actually scrolls and shows
  its vertical scrollbar when there are more rows than fit; page resize
  callbacks keep the table and log views fitted when tabs/resize change.
- **Panel resizable**: added a draggable 6 px splitter bar above the panel
  (pinstriped like the rest of the chrome with separator lines and grip
  lines); dragging resizes the panel between 110 px and the space allowed
  (leaving at least 140 px for the editor/preview), persisted in
  `AQXErrorPanelHeight`.  Window restores that height on launch.
- **Resize cursors**: the split bars use AppKit's native Puma resize
  cursors (`_verticalResizeCursor` for the horizontal panel splitter and
  `_horizontalResizeCursor` for the vertical editor/preview splitter, the
  same cursors `NSSplitView` uses).  A drawn fallback remains only if those
  selectors are unavailable; both splitters register cursor rects and
  invalidate them on resize.
- **Vertical splitter style**: matched the horizontal splitter style with
  pinstriped background, edge separator lines, and centered gray grip
  lines.
- **SyncTeX gutter moved to right edge**: the 12 px light-gray gutter now
  sits at the far right of the window (above the panel/status bar), with the
  red-orange marker triangle pointing left at the page; the center splitter
  is now a thin draggable pinstriped bar without the marker.
- **Status orb + errors**: orb turns yellow when compile produced TeX errors
  while the preview still displays, red while busy, green when clean.
  Status text becomes clickable (with tooltip "Click to show TeX errors")
  only while `texErrors` is non-empty, opening/switching the bottom panel to
  the Errors tab.  Click is ignored when there are no active errors.
- **Disabled prev/next toolbar buttons**: custom toolbar buttons now have an
  enabled state; Prev/Next Page dim to 28% and ignore mouseDown entirely
  when there is no page before/after (so clicking a disabled button cannot
  dim it further).  State updates on every page change.
- **Completion debounce**: completion context/candidate refresh is deferred
  through a timer (`AQXCompletionDelaySeconds`, default 0.12 s) instead of
  sorting/filtering synchronously on every keystroke; pending updates are
  cancelled when the popup closes.  Added "Completion (s):" row and hint in
  Settings (window height increased, top/bottom margins preserved).
- **Recent documents**: `File > Open Recent` submenu populated from
  `AQXRecentFiles` (most recent first, max 10), rebuilt on open/save via
  `AQXRecentFilesChangedNotification`, with "Clear Menu".  Opening a recent
  document routes through `openPath:` and updates the list.
- **Keyboard shortcuts**: Recompile Cmd+R (Cmd+B still compiles), Live
  Preview Cmd+Shift+P, SyncTeX Cmd+Y, Show Build Log Cmd+L, Show Errors
  Cmd+Shift+E; toolbar tooltips mention the shortcuts.  Build/View menu key
  equivalents updated.
- **Settings persistence**: everything is stored through NSUserDefaults in
  `~/Library/Preferences/com.aquatex.AquaTeX.plist` (font, size, spacing,
  indent, wrap, idle/typing/completion delays, SyncTeX, crop/fit width, live
  preview, error panel height, recent files); preferences calls
  `synchronize` on apply.
- Verified on Puma VM: native tabs left aligned, table scrolling and
  scrollbar with 30 errors, yellow status orb, clickable status opening
  Errors, panel drag-resize, resize cursors on both splitters, right-edge
  marker gutter, disabled Prev Page dimming, completion settings layout,
  recent-files defaults, and all 31 regression checks.

### Step 69 - Wrapped indentation cap, splitter minimums, Log toggle and panel padding

- **Narrow-editor wrapping**: continuation `headIndent` for deeply indented
  LaTeX lines is capped at 6 columns instead of following 24-34 column
  source indentation, so wrapping does not collapse to one or two characters
  per row in a narrow editor.  The central splitter now enforces a 210 px
  minimum editor pane and 160 px minimum preview pane; dragging to the
  minimum and expanding again rewraps cleanly.
- **Log button toggle**: clicking Log closes the bottom panel immediately
  whenever either the Errors or Build Log tab is open; it only opens the
  Build Log tab when the panel is hidden.
- **Panel top padding**: reduced by 3 px (8 px visual gap down to ~5 px)
  while leaving the bottom padding/shadow clearance unchanged.

### Step 70 - Hide unused scrollbars and SyncTeX gutter when disabled

- **Editor scrollbar auto-hide**: `updateEditorScrollerVisibility` measures
  the laid-out text height against the scroll view viewport and toggles
  `hasVerticalScroller:` off when everything fits, giving the saved width
  back to the wrapped text.  Runs on load/new/format, wrap changes, split
  resize, window layout and after the typing highlight timer settles.
- **Errors/Build Log scrollbars auto-hide**: the panel's error table and
  build-log text view compute whether their content exceeds the tab
  viewport and remove the vertical scroller when not needed (and restore it
  when content/panel size requires scrolling).  No more empty scrollbar
  tracks in short panels.
- **Right SyncTeX gutter removed when SyncTeX is off**: the 12 px gutter is
  only laid out while SyncTeX is enabled; toggling SyncTeX off relayouts
  the split view so the preview uses the full width, and marker updates are
  suppressed while disabled.  Toggling it back restores the gutter/marker.

### Step 71 - Reproducible build entry points and saved Puma instrumentation

- **`build.sh` auto-detects FreeType on the VM**: when `AQX_GNUPREFIX` is
  unset it uses `/tmp/aqx-prefix` if present, else
  `$HOME/Development/aqx/toolchain`; toolchain/framework defaults already
  point at the VM locations.  A plain `sh build.sh 10.1` now succeeds in the
  synced VM checkout without environment prefixes.
- **`scripts/build-current.sh`**: one-command Puma build wrapper:
  `sh scripts/build-current.sh [--fresh] [--launch] [document.tex]`.  Builds
  through `build.sh`, installs the result to `~/Development/aqx/AquaTeX.app`
  (`AQX_APP_DEST` override), optionally kills old app/engine processes with
  `--fresh`, and opens the new app with the optional document.  Verified on
  the VM with `AQX_APP_DEST=/tmp/aqx-build-current-test.app` (full build +
  install succeeded).
- **Instrumentation moved into the repository**: the session's Puma GUI
  helpers are now versioned under `tools/` — `puma-capture.c` (already
  tracked), plus `puma-sendkeys.c`, `puma-mouse.c`, `puma-drag.c`,
  `puma-move.c`; `scripts/build-puma-tools.sh` builds all five into
  `build/puma-tools` on the Puma VM, and `tools/README.md` documents usage,
  coordinates and caveats.  These were the tools used for synthetic clicks,
  keyboard shortcuts/chords, splitter panel drags, resize-cursor hover
  checks and framebuffer captures (VM 1920x1200 and PowerBook 1152x768).
- One-off diagnostics used during the session (headless SyncTeX line-map
  probes, bbox/cursor probes, button-style probes) were temporary `/tmp`
  tools; their findings are recorded in Steps 60-70 above.  Reusable
  headless probes already live in `tools/` (`compile-test.c`,
  `compile-vary-test.c`, `sync-test.c`, `xdv-render.c`, `cgpdf-render.c`).

### Step 72 - Reset Defaults button in Settings

- Added a native **Reset Defaults** button on the bottom row of Settings
  (left of Close, widened so the full label renders in Puma's rounded
  bezel).  It removes the stored font/size/spacing/indent/wrap/idle/typing/
  completion keys from `NSUserDefaults`, synchronizes, reloads the controls
  from defaults and re-applies settings live.  Close remains the default
  Return-key button.

### Step 73 - Typing responsiveness with live preview (background engine priority, adaptive debounce)

- Performance investigation: the compile worker thread was lowered with a
  Mach precedence hint, but the actual XeTeX engine processes were still
  spawned at BSD nice 0 (the child even called `setpriority(..., 0)`), so on
  a single-CPU PowerBook a compile could starve AppKit typing/event handling.
  In addition, an isolated keypress after a >0.4 s pause used the 0.05 s idle
  delay and could launch a heavy big-document compile mid-typing; preview
  results also forced a synchronous `displayIfNeeded` on the main thread.
- **Code fixes**:
  - `engine_tex.c` child processes now set `AQX_ENGINE_CHILD_NICE` (15)
    before `execvp`; all engine/fork children inherit background priority,
    so typing preempts compilation while an idle UI still gives the engine
    the full CPU (compile time unchanged when not competing).
  - Added pure `src/aqx_policy.c/h` with `aqx_effective_compile_delay()`.
    If the previous compile took > `AQX_SLOW_COMPILE_SECONDS` (0.9 s), an
    isolated edit also waits the typing debounce (e.g. 0.35 s) instead of the
    0.05 s idle delay, preventing a heavy compile from starting on the first
    keystroke after a thinking pause.  Fast documents retain the 0.05 s idle
    latency.
  - `compileFinished` records actual compile duration and uses the same
    adaptive target when scheduling queued follow-up compiles.
  - Preview result application no longer calls `displayIfNeeded` synchronously;
    AppKit coalesces the repaint in the normal run loop.
  - Altivec/vectorising text input was considered and rejected: Cocoa text
    input/layout is inside AppKit, and our per-keystroke code is already
    lightweight; the stalls were scheduler/contention and premature compile
    starts, not arithmetic throughput.
- **Tests**: added `tests/test_policy.c` (8 checks covering fast/slow document
  delays, typing bursts, custom delays and threshold boundary; engine child
  nice value).  Registered `src/aqx_policy.c` in `build.sh` and
  `tests/run_tests.sh`; also gave `tests/run_tests.sh` the same FreeType
  auto-detection as `build.sh`.  Plain `sh build.sh 10.1` and plain
  `sh tests/run_tests.sh` now both succeed on the VM; total **39** checks pass.
  Verified spawned `texpresso-xetex` processes report `NI=15` on the VM.

### Step 74 - Math/align* typing cadence and stale compile-result suppression

- **Root cause for math typing lag**: typing LaTeX math has short thinking
  pauses (>0.4 s) between symbols/commands.  The old typing-burst test reset
  after 0.4 s, so the next key used the 0.05 s idle delay, launched a warm
  compile, and the following symbol arrived while the compile/painter was
  busy; repeating pauses kept compiling back-to-back while live preview was
  on.  Plain prose had tighter key spacing and mostly avoided this.
- **Adaptive typing cadence**: `AQX_TYPING_SESSION_GAP_SECONDS` is now 2.0 s
  and the typing delay scales with the last edit gap
  (`aqx_typing_delay_for_gap`: `max(typing_delay, 1.5 * gap)`, capped at
  1.0 s).  Math typing with 0.4-0.6 s pauses therefore waits ~0.6-0.9 s
  before compiling instead of firing 0.05 s after a pause; fast prose keeps
  the configured typing delay, and isolated edits after >2 s still use the
  fast idle delay on fast documents.
- **Stale results suppressed**: `AQXCompileOutcome` records the job's
  `editSerial`; if the user kept typing while a compile was running,
  `compileFinished` skips swapping in the stale XDV/log/error list and
  queues the latest compile instead of flashing old previews under the
  keyboard.  SyncTeX state is invalidated on every finish as before.
- **Policy tests**: `tests/test_policy.c` extended to 12 checks (gap scaling,
  cap, fast-typing base delay, slow compile threshold, nice policy); total
  **42** checks pass on the VM.  Verified build and plain `run_tests.sh`.

### Step 75 - Fix \lim/Compiling hang and contain engine crashes with spawn cooldown

- **Root cause of `\lim` hanging on "Compiling..."**: `debounceFired:`
  deferred compilation unconditionally while the completion popup was open,
  re-arming a 50 ms timer forever.  Typing `\lim` opened the completion
  popup, the pending compile never started, and the status stayed on
  "Compiling..." with an idle worker.  Removed the popup deferral (the engine
  already runs at nice 15 / lowered thread precedence, so compiling while
  suggestions are visible is safe).  Verified typing `\lim` with the popup
  open now reaches `Preview ready (0.36 s)`.
- **Engine crash/hang containment**:
  - `myabort_()` and the sprotocol `mabort()` macro now call
    `aqx_engine_abort_trap()`; a compile session is wrapped in a
    `setjmp`/`longjmp` guard so a dead/disconnected engine returns a failed
    compile result instead of `abort()`ing the whole GUI.
  - Bare `abort()` calls in `sprotocol.c` / `engine_tex.c` now route through
    the trap; `SIGPIPE` is ignored and the cached session is abandoned
    without sending a destroy message to the broken socket
    (`cache_abandon()` kills tracked engine PIDs and drops the context).
  - Restart storm protection: after 2 consecutive engine failures, further
    compiles return "compile engine failed repeatedly; waiting before
    restart" for an 8 s cooldown instead of spawning a fresh engine per
    keystroke; success resets the failure streak.  SyncTeX fetch is also
    protected by the trap.
- **Tests**: added `tests/test_engine_crash.c` using a fake engine script
  that exits immediately; verifies the crash is trapped (no app abort),
  at most 2 engine spawns across 6 rapid compile attempts, and the cooldown
  message appears.  `tests/test_synctex.c` supplies a no-op trap stub so the
  minimal SyncTeX unit test still links.  All **50** checks pass on the VM.

### Step 76 - Fix blank white preview after adding `&` in `align*` (fit-width crop scroll preservation)

- **Reproduction**: on the Puma VM, using the PowerBook test content
  (three-line `align*`, with the last `\oint` row initially lacking `&`),
  adding `&` before `=2\pi` on the `\oint` row left the preview pane completely
  white while the status said `Preview ready (0.41 s)`.  Moving the cursor
  (SyncTeX) made the formulas reappear.
- **Root cause**: with Crop to Content + Fit Cropped Page to Width, the page
  content bbox includes the page-number footer, so the cropped page is taller
  than the viewport.  Adding `&` shrinks the align block's maximum width, so
  fit-width zoom increases and the scaled page becomes much taller.  The
  preview worker only top-aligned when `panY == 0`, but the previously applied
  top-aligned result stored a nonzero `panY = -(old_height - view_height)/2`.
  That old offset was reused under the new larger height, leaving the viewport
  over the blank gap between the formulas and footer.  The worker did render a
  bitmap (the page was simply blank there); SyncTeX `showPage:` then re-panned
  to the caret and content appeared.
- **Fix**:
  - Added `aqx_preserved_fit_pan_y(pan_y, old_limit, new_limit)` in
    `src/aqx_policy.c/h`: preserves the vertical scroll position as a fraction
    of the scrollable range when geometry changes, so top stays top-aligned,
    center stays centered, bottom stays at bottom, and unchanged geometry is an
    identity.
  - `AQXPreviewView` records `panYLimit` for the applied result and passes it
    to the worker (`sharedPanYLimit`); crop/fit-width rendering uses the
    helper instead of the old `panY == 0` special case.  All intentional pan
    resets (new page, view reset, zoom, crop/fit toggles, resize) clear
    `panYLimit` so page changes still default to top-aligned.
  - Added six policy checks for the scroll-preservation cases; total **56**
    checks pass on the VM.
  - Re-verified on VM with the same document: adding `&` now shows the updated
    formulas immediately (`Preview ready (0.46 s)`) without moving the cursor.
- **Test tooling**: fixed `tools/puma-sendkeys.c` shifted-digit symbol mapping
  (previously `&` sent the `6` keycode with Shift, producing `^`); `&` now
  posts the `7` key with Shift as on the US layout.
- **PowerBook deployment**: per request, deployed the fix with a small test
  document (`/tmp/aquatex-align-test.tex`, 236 bytes) instead of the big
  `exercices.tex`; it opens with the same three-line `align*` for testing
  adding `&` on the integral row.

### Step 77 - Align-aware SyncTeX marker (rows in align/gather and lines after display math)

- **Observed on PowerBook**: cursor on the text line after `\end{align*}`
  (line 9) still put the red SyncTeX gutter triangle over the align formulas;
  moving through align rows did not track the individual rendered rows.
- **Root causes**:
  - XeTeX + amsmath records every row of `align*`/`align`/`gather*`/
    `equation*` under the environment end line (`\end{align*}`), with distinct
    row y positions.  Cursor lines inside the environment therefore all mapped
    to the first/combined align record, and lines after the environment had no
    exact SyncTeX line (XeTeX attributes them to the following recorded line).
  - The existing exact-line lookup skipped every record whose tag/line matched
    the shipout record.  If the final text line collided with `\end{document}`
    (e.g., the line after align shifted to line 10), its content records were
    discarded and fallback picked the previous align record.
  - Existing forward lookup only compared exact lines and `synctex_find_target`
    preferred the previous candidate, so a missing line after display math
    resolved back to the align rows instead of forward to the next line.
- **Fix**:
  - Added `synctex_page_line_next()` (exact line on the visible page, otherwise
    the next recorded line) and `synctex_page_line_row_positions()` (distinct
    row-start y positions from records at the shared left x of a SyncTeX line).
  - Added `aqx_sync_forward_source()`: parses the current editor buffer for
    display-math environments (`align*`, `align`, `gather*`, `equation*`, ...)
    and top-level `\\` rows so each source row maps to the corresponding visual
    row; lines after an environment use the next recorded SyncTeX line.
  - `AQXMainWindowController` now passes the editor UTF-8 source to the
    source-aware lookup instead of calling the line-only forward search.
  - New lookups do not apply the broad shipout-line skip, so trailing content
    on the final source line is not dropped when it shares the shipout line.
- **Tests**: added `tests/test_sync_align.c` integration checks (rows 1-3 map
  to distinct increasing y positions; the trailing text line maps below the
  align block), plus `run_tests.sh` fixture.  Total **63** checks pass on the
  VM.  Verified in the GUI: cursor on lines 5/6/7 puts the marker on the
  corresponding align row, and cursor on the trailing text line points at the
  rendered text rather than the formulas.

### Step 78 - Embedded AquaTerm Terminal tab in the log panel; kill engine process groups on quit

- **Terminal tab**: the docked panel now has `Errors | Build Log | Terminal`.
  The Terminal tab embeds AquaTerm's native widget (`AQTTerminalView` +
  PTY-backed `AQTSession`, VT/screen core, `AQTTheme`, `AQTConfig`) rather than
  launching AquaTerm.app.  Single pane for now (no AquaTerm multi-tab UI; split
  panes left for follow-up).
  - Lazy spawn: no shell exists until the Terminal tab is first selected.
    The shell uses `$SHELL` (or `/bin/bash`), starts in the current
    document's directory (home for untitled buffers), and stays alive while
    switching tabs or hiding the panel.  Window close/app quit terminates the
    terminal (`terminateSilently` kills foreground/shell process groups and
    wakes the reader).
  - Selecting the Terminal tab focuses it; switching back to Errors/Build Log
    restores editor focus.  Log toolbar/menu still toggles the panel closed
    when open, regardless of active tab.
  - Separate embedded prefs/themes: `AQTConfig` adds a defaults prefix (maps
    `AQTThemeName` -> `AQXTerminalThemeName`, stored in AquaTeX's own
    defaults, independent of AquaTerm.app) and a configurable app-support
    directory (`~/Library/Application Support/AquaTeX/Terminal`, themes in
    `.../Themes`).  AquaTeX registers `AQXTerminal*` defaults
    (Light/Monaco 11, Monaco 5000-line scrollback, OSC52 enabled).
  - AquaTerm commit `5f8638c` adds `AQTConfig`, `AQTEmbeddedTerminal`, working
    directory support in `AQTSession`, embedded Puma dispatcher selection
    (uses AquaTeX's `AQXCompat` queue), and `AQT_EMBEDDED` guard for the
    duplicate main-thread category.  AquaTerm remains a separate repo; the
    pinned commit is fetched by `scripts/fetch-aquaterm.sh` into ignored
    `third_party/aquaterm/` (no submodule).
- **Quit while compiling**: engine children now call `setpgid(0, 0)` before
  exec; the parent notes process-group ids (`aqx_note_engine_group`) and
  `kill_tracked_engines()` sends SIGKILL to each tracked engine process group
  (plus individual tracked PIDs) before the compile worker is joined.  This
  kills all descendant `texpresso-xetex` processes so shutdown cannot hang
  waiting on a live incremental engine.
- **Verification on Puma VM**:
  - Build with embedded AquaTerm sources succeeded; **63** core tests still
    pass.
  - Before selecting Terminal, no shell process is spawned.  Selecting the tab
    launches `-tcsh` in the doc directory (`pwd` printed `/private/tmp` for
    `/tmp/pb-sync.tex`), accepts typed input/output, survives hiding the panel
    and reopening the tab with the same shell PID, and disappears on Cmd+Q
    (also verified with foreground `sleep 100`: no `sleep` or shell left).
  - Setting `AQXTerminalThemeName=Dark` gives a dark terminal and creates
    `~/Library/Application Support/AquaTeX/Terminal/Themes/README.txt`;
    deleting the key restores Light.
  - Quit during a synthetic slow compile (`Cmd+R` then `Cmd+Q`, clean doc)
    exits within 1 s with no leftover AquaTeX/`texpresso-xetex` processes.
    With an edited/dirty document, Cmd+Q still shows the Save / Don't Save /
    Cancel sheet first; clicking Don't Save during an active slow compile
    exits immediately and kills the engine processes.
  - AquaTerm after the `5f8638c` modifications: `tests/vt_test.c` passes
    (`ALL TESTS PASSED`) and the standalone AquaTerm 10.1 `build.sh 10.1`
    still builds `AquaTerm.app`.

### Step 79 - G3 iMac native compile/install and reusable Puma deploy script

- Added `scripts/deploy-ppc.sh`: from a modern Mac it packs the source
  (including fetched `third_party/aquaterm`), uploads source/toolchain/engine/
  texmf over one legacy 10.1 SSH connection, extracts under
  `~/Development/aqx` and `~/Development/AquaTeX`, builds natively with
  `build.sh 10.1`, packages with embedded engine/texmf, and installs
  `~/Applications/AquaTeX.app`.
- Verified on the G3 iMac (`nicolas@192.168.1.62`, Mac OS X 10.1 5G64,
  stock `cc` 2.95.2): native build succeeded (GCC 3.3.6 + FreeType toolchain
  staged from `aqx-toolchain-darwin10.1-ppc.tgz`, engine/texmf staged), the
  app packaged to 60,236 KiB with embedded resources, and installed at
  `/Users/nicolas/Applications/AquaTeX.app`.
- Added general build/deploy documentation in `docs/BUILD.md` covering modern
  Mac deployment, direct Puma-host builds, G3 notes, packaging, tests and
  FreeType/toolchain troubleshooting.
- Set the Finder app package metadata (`SetFile -a B -t APPL -c '????'`) in
  `build.sh`, `package-ppc-app.sh` and `deploy-ppc.sh`; on 10.1 a copied app
  bundle otherwise appears as a folder in Finder.  Also killed the interrupted
  G3 integration-test leftover (`test_compile_synctex`/`texpresso-xetex`) that
  was consuming CPU; first launch on the G3 spends a few minutes building the
  format cache as expected.

### Step 80 - Tiger 10.4 native build, deploy-script test, and close/quit save prompt

- **Tiger target in `build.sh`**: accepts `10.4`/`10.4u`/`tiger`.  On Tiger it
  compiles all C/ObjC/AquaTerm sources with system GCC 4.0.1 and
  `-isysroot /Developer/SDKs/MacOSX10.4u.sdk -mmacosx-version-min=10.4`;
  omits the Puma libc compat object; uses FreeType from the staged
  prefix or `/usr/X11R6` fallback (no MacPorts dependency); keeps
  `-DAQX_PUMA` only for the core C sources' engine trap/select path while
  compiling Objective-C and AquaTerm without Puma-only UI paths.
  - Tiger source compatibility: `AQXLowerCurrentThreadPriority` fallback,
    Puma dispatcher call guarded, AquaTerm embedded category already guarded,
    `NSMainMenu`/`NSAppleMenu` private names on Tiger, and `_layoutTabs`
    override kept Puma-only.
  - `scripts/package-ppc-app.sh` sets both `COPYFILE_DISABLE=1` and
    `COPY_EXTENDED_ATTRIBUTES_DISABLE=1`; Tiger tar otherwise emits
    `._AquaTeX.app` AppleDouble entries.  `scripts/deploy-ppc.sh` detects
    remote OS via `uname -r` (1.x -> 10.1, 8.x -> 10.4) and picks the target
    automatically.
- **Close/quit prompt crash fix**:
  - Added `windowShouldClose:` in `AQXMainWindowController`: dirty docs show
    the native Save / Cancel / Don't Save sheet (Cancel stays, Save writes and
    closes if no longer dirty, Don't Save clears dirty and closes).
  - Fixed `NSBeginAlertSheet` argument order in `AQXAppDelegate` (the
    callback selector belongs in the `didEndSelector` slot); on Tiger the old
    ordering crashed in `_NXDoLocalRunAlertSheet` when Cmd+Q/close reached
    `applicationShouldTerminate:`.
- **Verified on Tiger** (`nicolas@192.168.1.32`, 10.4.11, system GCC 4.0.1):
  `AQX_SSH_PASS=a AQX_REMOTE_SRC=~/Development/AquaTeX-tiger-deploy
  sh scripts/deploy-ppc.sh nicolas@192.168.1.32` built, packaged (58,924 KiB)
  and installed `~/Applications/AquaTeX.app`.  Preview/edit works; clicking
  the red close button on a modified document now shows the sheet, Cancel
  keeps it open, Don't Save closes/quit without a new crash log; Cmd+Q dirty
  sheet also works; first-run format cache rebuild completed (~1m35s) and
  subsequent preview was 0.10 s.  Puma VM rebuild + 63 tests still pass.

### Step 81 - Target-neutral deploy/package script names and documentation sweep

- Renamed `scripts/deploy-puma.sh` to `scripts/deploy-ppc.sh` and
  `scripts/package-puma-app.sh` to `scripts/package-ppc-app.sh` now that both
  Puma 10.1 and Tiger 10.4 builds are supported; scripts log to
  `/tmp/aquatex-build.log` and `/tmp/aquatex-package.log` instead of
  G3-specific names.
- Updated all references and swept documentation:
  - `README.md`: working Puma+Tiger status, updated limitations/backlog,
    build/deploy/package/test sections, tester notes and layout.
  - `AGENTS.md`: replaced the obsolete "documentation only / M0 in progress"
    handoff with the current implemented feature set, accurate build/deploy
    commands, remaining work and updated Puma/Tiger pitfalls.
  - `DESIGN.md`: marked as historical design context and updated G3
    developer-tools/native-build notes.
  - `docs/BUILD.md`: deploy-ppc/package-ppc names, tested G3/Tiger hosts, and
    Tiger cache/format/close-sheet notes.
  - `tools/README.md`: Puma/Tiger GUI helper scope and screen resolutions.
  - `vendor/texpresso/UPSTREAM.md`: headless frontend pieces now compiled,
    AquaTeX-specific engine/SyncTeX/process-group modifications; removed the
    stale "frontend not ported" statement.

### Step 82 - Preserve texmf timestamps across packaging to avoid format-cache rebuilds

- Symptom: after reinstalling a newly packaged Tiger app, a tiny untitled
  document showed `Compiling...` with `texpresso-xetex` at ~90% CPU for about
  95 s; screenshot showed this was `bootstrap_format` rebuilding
  `~/.cache/texpresso/format` (`texlive-xelatex.ini.deps` had been truncated
  to 0 bytes and `.fmt` was regenerated at 22,348,120 bytes).  Once done,
  `Preview ready (1.84 s)` appeared and editing worked.
- Cause: `package-ppc-app.sh` used `cp -R`/`cp` without preserving source
  mtimes when embedding `texmf`/the engine in the app bundle, and
  `deploy-ppc.sh`/`build-current.sh` used `cp -R` when installing the app.
  TeX Live's `.deps` validation compares every TeX file's mtime, so each
  reinstall made the cache stale and forced a one-minute format rebuild.
- Fix: use `cp -Rp`/`cp -p` in `scripts/package-ppc-app.sh`,
  `scripts/deploy-ppc.sh` and `scripts/build-current.sh` so stable texmf
  timestamps survive packaging/install and the format cache remains valid
  across rebuilds.
- Note: the first deploy after this change may still rebuild the cache once
  because the installed bundle's old mtimes change to the preserved source
  mtimes; subsequent deploys keep the same mtimes.

### Step 83 - Tiger panel border/divider visibility and parenthesis auto-pairing

- **Tiger-only panel border**: custom white `AQXTabPageView` pages had no visible
  frame under Tiger's `NSTopTabsBezelBorder`, leaving a gray-to-white seam.
  Added an `AQXPageBorderView` overlay (`#ifndef AQX_PUMA`) on each panel page
  (Errors/Build Log/Terminal) drawing a 1 px gray frame on top of contents
  without intercepting clicks; Puma keeps its previous native border look.
- **Divider repaint on Tiger**: the horizontal draggable `AQXPanelDividerView`
  above the panel tabs was exposed from zero height when the panel first
  opened but not repainted on Tiger, so only the pinstriped background showed
  and the 6 px divider's edge lines/grab marks were missing. `setFrame:` and
  `layoutViews` now explicitly `setNeedsDisplay:YES`; verified on Tiger that
  the toolbar divider and centered grab lines are visible again.
- **Parenthesis/square-bracket auto-pairing**: `AQXEditorTextView` now handles
  `(`/`[` like `{`: with no selection it inserts `()`/`[]` with the caret
  between them; with a selection it wraps the selection; typing the matching
  close character skips over the auto-inserted one; Backspace deletes an empty
  auto-paired `()`, `[]` or `{}` together. Verified in the Tiger test app:
  typing `(x)` produces `(x)` with no duplicate closing parenthesis.
- Verification: 63 core tests and Puma 10.1 build pass; Tiger 10.4 build
  succeeds (58,932 KiB app) and the changes were installed to
  `~/Applications/AquaTeX.app`.

### Step 84 - Skip auto-pairing for LaTeX delimiter commands

- `(` / `[` / `{` auto-pairing now checks the preceding command context
  (`isCommandDelimiterContextAtLocation:`) and skips auto-insertion for
  TeX's delimiter-sizing/escaped delimiters: `\left(`, `\right)`, `\middle`,
  `\big*`/`\Big*`/`\bigg*`/`\Bigg*` variants, and direct escapes `\(`, `\[`,
  `\{`.  Closing delimiters in that context also no longer consume an
  adjacent `)`/`]`/`}` as an auto-paired close.
- Ordinary command arguments such as `\frac{` still pair braces automatically;
  only sizing/escaped delimiter commands are excluded.
- Verified on Tiger with the test build: typing `\left(` then `x` then
  `\right)` produces exactly `\left(x\right)` with no stray auto-inserted
  parenthesis.  Puma 10.1 build + 63 tests pass; Tiger app rebuilt and
  installed to `~/Applications/AquaTeX.app`.

### Step 85 - True zero-delay live typing (fast G4/Tiger setting)

- **Problem**: setting both Idle delay and Typing delay to `0` in Settings
  still produced an effective 0.9 s+ pause because the adaptive cadence policy
  ignored the explicit zero: `aqx_typing_delay_for_gap()` scaled to
  `1.5 * last_key_gap` (up to 1 s) whenever typing, and the slow-compile rule
  (last compile >0.9 s) raised any lower delay to that typing target.
- **Fix**: `aqx_typing_delay_for_gap()` now treats `typing_seconds <= 0` as an
  explicit immediate/live mode and returns 0 without gap scaling;
  `aqx_effective_compile_delay()` consequently returns 0 for zero typing delay
  even after a slow compile.  Settings tooltips/hints document that setting
  both Idle and Typing delays to 0 enables live typing (immediate compile
  dispatch; edits arriving during a compile coalesce into one follow-up
  compile as soon as it finishes).  Default 0.05/0.35 adaptive behavior is
  unchanged for non-zero values.
- **Tests**: added four policy checks (zero delays remain immediate despite
  key cadence/slow compile, zero typing disables gap scaling, zero typing
  keeps configured idle delay for isolated edits).  Total **67** checks pass.
- **Tiger verification**: with user defaults
  `AQXIdleDebounceSeconds = 0` and `AQXTypingDebounceSeconds = 0`, a typed
  edit produced `Preview ready (0.14 s)` on the 1.5 GHz G4.  Tiger app rebuilt
  and installed to `~/Applications/AquaTeX.app` (preserving format cache).

### Step 86 - AquaTeX icon, .tex document type and Puma PowerBook deployment

- **Icon**: replaced the old iteration tree with the user-provided
  `assets/icon/AquaTeX.svg` (kept byte-for-byte, including its metadata) and
  generated `assets/icon/AquaTeX.icns` from transparent `sips` rasterizations
  at 16/32/48/128 px via Puma `tiffutil` + `tiff2icns` (legacy
  `is32/il32/ih32/it32` chunks plus 8-bit masks for Mac OS X 10.1/10.4).
  `scripts/build-icon.sh` regenerates the ICNS from the SVG on the modern
  host (transparent `sips` rasterization plus legacy RLE/mask and modern PNG
  ICNS chunks) and is invoked automatically by both `build.sh` and
  `scripts/deploy-ppc.sh`; `build.sh` copies the ICNS into
  `Contents/Resources/AquaTeX.icns` and `Info.plist` sets
  `CFBundleIconFile = AquaTeX`.  Using `sips` (not
  `qlmanage`, whose SVG thumbnail is opaque white) preserves the transparent
  background and removes the white square/undersized look in the Dock.
- **`.tex` document type**: `Info.plist` now declares `CFBundleDocumentTypes`
  for `.tex` with role Editor, `CFBundleTypeName` "LaTeX document", and an
  exported UTI `com.aquatex.tex-source` (`public.plain-text` / `public.text`,
  extension `tex`) for Tiger/UTI-aware LaunchServices.  The existing
  `application:openFile:` handler loads Finder/LaunchServices opens.  Verified
  on the Puma VM that once LaunchServices' cache is refreshed, `open file.tex`
  launches AquaTeX with the file loaded; Mac OS X 10.1 builds its
  `~/Library/Preferences/LSApplications` cache at login/logout, so a newly
  installed bundle needs a logout/login before Finder Open With reflects it.
  On the PowerBook, a copy in `/Applications` was additionally needed: copying
  the bundle there triggered LaunchServices' rescan (took ~3 minutes after the
  copy), after which `open /tmp/assoc-test.tex` launched
  `/Applications/AquaTeX.app` with the file loaded.
- **Deployment**: rebuilt and installed the Puma 10.1 app on the Titanium
  PowerBook G4 550 MHz at `192.168.1.103` via `scripts/deploy-ppc.sh`
  (`~/Applications/AquaTeX.app`).  First preview of a tiny document after a
  fresh session takes about 10 s on the 550 MHz G4 (cold TeXpresso session +
  format/font loading + aux-stabilizing pass); subsequent body edits reuse the
  warm session and measured 0.24 s on the same machine.

### Step 87 - SyncTeX fixes for lists and \[ ... \] display math

- **List items (`enumerate`/`itemize`/`description`)**: XeTeX attributes each
  item's trailing kern/glue at the *previous* row's right margin to the next
  `\item` source line, while the item's own text is on the next visual row.
  Exact-line selection in `synctex_page_line_position()` and
  `synctex_page_line_next()` previously picked the topmost record, so forward
  search from the 2nd/3rd item jumped back up to the previous row.  Both now
  anchor on the leftmost record for the line (ties broken by topmost), which
  keeps list items, itemize, description and ordinary lines on their actual
  rows.
- **`\[ ... \]` display equations**: `aqx_source_bracket_math_end()` detects
  bracket-delimited display math blocks (ignoring comments and `\\[..]`
  line-break options) and maps the opening `\[`, body lines and closing `\]`
  to the closing line's SyncTeX equation row instead of the paragraph baseline
  above the equation; this also fixes the second display block after a list.
- **Tests**: added `tests/test_sync_lists_math.c` covering enumerate, itemize,
  description and two `\[ ... \]` blocks after text and lists.  Full Puma suite
  now **75** checks, all passing.


### Step 88 - Initial GitHub release

- Prepared the first public GitHub release: bumped `CFBundleVersion` and
  `CFBundleShortVersionString` to `1.0`, updated README status wording, and
  packaged installable Puma 10.1 and Tiger 10.4 PowerPC app bundles as zip
  archives via `gh release create v1.0` (release title `AquaTeX`).
- Captured a Puma VM demo GIF (`docs/screenshots/aquatex-demo.gif`) showing
  live typing, build log, embedded terminal and SyncTeX page navigation.

### Step 89 - Preview scrollbars and zoom menu click behavior

- **Preview scrollbars**: `AQXPreviewView` now manages native `NSScroller`
  subviews for the preview viewport.  They appear only outside crop-to-content
  mode when the rendered page is larger than the visible viewport, with proper
  blue Aqua knobs (horizontally when zoomed wider than the pane, vertically
  when taller).  In crop mode and when fit/unzoomed they are removed from the
  view hierarchy completely rather than left as blank scroller slots.  The
  worker render viewport accounts for visible scroller width/height, and
  dragging/clicking scrollers updates `panX`/`panY` and re-renders.
- **Zoom toolbar menu**: `AQXToolbarButton` now opens popup menus on mouse-up
  so a normal click-and-release keeps the Zoom preset menu open; choosing
  200% shows both horizontal and vertical scrollbars on the Puma VM, while
  Fit/Crop shows none.
- **Puma verification**: rebuilt and deployed to the Puma VM; verified Fit
  page (no bars), 200% zoom (blue horizontal + vertical bars, pannable page),
  and Crop to content (no bars).

### Step 90 - Native TeX Live/CTAN package manager and Toolbox

- **Static native dependencies**: added `scripts/build-pkg-deps.sh` (pinned
  LibreSSL 4.4.1, zlib 1.3.1, xz/liblzma 5.6.4; cached tarballs under ignored
  `build/pkg-deps-cache/`, built on the target Puma/Tiger host into
  `~/Development/aqx/pkg-deps`).  Puma reuses the AquaTerm LibreSSL
  compatibility patch (copied as source under `tools/pkg/puma/` with license
  texts in `tools/pkg/licenses/`); the xz configure/libtool steps include the
  Puma old-zsh `+=`/`&` workarounds and disable pthread probing.  Both Puma
  and Tiger built all four static libraries; no binaries are committed.
- **Native HTTP/HTTPS**: `src/aqx_http.c` implements a compact non-blocking
  socket client with LibreSSL (hostname/SNI verification, bundled CA roots,
  redirects, Content-Length and chunked decoding, progress callback and
  plain-HTTP fallback).  Verified on Puma by fetching the real 2 MB
  `texlive.tlpdb.xz` and 666 KB CTAN caption JSON over HTTPS.
- **CA roots**: `assets/certs/cacert.pem` caches the Mozilla/curl bundle with
  `assets/certs/cacert.stamp`; `scripts/update-cacerts.sh` refreshes monthly
  (30-day default) or with `--force`, validates >=50 certificates and keeps
  the cached file if offline.  `scripts/package-ppc-app.sh` embeds it as
  `Contents/Resources/cacert.pem`; `scripts/deploy-ppc.sh` refreshes it on
  every deployment before packing source.
- **Catalog/index**: `src/aqx_tlpdb.c` parses the 17 MB tlpdb (8357 packages
  at test time) into compact metadata plus zlib-compressed 64 KiB runfile
  blocks (~2-3 MB RAM instead of ~12.6 MB uncompressed strings), merges
  CTAN caption JSON for searchable descriptions, ranks exact/prefix name
  matches first, and supports name/description/runfile search plus file
  owner lookup.  Catalog cache lives under
  `~/Library/Application Support/AquaTeX/cache/` and refreshes weekly.
- **User tree/inventory**: `src/aqx_pkg.c` handles xz decompression, safe
  tar.xz extraction (skips `tlpkg/`, doc/source unless requested), native
  `ls-R` regeneration and file removal with empty-directory pruning.
  `AQXPackagePanel` provides the native NSTabView **Packages** tab (search,
  docs/source checkbox, Install, Remove, Remove Orphans, Refresh, table), a
  plist inventory (`packages.plist`), dependency resolution (skipping
  bundled/installed packages), script/binary warnings, and orphan removal.
  Download/extract operations run on background threads; install/remove
  status and success messages appear in both the panel and main status bar.
- **Toolbox**: the toolbar Log button is now a **Toolbox** button with an
  orange toolbox/hammer-style icon (centered in the circle, same background
  color) and opens the Packages tab; Build Log remains available via its
  tab and Cmd+L.
- **Inline missing packages**: compile errors matching missing `.sty`/`.cls`
  trigger a native descending confirmation sheet showing provider package,
  dependencies, size and warnings; confirming grows the same sheet in place
  (buttons disabled below, native `NSProgressIndicator` changed to 20 px with
  vector movement enabled) and then recompiles automatically.  Sheet actions
  use custom confirmation/progress UI rather than chained alert sheets;
  `NSBeginAlertSheet` remains for simple info/error dialogs.
- **Format cache**: `src/aqx_cache.c` fingerprints engine + bundled `ls-R`
  stat + format-affecting package state, invalidates `.fmt`/`.deps` only on
  mismatch, and commits after compile.  Package install compares extracted
  runtime files against the format `.deps` basenames, so ordinary packages
  (geometry, booktabs, microtype, ...) do not force multi-minute rebuilds;
  format-affecting packages update `format-state` and trigger the existing
  elapsed-time rebuild progress UI.  Missing/empty format-state files hash
  identically to avoid spurious rebuilds on first inventory save.
- **User-tree integration**: `scripts/puma-kpsewhich` now emits user and
  bundled `ls-R` databases (user first); `aqx_compile.c` exports
  `AQX_USER_TEXMF` and adds a reload flag to discard the warm engine session
  after package changes; `aqx_xdv.c` searches the user tree before bundled
  texmf for fonts/maps.
- **Debugging**: optional `AQX_PKG_DEBUG=1` build flag (forwarded by
  `scripts/deploy-ppc.sh`) enables guarded `/tmp/aqx-pkg-debug.log`
  instrumentation; default builds compile it out.
- **UX fixes**: preview scrollbars now native and completely hidden in crop
  mode/fit (with blue knobs only when zoomed/overflowing); Zoom toolbar menu
  opens on mouse-up; search field bezel height tuned so Puma's 11pt text is
  vertically centered; custom sheet confirmation avoids clipped top content
  by sizing `frameRectForContentRect:`; progress-sheet crash caused by
  closing a sheet while its `setFrame:animate:YES` growth ran was fixed by
  detaching background workers only after the sheet growth animation starts.
- **Tests/verification**: added `tests/test_pkg_core.c` (37 checks: tlpdb
  parse/search/captions, xz/tar extraction and doc/source filtering, ls-R,
  pathset and format-cache fingerprints).  Puma full suite passes (75
  existing + 37 package core checks = 112); Tiger package-core test passes
  (37).  Puma app verified end-to-end: catalog fetch/refresh, search,
  install geometry/dependencies, remove, orphan removal, inline missing
  `booktabs.sty`/`microtype.sty` sheet workflow and automatic recompile.
  Tiger app rebuilt/deployed with the same tree; package-core test passed.
- **Deploy build visibility**: `scripts/build-pkg-deps.sh` now prints 20-second
  heartbeat lines while LibreSSL/xz compile (with completed compiler-step
  counts and a note that static LibreSSL typically takes 15-40 minutes on
  Puma/G3), so long G3/iMac builds no longer look hung; logs remain under
  `/tmp/aqx-pkgdeps-build/*.log` on the target.  Applied atomically while a
  G3 deploy was compiling, leaving its already-open script inode untouched.

- **Host-side pkg-deps artifact cache**: `scripts/build-pkg-deps.sh` now
  validates and reuses a host-cached tarball under ignored
  `build/pkg-deps-artifacts/<target>-libressl-...-zlib-...-xz-...-v1.tar.gz`.
  First use on an already-built target populates the cache from its
  `~/Development/aqx/pkg-deps`; when a fresh target lacks the marker the
  artifact is uploaded/extracted and verified (marker + libssl/libcrypto/
  libz/liblzma entries) instead of recompiling.  Puma and Tiger artifacts
  seeded (~1.7 MB each); verified restore on Puma after moving remote
  `pkg-deps` aside.  `--force` bypasses remote/artifact caches and rebuilds
  from sources.
- **G3 pre-1970 clock / static archive index**: the G3 iMac clock was set
  to 1958, so `libz.a` built with zlib's install path ended up with a stale
  symbol table (`ld: table of contents ... is out of date`, then `_compress2`
  fell through to the system dylib and triggered an illegal-reference error).
  `build.sh` now runs `/usr/bin/ranlib` on all four pkg-deps archives before
  linking, and `build-pkg-deps.sh` runs it after fresh builds and artifact
  restores; warnings in `AQXPackagePanel`/`AQXProgressSheet` were cleaned up
  (`rootIndex`, unused callback, guarded `setUsesVectorMovement:`).

- **Packages/Toolbox UI polish (Puma + Tiger)**:
  - The Packages table now sizes its document view to
    `max(viewportHeight, rowCount * rowHeight + 1)` and calls
    `reflectScrolledClipView:` after layout/load/search, so the native
    vertical scroller has a proportional small knob and scrolls all rows
    (previously the table was forced to viewport height and the knob filled
    the track).
  - Toolbox action buttons (`Install`, `Remove`, `Remove Orphans`, `Refresh`)
    use native small rounded bezels with 11 pt titles in a 20 px frame,
    sharing the vertical centre of the 22 px search/checkbox row; labels are
    centred and no longer clipped or overflowing vertically on Tiger.
  - Package search uses `NSSearchField` on Tiger (native capsule, magnifier,
    clear button and placeholder) and a framed native `NSTextField` (rounded
    bezel style, click-through placeholder hint) on Puma.  Puma 10.1's
    `NSView` has no `setHidden:`; the hint is toggled with
    `removeFromSuperview`/`addSubview` instead.  The panel reads the field
    editor text through `currentEditor` and uses a retained debounce timer
    (delegate callback) so live filtering works on both hosts.
  - Tiger's `Docs/source` checkbox title is nudged 1 px down via a
    Tiger-only `AQXSwitchCell` subclass (with the correct `NSRect`
    `drawTitle:withFrame:inView:` return type) so the label is optically
    centred with the checkbox.  The checkbox controls whether package
    installs also fetch/extract the optional `doc/` and `source/` archives;
    it is off by default for smaller/faster installs, and the confirmation
    sheet shows the size impact and skips/does not skip accordingly.
  - Tiger page-turn buttons no longer leave stale pre-layout pixels: after
    laying out the status bar, the whole bar and pager controls are marked
    dirty.  Both arrow buttons stay enabled (Tiger draws disabled image-only
    buttons invisibly); page changes still clamp in `setPageIndex:`.
  - The Tiger Packages tab now gets the same 1 px page border as the other
    tabs by re-showing `AQXPageBorderView` above the late-added package view;
    its click-through `hitTest:nil` preserves table/button interaction.
- **Sheet UX polish**:
  - Confirmation message text is attributed with bold lead-in labels
    (`Package:`, `Packages to install:`, `Download size:`, `Warning:`,
    `Missing file:`); the dependency line was renamed from "Dependencies to
    install" to "Packages to install".
  - Sheet buttons use a 3 px frame gap; the rounded bevel insets leave the
    same visible edge-to-edge spacing as Save / Don't Save in
    `NSAlertPanel` (verified in native Puma/Tiger screenshots).
  - Sheets are rebuilt on each open and the old sheet window is ordered out
    then autoreleased after its button action unwinds (avoiding deallocation
    while AppKit is still dispatching Cancel).  On Puma, closing a sheet
    during its slide-up animation left the last animation frame of its
    buttons painted over the main window; `close` now marks the host window
    dirty and repaints it after 0.05 s and 0.5 s.  Verified repeated
    cancel/reopen cycles on Puma and Tiger leave no ghost/overlay.
- **Verification/tests**: `tests/test_pkg_core.c` expanded to 45 checks,
  adding no-match/empty/case-insensitive search behavior, `docsize`/
  `srccontainersize` parsing for the docs/source option, and explicit checks
  that default extraction skips `doc/`/`source/`/`tlpkg/` while the
  docs/source path extracts doc and source.  Puma full suite passes (75
  existing + 45 package-core = 120 checks); host package-core passes 45.
  Puma and Tiger apps rebuilt/deployed and visually verified (search
  filtering, scrollbar knob, compact buttons, native search field, centered
  checkbox label, fixed pager arrows, formatted confirmation sheet, cancel
  cleanup).  The G3 host at 192.168.1.62 was brought back online; its root
  disk had filled with old `/tmp/aqx-pkgdeps-build` and build artifacts
  (removed 190+ MB safely), then the same tree built, packaged, installed
  and launched there (62952 KB app) so the cancel/reopen overlay path is
  deployed; live screen capture is unavailable over G3 SSH.

- **SyncTeX cross-page regression fix (page-2 preview stuck on page 1
  content)**: when the preview was already on page 2, moving the caret to
  page-1 source (for example line 21 inside `align*` in `demo.tex`) kept the
  preview on page 2.  The source-aware fallback called
  `synctex_page_line_next(current_page, path, line)`, whose next-record
  heuristic matched unrelated page-2 lines greater than the page-1 source
  line.  `aqx_sync_forward_source` now searches all pages through
  `aqx_sync_locate_line` / `aqx_sync_locate_env_row`: exact current-page
  match (continuation) first, then an exact match on another page, then the
  closest following recorded line across pages; align/gather row positions
  are likewise looked up on the page that actually owns the environment
  end line.  This preserves the earlier enumerate/list, bracket display
  math, align-row and page-2 mapping fixes.
- **Multi-page SyncTeX tests**: `tests/test_sync_align.c` and
  `tests/test_sync_lists_math.c` fixtures now include a second page and
  verify page-1 list/display/align lines from a page-2 preview, plus page-2
  mapping from a page-1 preview.  Puma full suite passes, including both
  integration tests.
- **G3 capture tool**: `tools/puma-capture.c` now decodes both 32-bpp XRGB
  and the G3's 16-bpp RGB555 framebuffer (tested at 1024x768 on Puma 10.1),
  so screenshots can be captured on G3 over SSH when the display is awake.

- **Sheet typography matched to the native save alert**: measured the
  native Puma `NSAlertPanel` ("Save changes before closing?") with
  `tools/fontprobe.m` and pixel captures: title is 13 pt bold (13 px of ink
  at 96 dpi), message is 11 pt, and the action buttons use the 13 pt system
  font (an untouched `NSButton` defaults to 12 pt).  `AQXProgressSheet` now
  uses 13 pt bold for the title, 13 pt system font for OK/Cancel, and
  96x24 px button frames with a 2 px frame gap.  Measured on the Puma VM
  at the border-to-border positions on the button center row, the native
  Cancel bezel is 83 px wide and Save sits 16 px from Don't Save; our sheet
  renders 83 px and 16 px, matching both (title ink 13 px vs 11 px before).
  `tools/fontprobe.m` is kept in the tree as the probe used to measure
  these values on the guest.
- **mathpazo / psnfss (TeX Live packaging, not an AquaTeX bug)**:
  installing `mathpazo` from the package table left `\usepackage{mathpazo}`
  failing until a compile retried and pulled in `psnfss` plus six
  dependencies.  Cause: TeX Live's `mathpazo` package metadata declares only
  `fpl` and `palatino` (the fonts), while `mathpazo.sty` itself is shipped
  by the fonts-only `psnfss` package (the only `tex/latex/psnfss/mathpazo.sty`
  in `texlive.tlpdb`), together with the `8r*`/`oml*`/`t1*` `.fd` files and
  `.map` files it needs.  AquaTeX's compile-time missing-file detection
  (`psnfss` + deps) is the correct fallback; the fix on the TeX Live side
  would be for `mathpazo` to depend on `psnfss`.
- **Toolbox toggle investigation**: the report of the Toolbox pane not
  opening could not be reproduced once a single AquaTeX instance was
  running.  Two concurrent instances left over from an earlier failed kill
  (Puma's `ps -o pid= -o command=` syntax silently produces no output, so a
  naive kill loop was a no-op) caused clicks and key events to land on the
  wrong window.  With one clean instance the toolbar Toolbox button at its
  real icon center and View > Show Packages (Cmd+Shift+K) both open the
  Packages pane reliably.  No code change was needed; temporary instrumentation
  was removed.  The residual intermittent "click didn't register" behaviour
  was traced to launching the bundle executable over SSH (see the ~30 s
  launch-delay entry below): events posted while AppKit is blocked in the
  rulebook lookup wait are applied late or dropped.  Launching through
  LaunchServices (`open -a`) removes the stall and the event loss.
- **~30 s launch delay when starting the executable from SSH (Puma only)**:
  launching `AquaTeX.app/Contents/MacOS/AquaTeX` directly over SSH left the
  app blocked for ~25-30 s before the window was usable.  This is not
  AquaTeX code: on 10.1 the first text layout invokes AppKit's `NSRulebook`
  glyph generator fallback, which calls `+[NSRulebook
  proxyForRulebookServer]` -> `_NSLookupPBServer` to find the
  `RulebookServer` object in the pasteboard server (`pbs`).  In an SSH
  session that lookup fails (`Lookup in pbs of server "RulebookServer"
  failed.` / `Can't connect to pbs object "RulebookServer"` on stderr) and
  AppKit retries six times with 5 s sleeps (~30 s total), then falls back to
  its internal glyph generator.  Verified with `sample` on the stalled
  process (`-[NSGlyphGenerator characterSetCoveredByFont:language:]` ->
  `-[NSCGSFont _usesNoRulebook]` -> `+[NSRulebook glyphGeneratorForEncoding:
  language:font:]` -> `proxyForRulebookServer` -> `_NSLookupPBServer` ->
  `+[NSThread sleepUntilDate:]`) and with a minimal Cocoa probe
  (`tools/fontprobe.m` run over SSH took 25 s with the same messages).
  Launching the same build through LaunchServices from the GUI session
  (`open -a ~/Applications/AquaTeX.app /tmp/demo.tex`) is instant: the app
  is already idle in its event loop 4 s after launch and logs nothing.
  Tiger does not have the NSRulebook/PBS lookup.  Consequence for test
  automation: launch via `open -a` (not by running the bundle executable
  over SSH), otherwise posted mouse/key events arrive while the app is
  blocked in the retry loop and are applied late or dropped, which was the
  source of the intermittent "click didn't register" behaviour during the
  sheet/Toolbox verification (not a UI bug).  Documented in
  `docs/BUILD.md` ("Running").

- **Package removal crash fixed (`mathpazo` then `psnfss`)**:
  removing a package could kill the app during post-removal UI cleanup,
  leaving the package files deleted and `ls-R` updated while
  `packages.plist` still listed the package.  Root cause:
  `-[AQXPackagePanel removePackageNames:verb:]` assigned an autoreleased
  `[NSString stringWithFormat:@"Removing %d package..."]` to `busyMessage`,
  but `progressUpdate:` and `removeTaskFinished:` both `release` that ivar.
  The over-release deallocated the string while it was still registered in
  the current autorelease pool; the next `NSPopAutoreleasePool` sent
  `release` to the freed object and crashed in `objc_msgSend`
  (SIGSEGV/SIGBUS).  Traced on the Puma VM with a temporary signal handler
  and gdb (receiver pointer landed in memory reused for string data);
  `MallocScribble`/`MallocCheckHeap` confirmed no unrelated heap corruption.
  Fixed by copying the formatted removal message
  (`[[NSString stringWithFormat:...] copy]`), matching the other
  `busyMessage` assignments.  Verified with seven consecutive package
  removals (including the original `psnfss`/`zapfding` cases) without a
  crash, then reinstalled all packages and confirmed `demo.tex` previews
  cleanly again.
- **Status orb yellow while package manager is busy**:
  `updateCompileIndicator` now shows the yellow orb while
  `[packagePanel isBusy]` (catalog loading, package download/install, and
  removal), taking precedence over preview compile/pending red and matching
  the existing TeX-error yellow; clean previews return to green.
  `AQXPackagePanel` calls a new optional delegate selector,
  `packagePanelBusyChanged:`, whenever `loadingCatalog` or `busyInstalling`
  changes (catalog start/finish, install start/finish, remove start/finish)
  so the orb updates even when the panel is not active.  Verified on the
  Puma VM with pixel-sampled captures: green when clean, yellow while
  loading the catalog, yellow while downloading/installing and while
  removing, and green again when the operation completes.  Puma full test
  suite passes and the Tiger 10.4 build was packaged and deployed from the
  same tree.
- **Preview text thickness setting**:
  added a "Text thickness" field to the Settings dialog (live-applied
  preview glyph outline stroke width; default `0`).  The original
  TeXpresso fork parameter was found in `src/dvi/dvi_prim.c` (`558d836`
  "`dvi_prim.c`: add option to change text thickness"), where
  `TEXT_THICKNESS` sets `fz_stroke_state.linewidth` for
  `fz_stroke_text` before filling the glyph outlines.  The vendored copy
  now exposes `dvi_set_text_thickness()` / `aqx_xdv_set_text_thickness()`;
  AquaTeX stores the preference in `AQXTextThickness` (0-2), overrides the
  environment variable live, and falls back to `TEXT_THICKNESS` when no
  saved default exists.  Changing the value calls
  `-[AQXPreviewView refreshRendering]` so the current page re-renders
  without recompiling.  Verified on the Puma VM: setting `0.5` visibly
  bolds the preview immediately, and Reset Defaults restores the baseline
  rendering.
- **Status field overflow handling**: added `aqx_fit_status_text()` for the
  single-line status bar.  Messages that exceed the available field width
  are trimmed at the end and suffixed with `...`, and the field is re-fitted
  into the new width whenever the status bar layout changes (window resize
  or pager-width changes).  The full message stays in `statusText` for
  comparisons, and the full status appears in the field tooltip when
  truncated (combined with the click-to-show-errors hint when TeX errors are
  present).  Verified on the Puma VM by narrowing the window around a long
  TeX error status: the text ends with `...` before the pager controls
  instead of overflowing, and reflows on resize.
- **Settings and file dialogs now use native sheets**:
  Settings is an `NSWindow` sheet presented with `NSApp beginSheet:` on the
  main window, with native `NSTextField` labels and `NSButton` controls.
  Save and Cancel use the same 13 pt system font, 96x24 frames and 2 px
  frame gap as the native save alert (matching the package sheet and
  `NSAlertPanel` measurements); Reset Defaults sits on the left.  Save is
  the default button cell (pulses as the Aqua default) but is no longer
  made first responder, so it has no keyboard focus ring.  Settings still
  apply live; Save commits and closes, Cancel/Escape restores the defaults
  snapshot and re-applies it.  Open and Save use native
  `NSOpenPanel`/`NSSavePanel` `beginSheetForDirectory:file:...` sheet APIs
  on the main window instead of the deprecated modal panel calls.  Verified
  on the Puma VM: Settings descends attached to the main window with the
  new buttons and no transparent sheet background; Cancel restores preview
  rendering, Save persists text thickness, Save As writes a new document
  through the native save sheet, Open presents the native open sheet, and
  both dismiss cleanly on Escape.
- **Blank-line SyncTeX jump fixed**: in a new document, a paragraph
  separated by two line breaks could make forward search jump to the
  bottom of the page.  The blank line had no exact SyncTeX record and the
  next-record heuristic selected the following `\end{document}` record
  (the shipout position at the page bottom).  `aqx_sync_forward_source`
  now handles blank/comment-only lines by using an exact record for that
  line when present (paragraph-end kern), otherwise scanning backward to
  the nearest previous nonblank line with an exact record, and only then
  falling back to the next-record lookup.  Added fixture coverage with two
  blank lines before `\end{document}` in `tests/test_sync_lists_math.c`;
  both blank lines resolve at the preceding paragraph's row, not the page
  bottom.  Full Puma suite passes.
- **Settings sheet alignment polish**: shifted the right-aligned labels
  from x=8 to x=18 (width 110) and the fields from x=126 to x=138 so no
  label crosses the Reset Defaults button's left boundary; lowered label
  frames 4 px so the 13 pt labels centre vertically with the 26 px combo
  boxes; narrowed the Font popup from 270 to 240 px; aligned hint text to
  x=18.  Verified on the Puma sheet screenshot.
- **Diagnostic instrumentation policy (keep, don't revert)**:
  added `src/AQXDebug.h` (`aqx_log()` guarded by `AQX_PKG_DEBUG`, plus an
  include guard) and instrumented `main.m` (sigvec SIGSEGV/SIGBUS/SIGABRT/
  SIGILL/SIGFPE handlers logging fault PC/registers and sleeping 180 s for
  gdb/sample), `AQXMainWindowController` (compile/text/status/sync/preview
  flow), `AQXPreviewView` + `aqx_xdv.c` (worker/XdV render stages),
  `AQXCompletionController` and preferences/package actions.  Production
  builds compile the logging to an empty function; `AQX_PKG_DEBUG=1` builds
  write `/tmp/aqx-debug.log` on the target.  This instrumentation is
  intentional and should be kept guarded for future crash investigation,
  not removed during cleanup.  Documented in `docs/BUILD.md` under
  "Debug builds and crash instrumentation".
- **Settings tabs + Maintenance package reset**:
  Settings is now a native `NSTabView` sheet with **Text Editing** and
  **Maintenance** tabs.  Text Editing contains the existing settings
  controls (reflowed with native labels/combos inside the tab page; Puma's
  `NSTabView` left-aligns tabs via the same `_layoutTabs` nudge used by
  `AQXErrorPanel`).  Maintenance shows the installed user-package count and
  a native **Reset Installed Packages...** button; a first click switches
  it to **Confirm Reset Packages** with a native Cancel button, and the
  confirmed action removes the user `texmf` tree, `packages.plist` and
  `format-state`, regenerates an empty `ls-R`, and reloads the inventory
  (refused while an install/remove sheet is active).  Verified on Puma:
  Text Editing renders and edits normally, Maintenance reports 13 packages,
  confirmation/cancel work, reset drops the count to 0 and empties the user
  tree/plist; the pre-test tree was restored afterward.
- **Toolbox toolbar button toggles the whole tool area**: `showPackages:`
  now closes the visible tool panel regardless of the active tab (Errors,
  Build Log, Terminal or Packages) instead of only closing when already on
  Packages; when hidden it still opens/switches to the Packages tab and
  activates it.  Verified on Puma from the Build Log, Terminal, Errors and
  Packages tabs.
