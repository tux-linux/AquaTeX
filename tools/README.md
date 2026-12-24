# Puma GUI test tools

Small standalone helpers used by the AquaTeX porting/verification workflow on
Mac OS X 10.1 Puma.  They do not link against AquaTeX; build them on the Puma
VM with:

```sh
sh scripts/build-puma-tools.sh
# -> build/puma-tools/{puma-capture,puma-sendkeys,puma-mouse,puma-drag,puma-move}
```

They rely on the logged-in WindowServer session, so run them from the VM's
GUI session or over SSH as the same user (same environment used for testing).

| Tool | Usage | Purpose |
|---|---|---|
| `puma-capture` | `puma-capture [out.ppm]` | Reads the active main display via `CGDisplayBaseAddress` and writes a binary PPM (default `/tmp/puma-screen.ppm`). Screen resolution is queried dynamically (VM 1920x1200, PB 1152x768, G3 1024x768, Tiger 1280x800 tested) and both 32-bpp and 16-bpp RGB555 G3 framebuffers are decoded. |
| `puma-sendkeys` | `puma-sendkeys <pid> [-a] '<text>'` | Brings `<pid>` front and posts US-keyboard events with `CGPostKeyboardEvent`. Supports modifier chords (`{cmd+shift+e}`), navigation keys (`{enter}`, `{esc}`, `{tab}`, arrows), and `-a` to append Return. Used for shortcuts, settings editing, and status-click tests. |
| `puma-mouse` | `puma-mouse <pid> x y 1` then `... 0` | Brings `<pid>` front and posts mouse down/up at screen coordinates. Used for toolbar buttons, native tabs, scrollbar/pager controls, and status-message clicks. |
| `puma-drag` | `puma-drag <pid> x1 y1 x2 y2` | Presses at `(x1,y1)`, moves in 20 steps, releases at `(x2,y2)`. Used to drag the editor/preview splitter, the panel divider and window corners. |
| `puma-move` | `puma-move <pid> x y` | Warps the cursor and posts a mouse event so AppKit refreshes cursor rects. Used to verify the native resize cursors over both splitters. |

Typical capture/convert flow on the host:

```sh
# on VM
/tmp/puma-capture >/dev/null && cp /tmp/puma-screen.ppm /tmp/shot.ppm
# on host
scp ...:/tmp/shot.ppm /tmp/shot.ppm
sips -s format png /tmp/shot.ppm --out /tmp/shot.png
```

When launching AquaTeX for GUI tests from an SSH session, start it through
LaunchServices (`open -a ~/Applications/AquaTeX.app /tmp/demo.tex`) rather
than running `AquaTeX.app/Contents/MacOS/AquaTeX` directly.  A direct launch
from SSH blocks ~30 s on Puma in AppKit's NSRulebook/`pbs` RulebookServer
lookup retry loop before the window becomes responsive, so events posted in
that window are delayed or dropped.  See `docs/BUILD.md` (Running) and the
"~30 s launch delay" entry in `docs/PORTING-LOG.md`.

## Other diagnostic helpers in `tools/`

- `compile-test.c`, `compile-vary-test.c`, `sync-test.c` — headless engine and
  SyncTeX probes (used to verify warm edits and SyncTeX page first-line fixes).
- `xdv-render.c`, `cgpdf-render.c` — standalone rasterization probes.
- `editor-c-test.c` — formatter/log-parser unit test driver.
- `protocol-smoke.c` — engine protocol smoke test.
- `fontprobe.m` — prints the fonts/frames AppKit gives buttons and fields
  (plus a live `NSSavePanel`) on the guest; used to match `AQXProgressSheet`
  to the native save alert (`cc -o /tmp/fontprobe tools/fontprobe.m
  -framework Cocoa`).

One-off diagnostic probes used during porting sessions (bounding-box and
SyncTeX line-mapping checks, cursor image inspection) were built in `/tmp` on
the test hosts; their conclusions are recorded in `docs/PORTING-LOG.md`
(Steps 60-80).  See `docs/BUILD.md` for current Puma/Tiger build/deploy steps.
