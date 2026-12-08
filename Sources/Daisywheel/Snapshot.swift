import AppKit
import AVFoundation
import UniformTypeIdentifiers
import DaisywheelCore
import SwiftUI

/// The app icon, drawn once here and exported by `scripts/make-icon.sh` (layers for Icon Composer + the .icns).
/// Layers: sky background (full square), white petals, sun centre. Big Sur/Tahoe grid: 824 pt squircle in 1024.
struct AppIconArt: View {
  enum Layer { case all, background, petals, centre }
  var layer: Layer = .all
  var masked = true

  var body: some View {
    GeometryReader { geo in
      let s = min(geo.size.width, geo.size.height), k = s / 1024
      let g = WheelGeometry(count: 8, inner: 118 * k, outer: 330 * k)
      ZStack {
        if layer == .all || layer == .background {
          ZStack {
            LinearGradient(colors: [Color(hex: 0x6FB9FF), Color(hex: 0x2F66DB)], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color.white.opacity(0.35), .clear], center: UnitPoint(x: 0.3, y: 0.15), startRadius: 0, endRadius: 520 * k)
            Ellipse().fill(Color(hex: 0x4FB36A)).frame(width: 1100 * k, height: 380 * k).offset(x: -160 * k, y: 470 * k)
            Ellipse().fill(Color(hex: 0x3E9A57)).frame(width: 900 * k, height: 320 * k).offset(x: 260 * k, y: 500 * k)
          }
          .frame(width: masked ? 824 * k : s, height: masked ? 824 * k : s)
          .clipShape(RoundedRectangle(cornerRadius: masked ? 185 * k : 0, style: .continuous))
          .shadow(color: .black.opacity(masked ? 0.28 : 0), radius: 14 * k, y: 10 * k)
        }
        if layer == .all || layer == .petals {
          ZStack {
            ForEach(0..<8, id: \.self) { i in
              PetalShape(geometry: g, index: i)
                .fill(LinearGradient(colors: [.white, Color(hex: 0xF4F1EA)], startPoint: .top, endPoint: .bottom))
            }
          }
          .frame(width: s, height: s)
          .shadow(color: Color(hex: 0x0B2A6B).opacity(0.35), radius: 18 * k, y: 12 * k)
          .offset(y: -18 * k)
        }
        if layer == .all || layer == .centre {
          SunCentre().frame(width: 232 * k, height: 232 * k)
            .shadow(color: Color(hex: 0x7A4300).opacity(0.35), radius: 10 * k, y: 6 * k)
            .offset(y: -18 * k)
        }
      }
      .frame(width: s, height: s)
    }
    .aspectRatio(1, contentMode: .fit)
    .accessibilityHidden(true)
  }
}

enum Snapshot {
  /// Offscreen renders can't show Liquid Glass (the window server composites it): use a frosted fill instead.
  nonisolated(unsafe) static var active = false
}

