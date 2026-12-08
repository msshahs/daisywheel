# Changelog

## [1.0.1] – big batches are safe on any Mac

- Fixed: compressing or converting many large photos at once could use so much memory that the whole Mac slowed to a
  halt, most of all on 8 GB Macs. Every job (wheel, Shelf, Services, Shortcuts, watch folders, folders) now waits for
  room in one shared memory budget sized to the Mac; big photos run one at a time on small Macs.
- Memory used by a finished batch goes back to macOS right away.
- New: a Stop button on the progress pill and "Stop Converting" in the menu bar menu. Files not started yet are left as
  they were.
- Dragging many files over the wheel or the Shelf now shows one stack with a count instead of every file's name.
- Fixed: No Metadata on HEIC photos always failed. It now removes the date and camera info too.
- Fixed: GIFs no longer offer No Location / No Metadata, which could never work (a GIF holds neither).
- Fixed: a folder Daisywheel may use but can't write to now saves to Downloads instead of showing a cryptic error.
- Quitting during a batch now stops it cleanly first, so no half-made copy is left behind.
- Better size estimate on the wheel: it is now much closer to the real size, shows the total for all the files you
  drag, and is left out when compressing wouldn't make the files smaller.
- After a batch, the result shows the sizes of all the files together, not just the first one.
- A late click on Stop no longer lands on the button that replaces it when the batch finishes.

## [1.0.0] – first public release

- A wheel of choices opens at the pointer while you drag a file (tap Shift); drop on a petal to convert.
- Converts photos, PDFs, audio, video, documents and spreadsheets. The copy lands next to the original, which is
  never changed.
- Tools: compress, fit under a size, remove location or metadata, merge, split and rotate PDFs.
- Editors with a live preview (resize, crop, redact, annotate, trim, PDF pages) and one-drop edits such as removing a
  background or copying text from a picture.
- Recipes: a saved chain of steps as one petal.
- Actions: zip and unzip, copy path, AirDrop, move, copy, rename, open in Terminal.
- Finder Quick Action, Services and Shortcuts actions.
- Paste As, the Shelf, folder drops and watch folders.
- No network access, no accounts, no analytics. Idle at 0 % CPU.
