# AquaTeX Release Notes

## v1.1

Native LaTeX editor and live preview for **Mac OS X 10.1 Puma** and
**Mac OS X 10.4 Tiger** on PowerPC, powered by the TeXpresso backend.

![AquaTeX demo](https://raw.githubusercontent.com/tux-linux/AquaTeX/v1.1/docs/screenshots/aquatex-demo.gif)

### Downloads

- **Puma 10.1 (PowerPC):** `AquaTeX-Puma-10.1-PowerPC.zip`
- **Tiger 10.4 (PowerPC):** `AquaTeX-Tiger-10.4-PowerPC.zip`

Each archive contains `AquaTeX.app` with the TeXpresso backend
(`texpresso-xetex`) and staged TeX Live tree embedded.  Unzip and place
`AquaTeX.app` in `~/Applications` or `/Applications`.

### What's new since v1.0

#### Native TeX Live / CTAN package manager and Toolbox

- Toolbox toolbar button opens the native **Packages** tab backed by the
  weekly-cached `texlive.tlpdb` catalog.
- Search, dependency-aware install and remove, orphan cleanup, explicit
  package tracking, and inline missing `.sty`/`.cls` detection with a
  native confirmation/progress sheet that installs and recompiles.
- Downloads use a native LibreSSL HTTPS client with bundled CA roots; the
  user tree lives under `~/Library/Application Support/AquaTeX/texmf` and
  `packages.plist`.
- Clicking Toolbox closes the whole Tools/panel area from any tab
  (Errors, Build Log, Terminal or Packages).

#### Native sheet UI and Settings

- Settings is a native descending sheet with **Text Editing** and
  **Maintenance** tabs.  Maintenance shows the installed package count and
  offers **Reset Installed Packages...** (two-step confirm) to clear the
  user TeX tree, inventory and format state back to a clean default.
- Open and Save As use native `NSOpenPanel`/`NSSavePanel` sheet APIs.
- Settings, confirmation and progress sheets use native controls/button
  metrics matching the system save alert; Save is the pulsing default
  button without a focus ring.
- Preview **text thickness** setting restores the TeXpresso fork's
  `TEXT_THICKNESS` stroke-width hook with live re-rendering and Reset
  Defaults support.
- Long status-bar messages truncate with `...` and reflow on window
  resize, retaining the full status as a tooltip.

#### Fixes and polish

- Fixed intermittent crash on package removal (over-released
  `busyMessage` string crashed in `NSPopAutoreleasePool`).
- Status orb now shows yellow while the package manager is busy loading
  the catalog, downloading/installing or removing packages.
- Fixed SyncTeX forward search on blank lines/paragraph breaks jumping to
  the bottom of the page; preserved cross-page, list and display-math
  mapping fixes.
- Kept opt-in `AQX_PKG_DEBUG` diagnostic instrumentation (guarded, no-op
  in normal builds) for future crash investigation.

### Verification

Built and deployed from the same source tree to Puma 10.1 and Tiger 10.4
PowerPC; the Puma/Tiger core, package, SyncTeX and integration test suites
pass.

## v1.0

Initial public release: native AppKit LaTeX editor, live TeXpresso XeLaTeX
preview, SyncTeX forward/inverse search, embedded Terminal, error/build log
panel, completion, formatting and native AquaTeX application/document
bundles for Puma 10.1 and Tiger 10.4 PowerPC.
