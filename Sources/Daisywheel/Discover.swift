import AppKit
import DaisywheelCore
import SwiftUI

/// Settings › Discover: one card per feature people won't find on their own, each with a small looping
/// demo built from the real wheel and pill, one line, and a "Try it" button. Same clock rules as the tour: only the card
/// under the pointer (else the first) plays, and only while the Settings window is visible and frontmost; the others
/// show a still. Reduce Motion: the key-frame storyboard. The tour stays as it is.
enum DiscoverFeature: String, CaseIterable, Identifiable {
  case removeBackground, copyText, trimVideo, recipes, clipboardDrop, pasteAs, watch, folders, shelf, finder, fitUnder, pdfWord, pdfTools, zip, tab, rename
  var id: String { rawValue }

  var title: String {
    switch self {
    case .removeBackground: "Remove background"
    case .copyText: "Copy text from a picture"
    case .trimVideo: "Trim a video"
    case .recipes: "Recipes"
    case .clipboardDrop: "⌥-drop to the clipboard"
    case .pasteAs: "Paste As"
    case .watch: "Watch folders"
    case .folders: "Whole folders"
    case .shelf: "The Shelf"
    case .finder: "Finder and Services"
    case .fitUnder: "Fit under a size"
    case .pdfWord: "PDF ↔ Word"
    case .pdfTools: "Merge, split, compress PDFs"
    case .zip: "Zip and unzip"
    case .tab: "Tab for more wheels"
    case .rename: "Rename with tokens"
    }
  }

  func line(paste: String) -> String {
    switch self {
    case .removeBackground: "Tools › Remove BG cuts out the person, pet or thing in front: a transparent PNG, made on this Mac."
    case .copyText: "Tools › Copy Text reads a screenshot, a photo of a sign or a scan, and puts the words on the clipboard."
    case .trimVideo: "Tools › Trim opens a small editor: drag the two handles, Save. No re-encoding, so it's instant and lossless."
    case .recipes: "Save steps like JPG → 1600 px → no location as one petal on Tools › More…, then do all three in one drop."
    case .clipboardDrop: "Hold ⌥ as you drop: the result goes to the clipboard, ready to paste into a chat or an email."
    case .pasteAs: "Copied a screenshot? Press \(paste) and paste it as JPG, PNG, PDF or text read from the picture."
    case .watch: "New screenshots or HEIC photos in a folder turn into JPGs on their own, right beside them."
    case .folders: "Drop a folder: everything inside is converted into a copy of the folder, subfolders and all."
    case .shelf: "Keep files handy in a floating tray, then drag them out or convert them all at once."
    case .finder: "No drag needed: right-click a file › Quick Actions › Daisywheel, or use the Services menu."
    case .fitUnder: "Tools › Under 5 MB makes a copy that fits an email or a form's upload limit."
    case .pdfWord: "Turn a PDF, even a scan, into an editable Word file, and Word files back into PDFs."
    case .pdfTools: "Join PDFs into one, split one into pages, or make a big one small enough to send."
    case .zip: "Actions › Zip packs the files you drag; drop a zip to unpack it."
    case .tab: "With the wheel open, press Tab or scroll to flip to Tools and Actions."
    case .rename: "Actions › Rename asks for a name; tokens add the size, date or a number."
    }
  }

  var tryLabel: String {
    switch self {
    case .pasteAs: "Paste As…"
    case .watch: "Add a Watch Folder"
    case .shelf: "Show the Shelf"
    case .finder: "Set Up Shortcuts"
    case .folders: "Show a Practice Folder"
    case .pdfWord, .pdfTools: "PDF Settings"
    case .trimVideo: "See the Tools"
    case .recipes: "Edit Recipes"
    default: "Show a Practice Photo"
    }
  }

  /// Loop length and the storyboard's key frames (Reduce Motion / still).
  var clock: (duration: Double, keyframes: [Double]) {
    switch self {
    case .pasteAs: (6.6, [1.2, 2.4, 4.0])
    case .watch: (6.4, [1.4, 2.8, 4.2])
    case .shelf: (2.6, [1.0, 2.2])
    case .finder: (2.4, [0.5, 1.4, 2.0])
    case .tab: (7.2, [1.0, 3.2, 5.4, 6.3])
    default: (7.4, [1.4, 3.3, 4.1, 5.4])
    }
  }

