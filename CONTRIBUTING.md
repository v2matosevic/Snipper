# Contributing to Snipper

Snipper is a small, deliberately-scoped menu-bar app. Issues and pull requests
are welcome — this file covers how to build it, how it's laid out, and what
kinds of changes fit.

## Build and run

```sh
git clone https://github.com/v2matosevic/Snipper.git
cd Snipper
./trust-cert.sh   # one-time, recommended — see "Signing" below
./build.sh
open Snipper.app
```

`build.sh` runs `swift build -c release`, assembles `Snipper.app`, generates the
icon from `icon/AppIcon.png`, and code-signs the bundle. There's no Xcode
project: Swift Package Manager plus Command Line Tools is the whole toolchain.

For a quick compile check while iterating, `swift build` alone is enough — but
the app has to run from the signed bundle to keep its Screen Recording grant.

### Signing (why it matters here)

`screencapture` needs macOS **Screen Recording** permission, and macOS ties that
grant to the app's code signature. Ad-hoc signatures change on every build, so
you'd re-grant permission after every rebuild. `trust-cert.sh` creates a
self-signed identity in its own throwaway keychain (your login keychain is
untouched) and `build.sh` signs with it, so the grant survives rebuilds. Run it
once, before your first build.

### Testing a change

After rebuilding, quit and reopen the app — a running process can't pick up new
code, and it can't see a freshly-granted permission either.

There's no test suite. The pure geometry and file-naming helpers
(`CaptureFile`, the coordinate conversions in `SelectionOverlay`) are the parts
worth covering if you want to add one; everything else is AppKit surface that's
faster to verify by hand.

## Project layout

| File | Role |
|------|------|
| `main.swift` | Entry point. Creates the `AppDelegate` and runs the app. |
| `AppDelegate.swift` | Menu-bar item, all three hotkeys, destination toggles, launch at login. |
| `HotKey.swift` | One system-wide hotkey via Carbon `RegisterEventHotKey`. Multiple instances coexist by checking the fired hotkey's id. |
| `ScreenshotService.swift` | Drives `screencapture -i` for both the ⇧⌥S snip and the ⇧⌥T text grab. |
| `RecordingService.swift` | Drives `screencapture -v -R` for ⇧⌥D; SIGINT stops and finalizes the movie. |
| `SelectionOverlay.swift` | The recording selector. macOS refuses `-v` with `-i`, so this stands in for the native crosshair. |
| `CaptureFile.swift` | Timestamped, collision-proof naming and the save-or-fail move, shared by snips and recordings. |
| `TextRecognizer.swift` | On-device OCR (Vision) and the PNG-first clipboard write, shared by every copy path. |
| `ThumbnailController.swift` | The bottom-right floating preview: fade in, hover to keep, drag out, click to edit. |
| `AnnotationEditor.swift` | Markup editor for stills. Annotations are vector shapes over the image, flattened only on export. |
| `TrimEditor.swift` | Post-recording player with QuickTime's native trim UI and lossless passthrough export. |
| `RetentionService.swift` | Moves Snipper's own captures older than the retention window to the Trash. |

## Conventions

A few things the codebase leans on. Matching them keeps diffs small:

- **Shell out to `screencapture` rather than reimplementing capture.** It gives
  us the system's own selection UI and permission model for free. Reach for
  ScreenCaptureKit only if the system tool genuinely can't do the job (that's
  why `SelectionOverlay` exists — macOS rejects `-v -i`).
- **Keep the permission footprint at Screen Recording.** Carbon hotkeys are used
  specifically because `CGEventTap` would require Accessibility too.
- **Never let a capture fail silently.** A save that doesn't land returns nil
  and logs; it must never report success with some other file's URL.
- **Comment the "why", not the "what".** Most comments here explain a
  constraint (an API that traps, an OS refusal, a coordinate-system flip) that
  the code alone can't show.
- **Copy captures as PNG first.** `writeObjects([NSImage])` declares
  uncompressed TIFF only, which is an order of magnitude larger than the PNG we
  already have. Use `Clipboard.copy(image:pngData:)`.

## What fits

Snipper's north star is the loop from *something on screen* to *something you
can paste* — into a chat, a bug report, an AI prompt, a terminal. Features that
shorten that loop fit well. Features that turn it into a general image editor
generally don't.

Good candidates, if you're looking for somewhere to start:

- A text tool in the markup editor (the most-missed annotation tool).
- Crop in the markup editor.
- A capture history strip — the last N snips, so a preview you let fade isn't gone.
- Auto-naming snips from the captured window's title.
- Elapsed time in the menu bar while recording.
- A real preferences window for rebinding the shortcuts (currently source-edit
  plus rebuild).

If you're planning something large, open an issue first so we can agree on the
shape before you write it.

## Pull requests

- One concern per PR; keep the diff readable.
- Update `CHANGELOG.md` under an `## [Unreleased]` heading.
- Update `README.md` if you changed behavior a user would notice.
- Say what you verified by hand — this project has no CI beyond a build.

## Releasing

Maintainer steps: bump `CFBundleVersion` and `CFBundleShortVersionString` in
`build.sh`, move the `[Unreleased]` changelog section under a version heading,
commit, then push a `v*` tag. The `Release` workflow builds on macOS, zips the
bundle, and publishes it to GitHub Releases.

Note those published builds are **ad-hoc signed** — the CI runner has no access
to the local signing identity — so they trip Gatekeeper on first launch. That's
expected, and the release notes tell users how to get past it.

## License

By contributing you agree your work is licensed under the [MIT License](LICENSE).