#if DEBUG
extension Snapshot {
  /// Renders every screen in light and dark into `dir`, plus the icon layers. No window is ever shown on screen.
  @MainActor static func run(to dir: URL) {
    active = true
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let only = ProcessInfo.processInfo.environment["ONLY"] // e.g. ONLY=wheel to iterate faster

    if CommandLine.arguments.contains("--icon") { icon(to: dir); return }
    if CommandLine.arguments.contains("--bench") { bench(); return }
    if CommandLine.arguments.contains("--loops") { loops(to: dir); return }
    if CommandLine.arguments.contains("--discoverLoops") { discoverLoops(to: dir); return }

    let app = AppDelegate()
    app.state.caps = Capabilities(outputs: [.jpg, .png, .heic, .avif, .webp, .tiff, .gif, .bmp, .pdf, .txt, .docx, .m4a, .alac, .flac, .wav, .aiff, .caf, .mp4, .hevc, .mov])
    app.state.folders = []
    UserDefaults.standard.set(Modifier.shift.rawValue, forKey: "trigger")
    missingSymbols()

    for dark in [false, true] {
      let sfx = dark ? "dark" : "light"
      func shot<V: View>(_ name: String, _ size: CGSize, _ v: V) {
        guard only == nil || name.hasPrefix(only!) else { return }
        render(v, size: size, dark: dark, appKit: name.hasPrefix("settings") || name.hasPrefix("shelf") || name.hasPrefix("rename") || name.hasPrefix("editor"),
               to: dir.appendingPathComponent("\(name)-\(sfx).png"))
      }

      // Wheel in each mode, over a desktop so the glass stand-in reads like the real thing.
      let wheels: [(String, WheelModel)] = [
        ("wheel-1-convert", .demo()),
        ("wheel-2-convert-hover", .demo(highlighted: 0)),
        ("wheel-3-tools-hover", .demo(page: 1, highlighted: 0)),
        ("wheel-4-actions", .demo(page: 2, highlighted: 2)),
        ("wheel-7-pdf-tools", .demo(kinds: [.pdf, .pdf], own: [.pdf, .pdf], name: nil, page: 1, highlighted: 1, caps: app.state.caps, bytes: 34_000_000)),
        ("wheel-5-audio-6", .demo(kinds: [.audio], own: [.wav], name: "voice.wav", highlighted: 2, caps: app.state.caps, bytes: 5_300_000)),
        ("wheel-6-gif-more", .demo(kinds: [.gif], own: [.gif], name: "anim.gif", highlighted: 7, caps: app.state.caps)),
        ("wheel-8-actions-more", .demo(page: 2, highlighted: 1)),
        ("wheel-9-folder", folderWheel(app.state.caps)),
        ("wheel-10-keyboard", keyboardWheel()),
        ("wheel-11-photo-tools", .demo(page: 1, highlighted: 2, caps: app.state.caps)),
        ("wheel-12-photo-tools-more", { let m = WheelModel.demo(page: 1, highlighted: 0, caps: app.state.caps, recipes: [.webJPG]); m.ring = 1; return m }()),
        ("wheel-13-video-tools", .demo(kinds: [.video], own: [.mov], name: "clip.mov", page: 1, highlighted: 2, caps: app.state.caps, bytes: 48_000_000)),
        ("wheel-14-audio-tools", .demo(kinds: [.audio], own: [.wav], name: "voice.wav", page: 1, highlighted: 1, caps: app.state.caps, bytes: 5_300_000)),
        ("wheel-15-sheet", .demo(kinds: [.sheet], own: [.csv], name: "budget.csv", highlighted: 0, caps: app.state.caps, bytes: 48_000)),
        ("wheel-16-document", .demo(kinds: [.document], own: [.md], name: "notes.md", highlighted: 5, caps: app.state.caps, bytes: 12_000)),
        ("wheel-17-video", .demo(kinds: [.video], own: [.mov], name: "clip.mov", highlighted: 0, caps: app.state.caps, bytes: 48_000_000)),
      ]
      for (i, (name, m)) in wheels.enumerated() {
        m.showHint = i == 0
        shot(name, CGSize(width: 460, height: 440), Backdrop { WheelFace(model: m) })
      }

      let pills: [(String, Pill)] = [
        ("pill-1-working", Pill(phase: .working(0.42), title: "Compressing 2 of 20…", lines: ["beach.heic"], canStop: true)),
        ("pill-18-stopped", Pill(phase: .partial, title: "Stopped: 6 of 20 done", lines: ["The rest were left as they were"], canUndo: true, canShow: true)),
        ("pill-2-done", Pill(phase: .done, title: "Saved photo.jpg", lines: ["Location and colour profile kept"], canUndo: true, canShow: true)),
        ("pill-3-downloads", Pill(phase: .done, title: "Saved photo.png", lines: ["Saved to Downloads · this folder isn't allowed yet"],
                                  canUndo: true, canShow: true, allowHere: true)),
        ("pill-4-partial", Pill(phase: .partial, title: "10 of 11 saved", lines: ["zz-broken.jpg: Couldn't read this file. It may be damaged."],
                                canUndo: true, canShow: true)),
        ("pill-6-compressed", Pill(phase: .done, title: "Saved brochure (compressed).pdf",
                                   lines: ["34 MB → 541 KB (−98 %)", "Pictures at 150 dpi; text and links kept"], canUndo: true, canShow: true)),
        ("pill-7-already-small", Pill(phase: .done, title: "Already small: nothing to save",
                                      lines: ["letter.pdf is already small (48 KB): kept the original"])),
        ("pill-5-failed", Pill(phase: .failed, title: "Couldn't convert scan.pdf", lines: ["This PDF has no text layer. It may be a scan."])),
        ("pill-8-folder", Pill(phase: .done, title: "Saved Photos (converted)", lines: ["128 of 131 files saved in a folder", "3 skipped (JPG doesn't apply to them)"], canUndo: true, canShow: true)),
        ("pill-9-clipboard", Pill(phase: .done, title: "Copied photo.jpg", lines: ["On the clipboard: paste it anywhere with ⌘V"])),
        ("pill-10-renamed", Pill(phase: .done, title: "Renamed 3 files", lines: ["beach.jpg → beach-4032x3024.jpg"], canUndo: true, canShow: true)),
        ("pill-13-share", Pill(phase: .done, title: "Saved trip (compressed).mp4", lines: ["4K → 1080p · 71.9 MB → 20.6 MB (−71 %)"],
                               canUndo: true, canShow: true, canShare: true)),
        ("pill-11-watch", Pill(phase: .done, title: "Saved Screenshot 2026-11-28 at 10.42.jpg", lines: ["Watch folder · Desktop"], canUndo: true, canShow: true)),
        ("pill-14-no-background", Pill(phase: .done, title: "Saved dog (no background).png", lines: ["Background removed: transparent around the subject", "Saved as PNG to keep the transparency"], canUndo: true, canShow: true, canShare: true)),
        ("pill-15-copied-text", Pill(phase: .done, title: "Copied the text", lines: ["86 words on the clipboard: paste with ⌘V", "Read on this Mac: check names and numbers"])),
        ("pill-16-recipe", Pill(phase: .done, title: "Saved trip (Web JPG).jpg", lines: ["JPG · 1600 px · No Location", "4032 × 3024 → 1600 × 1200", "Location removed"], canUndo: true, canShow: true)),
        ("pill-17-normalized", Pill(phase: .done, title: "Saved talk (edited).m4a", lines: ["Loudness −24.3 → −16.0 LUFS"], canUndo: true, canShow: true)),
        ("pill-12-paste-denied", Pill(phase: .failed, title: "Daisywheel can't read the clipboard", lines: ["Allow it in System Settings › Privacy & Security › Paste from Other Apps, then try again."])),
      ]
      for (name, p) in pills {
        let m = WheelModel(); m.mode = .pill; m.open = true; m.pill = p
        shot(name, CGSize(width: 460, height: 150), Backdrop { PillView(model: m) })
      }

      // Rename asks first, at the pill's spot.
      let pic = NameTemplate.Values(name: "pic", ext: "jpg", width: 1600, height: 1600, date: DateComponents(calendar: .current, year: 2026, month: 11, day: 29).date, index: 1)
      shot("rename-1-single", CGSize(width: 460, height: 230), Backdrop { RenameSheet(count: 1, first: pic, last: "{name}-{w}x{h}") { _ in } })
      shot("rename-2-batch", CGSize(width: 460, height: 230), Backdrop { RenameSheet(count: 12, first: pic, last: "{date} {name}") { _ in } })

      for (name, m) in editorSamples() {
        shot(name, CGSize(width: 640, height: 560), Backdrop { EditorView(model: m) { _ in } })
      }

      // Tour pages, each at its most telling moment.
      let times = Snapshot.times
      for p in Tour.Page.allCases {
        let tour = TourModel(); tour.tour.go(to: p)
        let view = OnboardingView(app: app, state: app.state, tour: tour).environment(\.demoTime, times[p]!)
        shot("tour-\(p.rawValue + 1)-\(p)", OnboardingView.size, view)
      }
      let extra = TourModel(); extra.tour.go(to: .modes)
      shot("tour-4b-modes-actions", OnboardingView.size, OnboardingView(app: app, state: app.state, tour: extra).environment(\.demoTime, 5.4))
      let flow = TourModel(); flow.tour.go(to: .dragAndTap)
      shot("tour-2b-drop-pill", OnboardingView.size, OnboardingView(app: app, state: app.state, tour: flow).environment(\.demoTime, 5.0))
      let pillWork = TourModel(); pillWork.tour.go(to: .pill)
      shot("tour-5b-progress", OnboardingView.size, OnboardingView(app: app, state: app.state, tour: pillWork).environment(\.demoTime, 3.0))
      let done = TourModel(); done.tour.go(to: .tryIt); done.tour.wheelOpened(); done.tour.converted("Daisy.jpg")
      shot("tour-3b-tryIt-success", OnboardingView.size, OnboardingView(app: app, state: app.state, tour: done).environment(\.demoTime, 1.2))
      app.state.folders = [Output.realHome]
      let granted = TourModel(); granted.tour.go(to: .folders)
      shot("tour-7b-folders-allowed", OnboardingView.size, OnboardingView(app: app, state: app.state, tour: granted).environment(\.demoTime, 5.2))
      app.state.conflicts = ["Tangerine is running and also reacts to ⇧ during a drag. If both show up, pick another key."]
      let clash = TourModel(); clash.tour.go(to: .key)
      shot("tour-8b-key-clash", OnboardingView.size, OnboardingView(app: app, state: app.state, tour: clash).environment(\.demoTime, 5.4))
      app.state.conflicts = []

      app.watch.sampleForSnapshots()
      sampleShelf(app.shelf.model)
      for page in SettingsPage.allCases {
        shot("settings-\(page.rawValue)", CGSize(width: 780, height: 580), SettingsView(app: app, state: app.state, prefs: app.prefs, page: page))
      }
      shot("settings-uninstall", CGSize(width: 440, height: 300), UninstallSheet(app: app, shown: .constant(true)).background(Color(nsColor: .windowBackgroundColor)))

      // The Shelf: full, with a selection, a drag hovering, and empty.
      let shelfH: CGFloat = 70 + 2 * 104
      shot("shelf-1-items", CGSize(width: 380, height: shelfH + 40), Backdrop { ShelfView(controller: app.shelf, model: app.shelf.model).frame(height: shelfH) })
      app.shelf.model.selected = Set(app.shelf.model.items.prefix(2))
      shot("shelf-2-selected", CGSize(width: 380, height: shelfH + 40), Backdrop { ShelfView(controller: app.shelf, model: app.shelf.model).frame(height: shelfH) })
      app.shelf.model.selected = []
      let empty = ShelfModel(); empty.targeted = true
      shot("shelf-3-empty-drop", CGSize(width: 380, height: 236), Backdrop { ShelfView(controller: app.shelf, model: empty).frame(height: 196) })
      app.state.folders = []
    }
    print("snapshots written to \(dir.path)")
  }