  var spoken: String {
    switch self {
    case .removeBackground: "Animation: a photo is dropped on Tools › Remove BG and a copy with a transparent background is saved."
    case .copyText: "Animation: a screenshot is dropped on Tools › Copy Text and its words are copied to the clipboard."
    case .trimVideo: "Animation: a video is dropped on Tools › Trim, and a shorter copy is saved without re-encoding."
    case .recipes: "Animation: a photo is dropped on the Web JPG recipe behind Tools › More, and one resized JPG without location is saved."
    case .clipboardDrop: "Animation: a photo is dropped on JPG while Option is held, and a pill says it was copied to the clipboard."
    case .pasteAs: "Animation: the Paste As shortcut opens a small menu, JPG is picked, and the clipboard now holds a JPG."
    case .watch: "Animation: a screenshot appears on the Desktop and a JPG copy appears beside it on its own."
    case .folders: "Animation: a Photos folder is dropped on JPG and a converted copy of the folder appears."
    case .shelf: "Animation: a photo is dropped on the Shelf petal and lands on the floating shelf."
    case .finder: "Animation: right-click › Quick Actions › Daisywheel opens the wheel, and the arrow keys pick a format."
    case .fitUnder: "Animation: a 25.8 megabyte photo is dropped on Tools › Under 5 MB and the copy fits."
    case .pdfWord: "Animation: a scanned PDF is dropped on Word and an editable document is saved."
    case .pdfTools: "Animation: two PDFs are dropped on Tools › Merge and one PDF is saved."
    case .zip: "Animation: three files are dropped on Actions › Zip and Archive.zip is saved."
    case .tab: "Animation: with the wheel open, Tab flips from Convert to Tools to Actions; a two-finger scroll flips too."
    case .rename: "Animation: three photos are dropped on Actions › More › Rename, a date token is added, and they are renamed."
    }
  }

