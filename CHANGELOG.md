# Changelog

All notable changes to Snipper are documented here. This project follows
[Semantic Versioning](https://semver.org) and the
[Keep a Changelog](https://keepachangelog.com) format.

## [1.5.0] - 2026-12-23

### Added
- History (⇧⌥H): every screenshot and recording from the last 30 days, grouped
  by day. Click one to edit it, drag it into another app, or copy it.
- Crop and Text tools in the markup editor.
- The menu bar shows how long a recording has been running.
- `snipper://capture`, `record`, `text` and `history` links, and a broadcast of
  the recording state, so WinHub's notch can drive Snipper.
- `./test.sh` checks the history, naming and exported pictures.

### Changed
- Save options are named for what they do, and Open Save Folder sits by History.

### Fixed
- Small snips opened an editor too narrow for its own toolbar.
- The editor's toolbar follows dark mode.
- A capture that fails for lack of Screen Recording access now says so.
- Closing the markup editor with drawings on the canvas asks before discarding
  them. The red close button used to drop them silently.

## [1.4.0] — 2026-07-30

### Added
- **⇧⌥T — copy text from a selection.** Drag over an error dialog, a stack
  trace, a log, and the recognized **text** lands on the clipboard. No file,
  no preview, no editor: it's the fastest path from something on screen to
  something you can paste into a prompt. On-device via Apple's Vision
  framework, same as the editor's Copy Text button — the menu bar reports the
  result for a moment, since there's nothing else to show.
- **Redo** in the markup editor (**⇧⌘Z**), next to Undo.
- The running version is shown at the top of the menu — nothing else in the
  UI said which build you had, which is the first thing a bug report needs.

### Fixed
- **Two captures in the same second no longer destroy the second one.** The
  save path built a filename from a second-resolution timestamp; on collision
  it deleted the new capture's temp file and returned the *existing* file as
  if the save had succeeded — so the snip was lost and the preview and editor
  opened the previous one. Captures now get a `(2)` suffix, and a failed save
  reports failure instead of someone else's file.
- **The clipboard no longer carries a huge uncompressed TIFF.** Snips were
  put on the pasteboard as `NSImage`, which declares TIFF *only* — ~24 MB for
  a Retina window grab whose PNG is 3 MB. Snipper now declares PNG first
  (reusing the bytes `screencapture` already wrote, so there's no re-encode)
  and keeps TIFF as a fallback. Pasting into browsers, chat inputs and design
  tools moves a fraction of the data.
- **Annotating no longer shifts a snip's colors.** The markup editor
  flattened through `deviceRGB`, so saving a Display P3 capture on a
  wide-gamut Mac pulled saturated colors toward sRGB — quietly changing the
  colors the screenshot was taken to document. Export now renders in the
  snip's own color space, and **Save** with nothing drawn no longer rewrites
  the file at all.
- **Esc in the markup editor no longer throws away your annotations.** It
  cancels the shape you're drawing; with finished work on the canvas it
  leaves the window alone (⌘W and the close button still close).
- **Auto-delete actually runs on a laptop.** The twice-daily sweep was a
  plain timer, which doesn't fire while the Mac is asleep and doesn't catch
  up afterwards — so on a machine that sleeps nightly it was effectively
  launch-only. It now also sweeps on wake.
- **Auto-delete moves files to the Trash** instead of deleting them outright.
  Same result, recoverable — it fires unattended on files you never chose to
  remove.
- Recording's window picker no longer runs a full window-list query on every
  mouse move; the list is snapshotted once when you press Space.
- A second **⇧⌥S** while the crosshair is already up no longer starts a
  competing capture.
- Capture filenames use a fixed locale, so a system set to a non-Gregorian
  calendar doesn't write years like `2569`.

## [1.3.0] — 2026-07-02

### Added
- **Screen recording** — press **⇧⌥D** and select like a screenshot: drag a
  region, or press **Space** and click a window (the desktop counts, so
  that's full screen); **Esc** cancels. The selection UI is Snipper's own
  overlay — macOS refuses `screencapture -v -i` ("video not valid with -i"),
  so interactive video selection has to be ours — and the chosen rect is
  recorded natively via `screencapture -v -R`, meaning no new permissions.
  Press **⇧⌥D** again (or the menu-bar item) to stop — the icon turns into a
  red stop button while recording. Saved next to the snips as
  `Recording <timestamp>.mov`, with the file's URL on the clipboard, and the
  corner preview (with a play badge) works as usual: drag it out, or click
  to edit. Recordings show mouse clicks, since demos and bug repros are the
  point.
- **System audio in recordings** (menu: **Record System Audio**, on by
  default) — captures what's playing (a browser video, a call, an app's
  sound) alongside the picture via `screencapture -A`. First use may show
  macOS's one-time audio-recording consent. DRM-protected players (Netflix
  and friends) black out their pixels for every screen recorder — that's OS
  enforcement, not a Snipper limitation.
- **Trim editor** for recordings — clicking a recording's preview opens a
  player with QuickTime's native trim UI. Confirming a trim re-exports the
  kept range losslessly (no re-encode) and overwrites the file in place;
  **Copy File** / **Copy Path** buttons match the markup editor's habits.
- **30-day auto-delete** — captures are meant to be temporary, so Snipper now
  sweeps `~/Pictures/Snipper` at launch and twice a day, deleting its own
  `Snip *.png` / `Recording *.mov` files older than 30 days. Files you put
  there yourself are never touched. Tune or disable without rebuilding:
  `defaults write com.version2.snipper retentionDays -int 90` (≤ 0 disables).

## [1.2.0] — 2026-06-12

### Added
- **Blur tool** in the markup editor — drag a rectangle to pixelate sensitive
  areas (tokens, emails, customer data) before sharing. Identical on screen and
  in the exported PNG.
- **Step badges** in the markup editor — click to drop numbered circles
  (1, 2, 3…); drag to fine-position. Undoing a badge renumbers the rest, since
  numbers derive from order.

- **Copy Text (OCR)** button in the editor — on-device Vision text recognition
  puts the snip's text (error dialogs, logs) on the clipboard.
- **Copy Path** button in the editor (file-backed snips) — copies the PNG's
  path for CLI/AI prompts.
- The corner preview is now a **drag source** — drag the snip out and drop it
  into a chat input, terminal, or Finder.

### Changed
- Clicking the corner preview now opens the **markup editor** instead of the
  default image viewer — the pencil button still works too. The file itself is
  one click away via **Open Save Folder**.

## [1.1.0] — 2026-06-03

### Added
- **Markup editor** for a fresh capture: hover the corner preview and click the
  pencil to annotate with **rectangles, ellipses, freehand strokes, and arrows**,
  with adjustable color and stroke width. **Undo** with ⌘Z; **Copy** (Return)
  puts the annotated image on the clipboard, or **Save** overwrites the saved
  PNG. Annotations are rendered at the snip's full pixel resolution, so a Retina
  capture stays sharp.

## [1.0.0] — 2026-06-03

First public release.

### Added
- Global **⇧⌥S** hotkey (Carbon `RegisterEventHotKey`, no Accessibility
  permission) to start a capture from any app.
- Native crosshair region selection via macOS `screencapture` — drag a region,
  or press **Space** to grab a whole window; **Esc** cancels.
- Captures are copied to the clipboard **and** saved to `~/Pictures/Snipper`,
  with a menu toggle for **Clipboard + Folder** / **Clipboard only** /
  **Folder only**.
- Floating bottom-right preview that fades in, auto-dismisses after ~5s, can be
  kept on hover, dismissed with ✕, and opens the capture on click.
- Silent capture (no shutter sound).
- Menu-bar–only app (no Dock icon): destination toggles, **Open Save Folder**,
  **Launch at Login**, **Quit**.
- App icon (a selection-bracket mark on a slate squircle), generated
  reproducibly from `icon/make-icon.swift`.
- One-time stable self-signed code-signing setup (`trust-cert.sh`) so the macOS
  Screen Recording grant persists across rebuilds; `build.sh` falls back to
  ad-hoc signing when it isn't set up.
- GitHub Actions workflow that builds on macOS and publishes a zipped build to
  Releases on a `v*` tag (manual runs upload an artifact).

[1.3.0]: https://github.com/v2matosevic/Snipper/releases/tag/v1.3.0
[1.2.0]: https://github.com/v2matosevic/Snipper/releases/tag/v1.2.0
[1.1.0]: https://github.com/v2matosevic/Snipper/releases/tag/v1.1.0
[1.0.0]: https://github.com/v2matosevic/Snipper/releases/tag/v1.0.0