  /// Every editor filled with drawn sample content (no files read), at a telling moment.
  @MainActor static func editorSamples() -> [(String, EditorModel)] {
    let photo = sampleImage()
    func pic(_ t: ToolID, _ photo: CGImage = photo, _ set: (EditorModel) -> Void = { _ in }) -> EditorModel {
      let m = EditorModel(tool: t, urls: [URL(fileURLWithPath: "/tmp/beach.jpg")], redactStyle: .black)
      m.before = photo; m.pixels = CGSize(width: 4032, height: 3024); m.width = "4032"; m.height = "3024"
      set(m)
      m.after = try? EditEngine.render(m.previewEdit, photo)
      return m
    }
    func timed(_ t: ToolID, _ name: String, _ set: (EditorModel) -> Void = { _ in }) -> EditorModel {
      let m = EditorModel(tool: t, urls: [URL(fileURLWithPath: "/tmp/\(name)")], redactStyle: .black)
      m.duration = 32; m.end = 32; m.pixels = CGSize(width: 1920, height: 1080)
      m.before = photo
      let small = (try? EditEngine.render(.resize(.longEdge(120)), photo)) ?? photo
      let flipped = (try? EditEngine.render(.turn(quarters: 0, flipH: true, flipV: false), small)) ?? small
      m.strip = (0..<10).map { $0 % 2 == 0 ? small : flipped }
      set(m)
      return m
    }
    let pages = (1...7).map { samplePage($0) }
    var out: [(String, EditorModel)] = []
    out.append(("editor-1-resize", pic(.resize)))
    out.append(("editor-2-crop", pic(.crop, sampleImage(caption: nil)) { $0.setRatio(1) })) // no text: used on the App Store
    out.append(("editor-3-rotate", pic(.turn) { $0.quarters = 1 }))
    out.append(("editor-4-redact", pic(.redact) { $0.boxes = [.init(rect: NRect(x: 0.07, y: 0.83, w: 0.56, h: 0.12), found: true), .init(rect: NRect(x: 0.66, y: 0.12, w: 0.22, h: 0.2))]; $0.findText = true }))
    out.append(("editor-5-annotate", pic(.annotate) { $0.marks = [Mark(kind: .arrow, rect: NRect(x: 0.2, y: 0.25, w: 0.22, h: 0.18)), Mark(kind: .box, rect: NRect(x: 0.45, y: 0.35, w: 0.3, h: 0.3)),
                                                         Mark(kind: .text, rect: NRect(x: 0.08, y: 0.08, w: 0.4, h: 0.1), text: "Our table")] }))
    out.append(("editor-6-background", pic(.background) { $0.background = .sun; $0.padding = 0.12 }))
    out.append(("editor-7-organize", { let m = EditorModel(tool: .organize, urls: [URL(fileURLWithPath: "/tmp/report.pdf")], redactStyle: .black)
        m.thumbs = pages; m.arrangement = [0, 2, 1, 3, 4, 5, 6]; m.removed = [4]; return m }()))
    out.append(("editor-8-extract", { let m = EditorModel(tool: .extract, urls: [URL(fileURLWithPath: "/tmp/report.pdf")], redactStyle: .black)
        m.thumbs = pages; m.arrangement = Array(0..<7); m.picked = [1, 2]; return m }()))
    out.append(("editor-9-trim-video", timed(.trim, "clip.mov") { $0.start = 6; $0.end = 14.5 }))
    out.append(("editor-10-speed", timed(.speed, "clip.mov") { $0.speed = 1.5 }))
    out.append(("editor-11-snapshot", timed(.snapshot, "clip.mov") { $0.playhead = 12 }))
    out.append(("editor-12-trim-audio", { let m = EditorModel(tool: .trim, urls: [URL(fileURLWithPath: "/tmp/voice.m4a")], redactStyle: .black)
        m.duration = 95; m.start = 12; m.end = 71
        m.peaks = (0..<240).map { (i: Int) -> Float in let x = Double(i); return Float(0.15 + 0.75 * abs(sin(x * 0.13) * sin(x * 0.031))) }; return m }()))
    return out
  }