  /// What the generic drag story needs; nil for the scenes that are drawn on their own.
  @MainActor var story: DropStory? {
    let green = Color(hex: 0x2F9E58), red = Color(hex: 0xD93A3A), blue = Color(hex: 0x2F74E8)
    let photos: [(String, String, Color)] = [("beach.heic", "photo", green), ("dinner.heic", "photo", green), ("sunset.heic", "photo", green)]
    switch self {
    case .removeBackground:
      return DropStory(id: "d-bg", files: [("dog.heic", "photo", green), ("notes.txt", "doc.text", .gray)],
                       wheel: { .demo(kinds: [.image], own: [.heic], name: "dog.heic", bytes: 3_100_000) }, page: 1,
                       pick: { $0 == .tool(.removeBackground) },
                       pill: Pill(phase: .done, title: "Saved dog (no background).png", lines: ["Background removed: transparent around the subject"], canUndo: true, canShow: true),
                       newRow: ("dog (no background).png", "photo.on.rectangle", green))
    case .copyText:
      return DropStory(id: "d-text", files: [("Screenshot.png", "photo.on.rectangle", blue), ("notes.txt", "doc.text", .gray)],
                       wheel: { .demo(kinds: [.image], own: [.png], name: "Screenshot.png", bytes: 1_400_000) }, page: 1,
                       pick: { $0 == .tool(.copyText) },
                       pill: Pill(phase: .done, title: "Copied the text", lines: ["86 words on the clipboard: paste with ⌘V"]))
    case .trimVideo:
      return DropStory(id: "d-trim", files: [("clip.mov", "film", .purple), ("notes.txt", "doc.text", .gray)],
                       wheel: { .demo(kinds: [.video], own: [.mov], name: "clip.mov", caps: .all, bytes: 48_000_000) }, page: 1,
                       pick: { $0 == .tool(.trim) },
                       pill: Pill(phase: .done, title: "Saved clip (edited).mov", lines: ["32.0 s → 8.5 s", "Copied without re-encoding (no quality loss)"], canUndo: true, canShow: true),
                       newRow: ("clip (edited).mov", "film", .purple))
    case .recipes:
      return DropStory(id: "d-recipe", files: [("trip.heic", "photo", green), ("notes.txt", "doc.text", .gray)],
                       wheel: { .demo(kinds: [.image], own: [.heic], name: "trip.heic", bytes: 4_200_000, recipes: [.webJPG]) }, page: 1,
                       pick: { $0 == .recipe(.webJPG) },
                       pill: Pill(phase: .done, title: "Saved trip (Web JPG).jpg", lines: ["JPG · 1600 px · No Location", "4032 × 3024 → 1600 × 1200"], canUndo: true, canShow: true),
                       newRow: ("trip (Web JPG).jpg", "photo", green))
    case .clipboardDrop:
      return DropStory(id: "d-clip", files: [("photo.heic", "photo", green), ("notes.txt", "doc.text", .gray)], wheel: { .demo() },
                       pick: { $0 == .convert(.jpg) }, holdKey: "⌥",
                       pill: Pill(phase: .done, title: "Copied photo.jpg", lines: ["On the clipboard: paste it anywhere with ⌘V"]))
    case .folders:
      return DropStory(id: "d-folder", files: [("Photos", "folder.fill", blue), ("notes.txt", "doc.text", .gray)], wheel: DiscoverFeature.folderWheel,
                       pick: { $0 == .convert(.jpg) },
                       pill: Pill(phase: .done, title: "Saved Photos (converted)", lines: ["128 of 131 files saved in a folder", "3 skipped (JPG doesn't apply to them)"],
                                  canUndo: true, canShow: true),
                       newRow: ("Photos (converted)", "folder.fill", blue))
    case .fitUnder:
      return DropStory(id: "d-fit", files: [("big.jpg", "photo", green), ("notes.txt", "doc.text", .gray)],
                       wheel: { .demo(kinds: [.image], own: [.jpg], name: "big.jpg", bytes: 25_800_000) }, page: 1,
                       pick: { $0 == .tool(.fit5) },
                       pill: Pill(phase: .done, title: "Saved big (compressed).jpg", lines: ["25.8 MB → 4.9 MB: fits under 5 MB"], canUndo: true, canShow: true),
                       newRow: ("big (compressed).jpg", "photo", green))
    case .pdfWord:
      return DropStory(id: "d-word", files: [("scan.pdf", "doc.richtext", red), ("notes.txt", "doc.text", .gray)],
                       wheel: { .demo(kinds: [.pdf], own: [.pdf], name: "scan.pdf", caps: .all, bytes: 1_900_000) },
                       pick: { $0 == .convert(.docx) },
                       pill: Pill(phase: .done, title: "Saved scan.docx", lines: ["Text read from the scan on this Mac, ready to edit"], canUndo: true, canShow: true),
                       newRow: ("scan.docx", "doc.text.fill", blue))
    case .pdfTools:
      return DropStory(id: "d-pdf", files: [("report.pdf", "doc.richtext", red), ("slides.pdf", "doc.richtext", red)], count: 2,
                       wheel: { .demo(kinds: [.pdf, .pdf], own: [.pdf, .pdf], name: nil, caps: .all, bytes: 34_000_000) }, page: 1,
                       pick: { $0 == .tool(.merge) },
                       pill: Pill(phase: .done, title: "Saved report (merged).pdf", lines: ["2 PDFs → one, 14 pages"], canUndo: true, canShow: true),
                       newRow: ("report (merged).pdf", "doc.richtext", red))
    case .zip:
      return DropStory(id: "d-zip", files: photos, count: 3,
                       wheel: { .demo(kinds: [.image, .image, .image], own: [.heic, .heic, .heic], name: nil, bytes: 9_400_000) }, page: 2,
                       pick: { $0 == .action(.zip) },
                       pill: Pill(phase: .done, title: "Saved Archive.zip", lines: ["3 files, 9.4 MB, in one zip"], canUndo: true, canShow: true),
                       newRow: ("Archive.zip", "doc.zipper", .gray))
    case .rename:
      return DropStory(id: "d-rename", files: photos, count: 3,
                       wheel: { .demo(kinds: [.image, .image, .image], own: [.heic, .heic, .heic], name: nil, bytes: 9_400_000) }, page: 2,
                       pick: { $0 == .action(.rename) },
                       pill: Pill(phase: .done, title: "Renamed 3 files", lines: ["beach.heic → 2026-11-29 beach.heic"], canUndo: true, canShow: true),
                       renameCard: true)
    default: return nil
    }
  }

