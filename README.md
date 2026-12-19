# AquaTeX

A native LaTeX editor for **Mac OS X 10.1 Puma** and **Mac OS X 10.4 Tiger**
on PowerPC, with live preview through a TeXpresso backend.

**Status:** design and AI handoff repository only. No application source has
been written yet.

The project is **Puma-first**: every feature, dependency and UI choice must
work on Mac OS X 10.1 / PowerPC first. Tiger support is a compatibility target
using the same source tree, in the same spirit as sibling project
[AquaTerm](../AquaTerm).

## Planned features

- Native AppKit editor: tabs, line numbers, LaTeX syntax highlighting,
  find/replace, project file navigation, error list and status bar.
- TeXpresso integration over its documented stdin/stdout editor protocol:
  - virtual filesystem synchronization for unsaved buffers,
  - live page updates,
  - SyncTeX forward/backward navigation,
  - TeX log and error capture.
- Built-in native preview pane with an automatic editor/viewer split, rather
  than depending on SDL2 on Puma.
- LaTeX autocomplete and snippets:
  - commands, environments, packages, labels, references, citations,
  - project-defined macros/environments,
  - auto-indent and `\begin`/`\end` pairing.
- Formatting on Shift+Alt+F (`latexindent` when available, native fallback
  subset otherwise).
- A curated TeX Live 2026 *data tree* supporting all packages in
  `~/Development/latex-docs/sagetex-functions/_preamble.tex` and useful extra
  packages, without trying to build full TeX Live on Puma.

## Related repositories

- `~/Development/AquaTerm` — existing Tiger/Puma native terminal. Its
  `DEVELOPMENT.md` contains the Puma/Tiger compatibility, build, debugging and
  SSH workflow lessons this project should reuse.
- `vendor/texpresso` — vendored TeXpresso hard fork (base commit `213d3aa`
  on branch `tiger`; provenance in `vendor/texpresso/UPSTREAM.md`). The
  original working repo remains at `~/Development/texpresso` for history.
- `~/Development/latex-docs` — sample LaTeX documents and the target
  `sagetex-functions/_preamble.tex`.
- `vendor/texpresso/EDITOR-PROTOCOL.md` — authoritative editor protocol
  description.
- `vendor/texpresso/SERVER-PROTOCOL.md` — engine/server protocol.

## Documentation map

- **[DESIGN.md](DESIGN.md)** — feasibility analysis, architecture, protocol
  usage, viewer plan, TeX distribution plan, risks and milestone details.
- **[docs/PORTING-LOG.md](docs/PORTING-LOG.md)** — running M0 porting log:
  Puma environment, TeXpresso dialect probes, dependency versions and why,
  build commands/results and next steps.
- **[AGENTS.md](AGENTS.md)** — starting point for the next AI coding agent:
  current state, rules, ordered next tasks, acceptance gates and known
  pitfalls.

## Name

`AquaTeX` was chosen to match `AquaTerm` and the Aqua-era native Cocoa style.
The repository is local only; rename it before publishing if a name conflict
matters.