  /// A drawn "photo": sky, sea, sun, a parasol and a line of text (for Redact and Copy Text).
  static func sampleImage(caption: String? = "Table 12 · Card 4242") -> CGImage {
    let w = 900, h = 675
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let sky = CGGradient(colorsSpace: nil, colors: [CGColor(srgbRed: 0.45, green: 0.7, blue: 0.98, alpha: 1), CGColor(srgbRed: 0.98, green: 0.85, blue: 0.7, alpha: 1)] as CFArray, locations: nil)!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: 0, y: CGFloat(h) * 0.4), options: [])
    ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.45, blue: 0.7, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: Int(Double(h) * 0.4)))
    ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.86, blue: 0.62, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: 120))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0.3, alpha: 1)); ctx.fillEllipse(in: CGRect(x: 610, y: 470, width: 130, height: 130))
    ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.25, blue: 0.3, alpha: 1))
    ctx.move(to: CGPoint(x: 260, y: 330)); ctx.addLine(to: CGPoint(x: 420, y: 260)); ctx.addLine(to: CGPoint(x: 100, y: 260)); ctx.fillPath()
    ctx.setFillColor(CGColor(gray: 0.3, alpha: 1)); ctx.fill(CGRect(x: 256, y: 120, width: 8, height: 140))
    ctx.textPosition = CGPoint(x: 80, y: 40)
    if let caption { CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: caption, attributes: [.font: NSFont.boldSystemFont(ofSize: 54), .foregroundColor: NSColor.black])), ctx) }
    return ctx.makeImage()!
  }

  static func samplePage(_ n: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: 170, height: 220, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: 170, height: 220))
    ctx.setFillColor(CGColor(gray: 0.2, alpha: 1)); ctx.fill(CGRect(x: 16, y: 186, width: 90, height: 12))
    ctx.setFillColor(CGColor(gray: 0.75, alpha: 1))
    for i in 0..<9 { ctx.fill(CGRect(x: 16, y: 160 - i * 14, width: i % 3 == 2 ? 100 : 138, height: 6)) }
    ctx.setFillColor(CGColor(srgbRed: [0.9, 0.3, 0.2, 0.3, 0.2][n % 5], green: 0.55, blue: [0.3, 0.8, 0.5, 0.9, 0.4][n % 5], alpha: 1))
    if n % 2 == 0 { ctx.fill(CGRect(x: 16, y: 16, width: 138, height: 20)) }
    return ctx.makeImage()!
  }

  /// The most telling moment of each page's loop (stills), and each loop's length (exports).
  static let times: [Tour.Page: Double] = [.welcome: 3.3, .dragAndTap: 3.7, .tryIt: 2.6, .modes: 3.2, .pill: 4.4, .shelf: 1.2, .folders: 3.0, .key: 0.8, .done: 4.6]
  static let loopLength: [Tour.Page: Double] = [.welcome: 6.8, .dragAndTap: 7, .tryIt: 4.8, .modes: 7.2, .pill: 7.2, .shelf: 7.8, .folders: 7, .key: 6.4, .done: 6.4]

  /// A dropped folder "Photos" with 131 files (128 photos): the caption counts what each petal would touch.
  @MainActor static func folderWheel(_ caps: Capabilities) -> WheelModel {
    var scan = FolderWalk.Scan()
    scan.kinds = [.image: 128, .other: 3]
    scan.files = (0..<131).map { URL(fileURLWithPath: "/Photos/\($0).heic") }
    let m = WheelModel()
    m.pages = FolderWalk.pages(scan: scan, caps: caps)
    m.mode = .wheel; m.open = true; m.highlighted = 0
    m.fileCount = 1; m.fileName = "Photos"; m.kind = .folder; m.folderScan = scan
    return m
  }

  /// Opened from Finder's Quick Action: keyboard mode, the second petal chosen with →.
  @MainActor static func keyboardWheel() -> WheelModel {
    let m = WheelModel.demo(kinds: [.image, .image], own: [.heic, .heic], name: nil, highlighted: 1, bytes: 5_100_000)
    m.interactive = true
    return m
  }

  @MainActor static func sampleShelf(_ m: ShelfModel) {
    let names = ["beach.heic", "Quarterly report.pdf", "song.m4a", "clip.mov", "notes.docx"]
    m.items = names.map { URL(fileURLWithPath: "/Users/me/Desktop/" + $0) }
    for u in m.items { m.thumbs[u] = NSWorkspace.shared.icon(for: UTType(filenameExtension: u.pathExtension) ?? .data) }
  }

  /// Each tour page's loop as an MP4 (two passes, 30 fps), light and dark: frames rendered offscreen, never on screen.
  @MainActor static func loops(to dir: URL) {
    let app = AppDelegate()
    app.state.caps = Capabilities(outputs: [.jpg, .png, .heic, .avif, .tiff, .gif, .bmp, .pdf, .m4a, .wav, .flac, .alac, .aiff, .caf, .mp4, .hevc, .mov])
    UserDefaults.standard.set(Modifier.shift.rawValue, forKey: "trigger")
    let only = ProcessInfo.processInfo.environment["ONLY"]
    for dark in [false, true] {
      for p in Tour.Page.allCases where only == nil || "\(p)".hasPrefix(only!) {
        let len = loopLength[p]!, fps = 30.0, n = Int(len * fps) * 2
        let url = dir.appendingPathComponent("tour-\(p.rawValue + 1)-\(p)-\(dark ? "dark" : "light").mp4")
        let tour = TourModel(); tour.tour.go(to: p)
        let started = Date()
        writeMP4(url: url, width: 1140, height: 960, count: n, fps: Int32(fps)) { i in
          let t = Double(i).truncatingRemainder(dividingBy: len * fps) / fps
          let r = ImageRenderer(content: OnboardingView(app: app, state: app.state, tour: tour)
            .environment(\.demoTime, t).environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: OnboardingView.size.width, height: OnboardingView.size.height))
          r.scale = 1.5
          return r.cgImage
        }
        print(String(format: "%@ %d frames in %.1f s", url.lastPathComponent, n, Date().timeIntervalSince(started)))
      }
    }
  }

  /// Each Discover card's loop as MP4: `swift run Daisywheel --snapshots docs/screens/discover-loops --discoverLoops`.
  @MainActor static func discoverLoops(to dir: URL) {
    UserDefaults.standard.set(Modifier.shift.rawValue, forKey: "trigger")
    let only = ProcessInfo.processInfo.environment["ONLY"]
    for dark in [false, true] {
      for f in DiscoverFeature.allCases where only == nil || f.rawValue.hasPrefix(only!) {
        let len = f.clock.duration, fps = 30.0, n = Int(len * fps)
        let url = dir.appendingPathComponent("\(f.rawValue)-\(dark ? "dark" : "light").mp4")
        writeMP4(url: url, width: 1020, height: 510, count: n, fps: Int32(fps)) { i in
          let r = ImageRenderer(content: Backdrop { DiscoverScene(feature: f, t: Double(i) / fps) }
            .environment(\.flatGlass, true).environment(\.colorScheme, dark ? .dark : .light).frame(width: 680, height: 340))
          r.scale = 1.5
          return r.cgImage
        }
        print(url.lastPathComponent, n, "frames")
      }
    }
  }

  @MainActor static func writeMP4(url: URL, width: Int, height: Int, count: Int, fps: Int32, frame: (Int) -> CGImage?) {
    try? FileManager.default.removeItem(at: url)
    guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
      AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000]])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
      kCVPixelBufferHeightKey as String: height])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for i in 0..<count {
      guard let img = frame(i), let pool = adaptor.pixelBufferPool else { continue }
      var pb: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
      guard let pb else { continue }
      CVPixelBufferLockBaseAddress(pb, [])
      let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: width, height: height, bitsPerComponent: 8,
                          bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
      ctx?.setFillColor(.white); ctx?.fill(CGRect(x: 0, y: 0, width: width, height: height))
      ctx?.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
      CVPixelBufferUnlockBaseAddress(pb, [])
      while !input.isReadyForMoreMediaData { usleep(2000) }
      adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
  }

  /// CPU cost of one tour demo frame, measured offscreen (no window on screen): SwiftUI update + layout + Core Animation
  /// commit in our process. On screen the window server and GPU draw the frame (not counted in our process).
  @MainActor static func bench() {
    let app = AppDelegate()
    app.state.caps = Capabilities(outputs: [.jpg, .png, .heic, .avif, .tiff, .gif, .bmp, .pdf, .mp4, .mov, .hevc])
    let size = OnboardingView.size
    func cpu() -> Double { var ts = timespec(); clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &ts); return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9 }
    let only = ProcessInfo.processInfo.environment["ONLY"], reps = Int(ProcessInfo.processInfo.environment["REPS"] ?? "1") ?? 1
    for p in Tour.Page.allCases where only == nil || "\(p)".hasPrefix(only!) {
      let clock = BenchClock(), tour = TourModel(); tour.tour.go(to: p)
      let host = NSHostingView(rootView: BenchRoot(clock: clock) { OnboardingView(app: app, state: app.state, tour: tour) }
        .frame(width: size.width, height: size.height))
      host.frame = CGRect(origin: .zero, size: size)
      let w = NSWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
      w.contentView = host
      // The whole loop, one frame per 1/30 s; the cost is per frame, so ×60 gives CPU % at 60 fps.
      let n = Int(loopLength[p]! * 30) * reps
      for i in 0..<15 { clock.t = Double(i) / 30; RunLoop.main.run(mode: .default, before: Date()); host.layoutSubtreeIfNeeded() } // warm up
      let c0 = cpu()
      for i in 0..<n {
        clock.t = (Double(i) / 30).truncatingRemainder(dividingBy: loopLength[p]!)
        RunLoop.main.run(mode: .default, before: Date())
        host.layoutSubtreeIfNeeded()
        CATransaction.flush()
      }
      let ms = (cpu() - c0) / Double(n) * 1000
      print(String(format: "%-11@ %.2f ms/frame → %.1f %% CPU at 60 fps · %.1f %% at 30 fps", "\(p)" as NSString, ms, ms * 6, ms * 3))
      fflush(stdout)
      w.contentView = nil
    }
  }

  @MainActor @Observable final class BenchClock { var t = 0.0 }
  struct BenchRoot<C: View>: View {
    let clock: BenchClock
    @ViewBuilder var content: C
    var body: some View { content.environment(\.demoTime, clock.t) }
  }

  /// A desktop-like backdrop for floating chrome.
  struct Backdrop<C: View>: View {
    @ViewBuilder var content: C
    @Environment(\.colorScheme) private var scheme
    var body: some View {
      ZStack {
        // SNAP_CLEAR=1: transparent, for compositing onto the App Store backdrops (scripts/release-screenshots.sh).
        if ProcessInfo.processInfo.environment["SNAP_CLEAR"] == nil {
          LinearGradient(colors: scheme == .dark ? [Color(hex: 0x1C2333), Color(hex: 0x2C2A3E)] : [Color(hex: 0xCFE3F7), Color(hex: 0xF3E9DA)],
                         startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        content
      }
    }
  }

  @MainActor static func render<V: View>(_ view: V, size: CGSize, dark: Bool, scale: CGFloat = Double(ProcessInfo.processInfo.environment["SNAP_SCALE"] ?? "") ?? 2, appKit: Bool, to url: URL) {
    // ImageRenderer draws SwiftUI cleanly; AppKit-backed controls (Form rows, switches, pickers) need a real view tree.
    if !appKit {
      let r = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.colorScheme, dark ? .dark : .light))
      r.scale = scale
      if let cg = r.cgImage { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url) }
      return
    }
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
      .environment(\.colorScheme, dark ? .dark : .light))
    host.frame = CGRect(origin: .zero, size: size)
    host.appearance = appearance
    // Off every display: the window exists so AppKit-backed controls lay out, but it is never on screen.
    let w = NSWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: size.width, height: size.height),
                     styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = appearance
    w.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    appearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: rep) }
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
    w.contentView = nil
  }

  /// Icon layers (1024 px, unmasked, for Icon Composer) and the masked .iconset for iconutil.
  @MainActor static func icon(to dir: URL) {
    func png<V: View>(_ v: V, _ px: Int, _ url: URL) {
      let r = ImageRenderer(content: v.frame(width: 1024, height: 1024))
      r.scale = CGFloat(px) / 1024
      guard let cg = r.cgImage else { return }
      try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url)
    }
    let layers = dir.appendingPathComponent("layers"), set = dir.appendingPathComponent("AppIcon.iconset")
    for d in [layers, set] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    png(AppIconArt(layer: .background, masked: false), 1024, layers.appendingPathComponent("1-background.png"))
    png(AppIconArt(layer: .petals), 1024, layers.appendingPathComponent("2-petals.png"))
    png(AppIconArt(layer: .centre), 1024, layers.appendingPathComponent("3-centre.png"))
    png(AppIconArt(), 1024, dir.appendingPathComponent("AppIcon-1024.png"))
    Practice.render(to: dir.appendingPathComponent("Daisy.png")) // the tour's practice photo, bundled as a static file
    for pt in [16, 32, 128, 256, 512] {
      png(AppIconArt(), pt, set.appendingPathComponent("icon_\(pt)x\(pt).png"))
      png(AppIconArt(), pt * 2, set.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
    }
    let glyph = MenuGlyph.image()
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 72, pixelsHigh: 72, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 18, height: 18)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    glyph.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("menubar-glyph@4x.png"))
    print("icon written to \(dir.path)")
  }

  /// Every SF Symbol name we use must exist on this macOS, or the petal shows a blank.
  @MainActor static func missingSymbols() {
    let names = OutputID.allCases.map(\.symbol) + ToolID.allCases.map(\.symbol) + ActionID.allCases.map(\.symbol)
      + MediaKind.allCases.map(\.symbol) + [WheelKind.convert, .tools, .actions].map(\.symbol)
      + SettingsPage.allCases.map(\.symbol) + ["tray.full.fill", "tray.and.arrow.down", "trash", "xmark", "xmark.circle.fill", "doc.on.clipboard.fill",
         "eye.fill", "eye.slash", "leaf.fill", "lock.shield.fill", "cursorarrow.click.2", "square.stack.3d.up.fill", "power", "folder.badge.minus",
         "music.note", "doc.richtext.fill", "wand.and.stars", "scalemass", "doc.zipper", "photo", "hand.point.up.left.fill", "trash.fill", "trash", "arrow.clockwise", "battery.75percent",
         "wifi", "apple.logo", "sparkle", "photo.fill", "chevron.right", "cursorarrow", "ellipsis", "arrow.uturn.backward", "hand.draw", "camera.macro", "livephoto"]
    let missing = Set(names).filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
    print(missing.isEmpty ? "all SF Symbols found" : "MISSING SF Symbols: \(missing.sorted())")
  }
}
#endif