  @MainActor static func folderWheel() -> WheelModel {
    var scan = FolderWalk.Scan()
    scan.kinds = [.image: 128, .other: 3]
    let m = WheelModel()
    m.pages = FolderWalk.pages(scan: scan, caps: Capabilities(outputs: [.jpg, .png, .heic, .pdf, .avif, .tiff, .webp]))
    m.mode = .wheel; m.open = true
    m.fileCount = 1; m.fileName = "Photos"; m.kind = .folder; m.folderScan = scan
    return m
  }
}

/// One card's animation, a pure function of time (so it can be exported as a loop).
struct DiscoverScene: View {
  let feature: DiscoverFeature
  let t: Double
  var body: some View {
    switch feature {
    case .pasteAs: PasteAsScene(t: t)
    case .watch: WatchScene(t: t)
    case .shelf: ShelfScene(t: t)
    case .finder: ShelfScene(t: 2.6 + t)
    case .tab: ModesScene(t: t)
    default: if let s = feature.story { DropStoryScene(story: s, t: t) }
    }
  }
}

// MARK: - The drag story: file → ⇧ → wheel (Tab to its page) → petal → pill

struct DropStory {
  var id: String
  var files: [(String, String, Color)]
  var count = 1
  var wheel: @MainActor () -> WheelModel
  var page = 0
  var pick: (WheelItem) -> Bool
  var holdKey: String?
  var pill: Pill
  var newRow: (String, String, Color)?
  var renameCard = false
}

struct DropStoryScene: View {
  let story: DropStory
  let t: Double

