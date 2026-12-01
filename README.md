<p align="center"><img src="Resources/AppIcon/AppIcon-1024.png" width="128" height="128" alt="Daisywheel icon"></p>

# Daisywheel

Drag a file, tap Shift, drop it on a petal. Daisywheel is a small file converter for macOS that opens as a wheel at
your pointer while you drag. The converted copy lands next to the original, which is never changed.

<p align="center"><img src="docs/screenshots/wheel.png" width="460" alt="The Daisywheel wheel with JPG, PNG, HEIC, AVIF, PDF, TIFF, GIF and BMP petals"></p>

**Download:** [daisywheel.pages.dev](https://daisywheel.pages.dev) ·
[Releases](https://github.com/msshahs/daisywheel/releases) ·
`brew install --cask msshahs/tap/daisywheel`

## Features

- **Convert** photos (JPG, PNG, HEIC, AVIF, WebP, TIFF, GIF, BMP, PDF), PDFs (to images, text or an editable Word
  document, with text recognition for scans), audio (M4A, ALAC, FLAC, WAV, AIFF, CAF), video (MP4, HEVC, MOV, GIF),
  documents (Word, RTF, HTML, Markdown, text, EPUB and PDF) and spreadsheets (XLSX, CSV, TSV). PowerPoint files
  convert to PDF. Only formats your Mac can actually write are shown.
- **Tools:** compress, fit under 1–25 MB, remove location or all metadata, merge, split and rotate PDFs.
- **Editors** with a live preview: resize, crop, rotate, redact faces and text, annotate, trim video or change its speed,
  trim audio, reorder or extract PDF pages. One-drop edits: remove a photo's background, copy text from a picture,
  mute a video, normalize loudness.
- **Recipes:** save a chain of steps (for example JPG, then 1600 px, then no location) as one petal.
- **Actions:** zip and unzip, copy path, AirDrop, move, copy, rename with tokens, open in Terminal.
- **Without dragging:** a Finder Quick Action, Services, and Shortcuts actions.
- **Paste As:** turn a copied picture, PDF or text into a file with a shortcut.
- **Shelf** for collecting files, folder drops, and optional **watch folders** (for example, screenshots to JPG).
- Keeps dates, Finder tags, colour profiles and photo metadata. Every result is checked against the original.

<p align="center">
  <img src="docs/screenshots/tools.png" width="300" alt="Tools on the wheel">
  <img src="docs/screenshots/shelf.png" width="300" alt="The Shelf with three files">
</p>

## Privacy

Daisywheel is sandboxed and has no network entitlement, so it can't connect to anything. There are no accounts,
analytics or crash reporters. `scripts/verify-privacy.sh` checks this on every build. See [PRIVACY.md](PRIVACY.md).

At rest it uses 0.00 % CPU and causes no wake-ups (measured with `scripts/energy-check.sh`).

## Requirements

macOS 26 or later on Apple silicon.

## Building

You need Xcode 27 (Swift 6.4). The project is a Swift package plus a few scripts; there is no Xcode project.

```sh
git clone https://github.com/msshahs/daisywheel.git
cd daisywheel
swift test                    # unit tests (synthetic files only)
scripts/make-app.sh           # builds build/Daisywheel.app with its Finder Quick Action
open build/Daisywheel.app
```

`make-app.sh` signs with the first Developer ID certificate in your Keychain, or ad-hoc if there is none
(`SIGN_ID=-` forces ad-hoc).

Other scripts:

| Script | What it does |
|---|---|
| `scripts/verify-privacy.sh` | Checks the signed app: sandbox, exact entitlements, no network code |
| `scripts/sandbox-selftest.sh` | Runs every conversion engine inside a real sandbox |
| `scripts/energy-check.sh 60` | Measures idle CPU and wake-ups for 60 seconds |
| `scripts/make-fixtures.sh` | Creates a folder of sample files to try by hand |
| `scripts/make-icon.sh` | Redraws the app icon |
| `scripts/release.sh` | Signed, notarized DMG (maintainers; needs a Developer ID) |

## Project layout

```
Sources/DaisywheelCore/   conversion engines, file output, wheel planning (no UI, unit-tested)
Sources/Daisywheel/       the menu bar app: drag detection, wheel, pill, shelf, settings
Sources/CWebP/            libwebp's encoder (BSD) for WebP output
QuickAction/              the Finder Quick Action extension
Tests/                    Swift Testing
```

## Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT. See [LICENSE](LICENSE). Third-party code and its licences are listed in [THIRD_PARTY.md](THIRD_PARTY.md).