  var body: some View {
    let s = story
    let file = CGPoint(x: 140, y: 112), c = CGPoint(x: 430, y: 168), scale = 0.62
    // The wheel: page by page with Tab, then (if the petal is under More) its overflow ring.
    // Look the model up without writing to it: a second write per frame (page 0, then the story's page) re-rendered forever.
    let built = WheelModel.demoWheels[s.id] ?? { let m = s.wheel(); WheelModel.demoWheels[s.id] = m; return m }()
    let pageNow = t < 2.9 ? 0 : t < 3.2 ? min(1, s.page) : s.page
    let items = built.pages.indices.contains(s.page) ? built.pages[s.page].items : []
    let overflowItems = built.pages.indices.contains(s.page) ? built.pages[s.page].overflow : []
    let direct = items.firstIndex(where: s.pick)
    let viaMore = direct == nil ? overflowItems.firstIndex(where: s.pick) : nil
    let moreIndex = items.firstIndex(of: .more)
    let inOverflow = viaMore != nil && t >= 3.75
    let target = inOverflow ? viaMore : (viaMore != nil ? moreIndex : direct)
    let slots = inOverflow ? max(overflowItems.count, 1) : max(items.count, 1)
    let g = WheelGeometry(count: slots, inner: WheelFace.inner, outer: WheelFace.outer)
    let p = target.map { g.labelCentre(of: $0) } ?? .zero
    let petal = CGPoint(x: c.x + p.x * scale, y: c.y - p.y * scale)
    let reach = viaMore != nil && !inOverflow ? (3.3, 3.7) : (3.75, 4.1)
    let cursor: CGPoint = t < 0.9 ? mix(CGPoint(x: 560, y: 300), file, smooth(ramp(t, 0, 0.9)))
      : t < 1.9 ? mix(file, c, smooth(ramp(t, 1.0, 1.9)))
      : t < reach.0 ? c : mix(c, petal, smooth(ramp(t, reach.0, reach.1)))
    let dragging = t >= 1.0 && t < 4.3
    let hot = (t >= reach.1 - 0.05 && t < 4.4) ? target : nil
    let model = WheelModel.demo(s.id, page: pageNow, highlighted: hot) { s.wheel() }
    if model.overflow != inOverflow { model.overflow = inOverflow }
    let pillAt = s.renameCard ? 5.4 : 4.3
    let newIn = ramp(t, pillAt + 0.5, pillAt + 0.9)

    return ZStack(alignment: .topLeading) {
      MiniFinder(title: "Desktop", files: s.files + (s.newRow != nil && t >= pillAt + 0.5 ? [s.newRow!] : []),
                 selected: t >= 0.9 && t < 4.3 ? Set(0..<s.count) : [], lifted: dragging ? Set(0..<s.count) : [],
                 newRows: s.newRow != nil && t >= pillAt + 0.5 ? 1 : 0, newIn: newIn)
        .position(x: 145, y: 150)
      if t >= 2.15 && t < 4.45 {
        WheelFace(model: model, bloom: ramp(t, 2.15, 2.9))
          .scaleEffect(scale).frame(width: 248, height: 248).position(c)
          .opacity(1 - ramp(t, 4.25, 4.45))
      }
      if s.renameCard && t >= 4.3 && t < 5.5 {
        RenameCardMock(text: t < 4.75 ? "{name}" : "{date} {name}", preview: t < 4.75 ? "beach.heic + 2 more" : "2026-11-29 beach.heic + 2 more")
          .scaleEffect(0.82).position(c).opacity(ramp(t, 4.3, 4.5) * (1 - ramp(t, 5.3, 5.5)))
      }
      if t >= pillAt && t < 6.9 {
        demoPill(s.id, s.pill, tick: ramp(t, pillAt + 0.05, pillAt + 0.5))
          .scaleEffect(0.8).position(c)
          .opacity(ramp(t, pillAt, pillAt + 0.25) * (1 - ramp(t, 6.5, 6.9)))
      }
      if dragging { DragGhost(name: s.count > 1 ? s.files[0].0 : s.files[0].0, count: s.count).position(x: cursor.x + 14, y: cursor.y + 30) }
      if t < 4.6 { Pointer(pressed: dragging).position(cursor) }
      HStack(spacing: 8) {
        Keycap(symbol: "⇧", label: "shift", pressed: t >= 2.0 && t < 2.35, size: 40)
        if s.page > 0 { Keycap(symbol: "⇥", label: "tab", pressed: (t >= 2.9 && t < 3.05) || (s.page > 1 && t >= 3.2 && t < 3.35), size: 40) }
        if let k = s.holdKey { Keycap(symbol: k, label: "option", pressed: t >= 3.6 && t < 4.45, size: 40) }
      }
      .position(x: 600, y: 290)
    }
    .frame(width: 680, height: 340)
    .opacity(ramp(t, 0, 0.2) * (1 - ramp(t, 7.0, 7.4)))
    .allowsHitTesting(false)
  }
}

/// The rename card, drawn (the real one has a live text field, which an exported frame can't show).
private struct RenameCardMock: View {
  let text: String
  let preview: String
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Rename 3 files").font(.system(size: 13.5, weight: .semibold))
      Text(text).font(.system(size: 13)).padding(.horizontal, 7).frame(width: 250, height: 24, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.2)))
      HStack(spacing: 5) {
        ForEach(["{name}", "{w}×{h}", "{date}", "{n}"], id: \.self) { c in
          Text(c).font(.system(size: 11, weight: .semibold)).padding(.horizontal, 8).frame(height: 22)
            .background(Capsule().fill(c == "{date}" && text.contains("{date}") ? AnyShapeStyle(Brand.sunGradient) : AnyShapeStyle(Color.primary.opacity(0.07))))
        }
      }
      Text("→ " + preview).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Brand.sunText)
    }
    .padding(14)
    .chromeGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
    .environment(\.flatGlass, true)
  }
}

// MARK: - Paste As: the shortcut, the menu at the pointer, then ⌘V

private struct PasteAsScene: View {
  let t: Double
  var body: some View {
    let keys = (KeyCombo.load(UserDefaults.standard.string(forKey: "clipboardHotkey")) ?? .pasteAsDefault).display.map(String.init)
    let pressed = t >= 1.0 && t < 1.3
    let hot = t < 1.9 ? nil : t < 2.3 ? 0 : 1 // PNG, then JPG
    let at = CGPoint(x: 400, y: 120)
    return ZStack(alignment: .topLeading) {
      VStack(spacing: 6) {
        RoundedRectangle(cornerRadius: 8).fill(LinearGradient(colors: [Color(hex: 0xBFD8F5), Color(hex: 0xF3E9DA)], startPoint: .top, endPoint: .bottom))
          .frame(width: 150, height: 96)
          .overlay(Image(systemName: "macwindow").font(.system(size: 34)).foregroundStyle(.secondary))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white, lineWidth: 2))
          .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
        Text(t < 3.0 ? "Clipboard: screenshot (PNG)" : "Clipboard: screenshot.jpg")
          .font(.system(size: 11, weight: .semibold)).padding(.horizontal, 8).frame(height: 20)
          .background(Capsule().fill(t < 3.0 ? Brand.paper.opacity(0.9) : Brand.leaf.opacity(0.25)))
      }
      .position(x: 140, y: 150)
      if t >= 1.3 && t < 3.0 {
        VStack(alignment: .leading, spacing: 1) {
          Text("Turn the clipboard into:").font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 20)
          ForEach(Array(["PNG", "JPG", "PDF", "Text (read from the picture)"].enumerated()), id: \.offset) { i, s in
            Text(s).font(.system(size: 12.5)).foregroundStyle(hot == i ? .white : .primary)
              .padding(.horizontal, 10).frame(width: 210, height: 22, alignment: .leading)
              .background(RoundedRectangle(cornerRadius: 5).fill(hot == i ? Color(hex: 0x2F74E8) : .clear))
          }
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 9).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        .position(x: at.x + 110, y: at.y + 60)
        .opacity(ramp(t, 1.3, 1.45) * (1 - ramp(t, 2.8, 3.0)))
      }
      if t >= 3.0 && t < 6.2 {
        demoPill("d-paste", Pill(phase: .done, title: "The clipboard is now a JPG", lines: ["Paste it anywhere with ⌘V"]), tick: ramp(t, 3.05, 3.5))
          .scaleEffect(0.8).position(x: at.x + 60, y: 170)
          .opacity(ramp(t, 3.0, 3.25) * (1 - ramp(t, 5.8, 6.2)))
      }
      Pointer(pressed: t >= 2.6 && t < 2.75).position(x: at.x + (hot == nil ? 0 : 60), y: at.y + (hot == 1 ? 64 : hot == 0 ? 42 : 0))
      HStack(spacing: 8) {
        ForEach(Array(keys.enumerated()), id: \.offset) { _, k in Keycap(symbol: k, pressed: pressed, size: 40) }
      }
      .position(x: 560, y: 290)
    }
    .frame(width: 680, height: 340)
    .opacity(ramp(t, 0, 0.2) * (1 - ramp(t, 6.2, 6.6)))
    .allowsHitTesting(false)
  }
}

// MARK: - Watch folders: a screenshot lands, its JPG appears beside it

private struct WatchScene: View {
  let t: Double
  var body: some View {
    let green = Color(hex: 0x2F9E58)
    let shot = t >= 1.0, jpg = t >= 2.4
    let rows: [(String, String, Color)] = [("notes.txt", "doc.text", .gray), ("beach.jpg", "photo", green)]
      + (shot ? [("Screenshot 10.42.png", "photo", green)] : []) + (jpg ? [("Screenshot 10.42.jpg", "photo", green)] : [])
    return ZStack(alignment: .topLeading) {
      MiniFinder(title: "Desktop", files: rows, newRows: jpg ? 1 : (shot ? 1 : 0), newIn: jpg ? ramp(t, 2.4, 2.8) : ramp(t, 1.0, 1.4))
        .scaleEffect(1.1).position(x: 200, y: 160)
      HStack(spacing: 6) {
        Image(systemName: "eye.fill").foregroundStyle(Color(hex: 0xE0457B))
        Text("Watching Desktop: Screenshots → JPG").font(.system(size: 11.5, weight: .semibold))
      }
      .padding(.horizontal, 10).frame(height: 26).background(Capsule().fill(Brand.paper.opacity(0.9)))
      .position(x: 200, y: 300)
      if t >= 2.5 && t < 5.9 {
        demoPill("d-watch", Pill(phase: .done, title: "Saved Screenshot 10.42.jpg", lines: ["Watch folder · Desktop"], canUndo: true, canShow: true),
                 tick: ramp(t, 2.55, 3.0))
          .scaleEffect(0.8).position(x: 500, y: 90)
          .opacity(ramp(t, 2.5, 2.75) * (1 - ramp(t, 5.5, 5.9)))
      }
      Image(systemName: "camera.viewfinder").font(.system(size: 30)).foregroundStyle(.secondary)
        .position(x: 500, y: 230).opacity(inOut(t, 0.5, 1.4))
    }
    .frame(width: 680, height: 340)
    .opacity(ramp(t, 0, 0.2) * (1 - ramp(t, 6.0, 6.4)))
    .allowsHitTesting(false)
  }
}

// MARK: - The page

struct DiscoverPane: View {
  let app: AppDelegate
  let state: AppState
  @State private var hovered: DiscoverFeature?
  @AppStorage("clipboardHotkey") private var hotkey = KeyCombo.pasteAsDefault.stored

  var body: some View {
    let paste = KeyCombo.load(hotkey)?.display ?? "your Paste As shortcut"
    ScrollView {
      LazyVStack(spacing: 10) {
        ForEach(DiscoverFeature.allCases) { f in
          DiscoverCard(feature: f, line: f.line(paste: paste), playing: state.settingsVisible && (hovered ?? DiscoverFeature.allCases[0]) == f) { tryIt(f) }
            .onHover { if $0 { hovered = f } }
        }
      }
      .padding(.horizontal, 24).padding(.vertical, 14)
    }
  }

  private func tryIt(_ f: DiscoverFeature) {
    switch f {
    case .pasteAs: app.clipboard.showMenu()
    case .watch: app.openSettings(page: .watch)
    case .shelf: app.shelf.show(near: nil)
    case .finder: app.openSettings(page: .shortcuts)
    case .pdfWord, .pdfTools: app.openSettings(page: .formats)
    case .trimVideo: app.openSettings(page: .wheel)
    case .recipes: app.openSettings(page: .recipes)
    case .folders:
      if !FileManager.default.fileExists(atPath: Practice.sample.path) { Practice.prepare() }
      NSWorkspace.shared.activateFileViewerSelecting([Practice.folder])
    default:
      if !FileManager.default.fileExists(atPath: Practice.sample.path) { Practice.prepare() }
      NSWorkspace.shared.activateFileViewerSelecting([Practice.sample])
    }
  }
}

struct DiscoverCard: View {
  let feature: DiscoverFeature
  let line: String
  let playing: Bool
  let tryIt: () -> Void

  var body: some View {
    let clock = feature.clock
    HStack(alignment: .center, spacing: 16) {
      DemoClock(duration: clock.duration, keyframes: clock.keyframes) { DiscoverScene(feature: feature, t: $0) }
        .environment(\.demoVisible, playing)
        .environment(\.flatGlass, true)
        .scaleEffect(0.42).frame(width: 680 * 0.42, height: 340 * 0.42)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Brand.paper.opacity(0.55)))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(feature.spoken)
      VStack(alignment: .leading, spacing: 6) {
        Text(feature.title).font(.system(size: 14, weight: .semibold))
        Text(line).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 4)
        Button(feature.tryLabel, action: tryIt).buttonStyle(BrandButtonStyle(small: true))
          .accessibilityLabel("Try \(feature.title): \(feature.tryLabel)")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(10)
    .frame(height: 164)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.04)))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(playing ? Brand.sun.opacity(0.6) : .clear, lineWidth: 1.5))
  }
}
