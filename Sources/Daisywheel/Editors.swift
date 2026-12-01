import AppKit
import AVFoundation
import DaisywheelCore
import SwiftUI

/// Tools › editors. One shell for every tool: a live preview of the first file (the same Core `render` the
/// saved copy uses, on a ≤ 900 px copy), Before/After, the tool's few controls, "N files · settings apply to all",
/// Reset, Cancel, Save Copy. The copy lands beside the original as "name (edited)"; the pill then offers Show and Undo.
/// No Canvas, no ImageRenderer, no system switches or sliders (memory rules): pictures are plain Images, tracks are shapes.
@MainActor @Observable final class EditorModel {
  let tool: ToolID
  let urls: [URL]
  let kind: MediaKind
  var before: CGImage?
  var after: CGImage?
  var showBefore = false
  var problem: String?
  var pixels = CGSize(width: 1, height: 1) // the first file's upright size

  // Pictures
  var resize: Resize = .longEdge(1600)
  var percent = 50.0
  var width = ""
  var height = ""
  var crop = NRect.full
  var ratio: Double? // width ÷ height in pixels; nil = free
  var quarters = 0
  var flipH = false
  var flipV = false
  var boxes: [Box] = []
  var findFaces = false
  var findText = false
  var style = RedactStyle.black
  var marks: [Mark] = []
  var markKind = Mark.Kind.arrow
  var markColor = RGBA.red
  var background = RGBA.white
  var padding = 0.08

  // PDF pages
  var thumbs: [CGImage] = []
  var arrangement: [Int] = []
  var removed: Set<Int> = []
  var picked: Set<Int> = []

  // Time
  var duration = 0.0
  var start = 0.0
  var end = 0.0
  var playhead = 0.0
  var strip: [CGImage] = []
  var peaks: [Float] = []
  var speed = 2.0

  struct Box: Identifiable, Equatable { var id = UUID(); var rect: NRect; var found = false }

  @ObservationIgnored private var renderTask: Task<Void, Never>?
  @ObservationIgnored private var frameTask: Task<Void, Never>?
  @ObservationIgnored var player: AVAudioPlayer?

  init(tool: ToolID, urls: [URL], redactStyle: RedactStyle) {
    self.tool = tool; self.urls = urls; self.kind = MediaKind(url: urls[0]); self.style = redactStyle
  }

  var isPicture: Bool { kind == .image }
  var isVideo: Bool { kind == .video }
  var many: Bool { urls.count > 1 }

  /// What the Save button runs. Redact on one file saves exactly the boxes you see; on a batch, faces and text are
  /// found again in each file and your own boxes go on every one.
  var edit: Edit {
    switch tool {
    case .resize:
      if case .size = resize, let w = Int(width), let h = Int(height) { return .resize(.size(w, h)) }
      if case .percent = resize { return .resize(.percent(percent)) }
      return .resize(resize)
    case .crop: return isVideo ? .cropVideo(crop) : .crop(crop)
    case .turn: return .turn(quarters: quarters, flipH: flipH, flipV: flipV)
    case .redact:
      return many ? .redact(boxes: boxes.filter { !$0.found }.map(\.rect), faces: findFaces, text: findText, style: style)
        : .redact(boxes: boxes.map(\.rect), faces: false, text: false, style: style)
    case .annotate: return .annotate(marks)
    case .background: return .background(background, padding: padding)
    case .organize: return .pages(arrangement.filter { !removed.contains($0) })
    case .extract: return .extract(arrangement.filter(picked.contains))
    case .trim: return .trim(start: start, end: end)
    case .speed: return .speed(speed)
    case .snapshot: return .snapshot(at: playhead)
    default: return .mute
    }
  }

  /// The preview edit (Redact draws the boxes it shows; detection already ran on the preview).
  var previewEdit: Edit {
    if tool == .redact { return .redact(boxes: boxes.map(\.rect), faces: false, text: false, style: style) }
    return edit
  }

  var canSave: Bool {
    switch tool {
    case .crop: crop.w > 0.01 && crop.h > 0.01
    case .organize: arrangement.contains { !removed.contains($0) }
    case .extract: !picked.isEmpty
    case .trim: end - start >= 0.1
    case .resize: if case .size = resize { (Int(width) ?? 0) > 0 && (Int(height) ?? 0) > 0 } else { true }
    case .annotate: !marks.isEmpty
    case .redact: !boxes.isEmpty || (many && (findFaces || findText))
    default: true
    }
  }

  var saveTitle: String {
    switch tool { case .extract: "Save Pages"; case .snapshot: "Save PNG"; default: many ? "Save \(urls.count) Copies" : "Save Copy" }
  }

  func load() async {
    guard before == nil, thumbs.isEmpty, peaks.isEmpty else { return } // already filled (debug renders)
    let url = urls[0]
    do {
      switch kind {
      case .image:
        let img = try await Task.detached { try EditEngine.upright(url, maxPixel: 900) }.value
        let full = try await Task.detached { () -> CGSize in
          let f = Facts.image(CGImageSourceCreateWithURL(url as CFURL, nil)!)
          return CGSize(width: f.width ?? 1, height: f.height ?? 1)
        }.value
        pixels = full; before = img
        width = String(Int(full.width)); height = String(Int(full.height))
        refresh()
      case .pdf:
        thumbs = try await Task.detached { try EditEngine.thumbnails(url) }.value
        arrangement = Array(thumbs.indices)
      case .video:
        duration = try await AVURLAsset(url: url).load(.duration).seconds
        end = duration; playhead = tool == .snapshot ? duration / 2 : 0
        let f = try await VideoEngine.facts(url)
        pixels = CGSize(width: f.width ?? 1, height: f.height ?? 1)
        showFrame(at: playhead)
        strip = await VideoEdit.strip(url, count: 10)
      case .audio:
        let r = try await Task.detached { try AudioEdit.peaks(url, count: 240) }.value
        peaks = r.peaks; duration = r.seconds; end = r.seconds
      default: break
      }
    } catch { problem = error.localizedDescription }
  }

  /// Re-renders the preview off the main thread; a newer change cancels an older render.
  func refresh() {
    guard isPicture, let before else { return }
    let e = previewEdit
    renderTask?.cancel()
    renderTask = Task {
      let r = await Task.detached(priority: .userInitiated) { Result { try EditEngine.render(e, before) } }.value
      guard !Task.isCancelled else { return }
      switch r {
      case .success(let img): after = img; problem = nil
      case .failure(let e): after = nil; problem = e.localizedDescription
      }
    }
  }

  func showFrame(at t: Double) {
    let url = urls[0]
    frameTask?.cancel()
    frameTask = Task {
      try? await Task.sleep(for: .milliseconds(40)) // a scrub sends many values: only the last one is decoded
      guard !Task.isCancelled, let img = try? await VideoEdit.frame(url, at: t, maxSize: 640) else { return }
      if !Task.isCancelled { before = img }
    }
  }

  func find() {
    boxes.removeAll(where: \.found)
    guard let before, findFaces || findText else { refresh(); return }
    let faces = findFaces, text = findText
    Task {
      let found = (try? await Task.detached { try EditEngine.detect(before, faces: faces, text: text) }.value) ?? []
      boxes += found.map { Box(rect: $0, found: true) }
      if found.isEmpty { problem = "Nothing found. Drag on the picture to add a box." }
      refresh()
    }
  }

  /// Ratio chips: the largest box of that shape, centred.
  func setRatio(_ r: Double?) {
    ratio = r
    guard let r else { crop = .full; return }
    let pr = Double(pixels.width / pixels.height)
    let w = min(1, r / pr), h = min(1, pr / r)
    crop = NRect(x: (1 - w) / 2, y: (1 - h) / 2, w: w, h: h)
  }

  func reset() {
    resize = .longEdge(1600); percent = 50; width = String(Int(pixels.width)); height = String(Int(pixels.height))
    crop = .full; ratio = nil; quarters = 0; flipH = false; flipV = false
    boxes = []; findFaces = false; findText = false; marks = []; background = .white; padding = 0.08
    arrangement = Array(thumbs.indices); removed = []; picked = []
    start = 0; end = duration; speed = 2; if tool == .snapshot { playhead = duration / 2; showFrame(at: playhead) }
    stop()
    refresh()
  }

  func play() {
    stop()
    guard let p = try? AVAudioPlayer(contentsOf: urls[0]) else { return }
    p.currentTime = start
    p.play()
    player = p
    let length = end - start
    DispatchQueue.main.asyncAfter(deadline: .now() + length) { [weak self, weak p] in
      MainActor.assumeIsolated { if let p, self?.player === p { self?.stop() } }
    }
  }
  func stop() { player?.stop(); player = nil }
}

// MARK: - Window

/// The editor's window: borderless glass card where the pill would be, movable by its background, takes the keyboard.
final class EditorPanel: NSPanel {
  override var canBecomeKey: Bool { true }

  convenience init<V: View>(center: NSPoint, view: V) {
    let host = NSHostingView(rootView: view)
    let size = host.fittingSize
    let screen = NSScreen.screens.first { $0.frame.contains(center) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
    let x = min(max(center.x - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
    let y = min(max(center.y - size.height / 2, screen.minY + 8), screen.maxY - size.height - 8)
    self.init(contentRect: NSRect(x: x, y: y, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    isOpaque = false; backgroundColor = .clear; hasShadow = true
    isMovableByWindowBackground = true
    isReleasedWhenClosed = false
    contentView = host
  }

  override func cancelOperation(_ sender: Any?) { close() }
}

// MARK: - Shell

struct EditorView: View {
  @Bindable var model: EditorModel
  let done: (Edit?) -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Image(systemName: model.tool.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Brand.sunText)
        Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
        Spacer()
        if model.isPicture && model.tool != .crop { // the crop box already shows before and after
          HStack(spacing: 2) {
            chip("Before", on: model.showBefore) { model.showBefore = true }
            chip("After", on: !model.showBefore) { model.showBefore = false }
          }
          .accessibilityElement(children: .contain).accessibilityLabel("Preview")
        }
        Button { done(nil) } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
          .buttonStyle(BrandButtonStyle(small: true)).accessibilityLabel("Close without saving")
      }
      content.frame(width: 572, height: 330)
      controls.frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 30)
      if let p = model.problem {
        Label(p, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Brand.amber).lineLimit(2)
      }
      HStack(spacing: 8) {
        Text(footer).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
        Spacer()
        Button("Reset") { model.reset() }.buttonStyle(BrandButtonStyle(small: true))
        Button("Cancel") { done(nil) }.buttonStyle(BrandButtonStyle(small: true)).keyboardShortcut(.cancelAction)
        Button(model.saveTitle) { model.stop(); done(model.edit) }
          .buttonStyle(BrandButtonStyle(prominent: true, small: true)).keyboardShortcut(.defaultAction).disabled(!model.canSave)
      }
    }
    .padding(16)
    .frame(width: 604)
    .chromeGlass(shape)
    .task { await model.load() }
    .onChange(of: model.previewEdit) { model.refresh() }
    .onDisappear { model.stop() }
  }

  private var title: String {
    let name = model.urls[0].lastPathComponent
    let verb = model.tool == .turn ? "Rotate or flip" : model.tool == .background ? "Add a background to" : model.tool.label
    return model.many ? "\(verb) \(model.urls.count) files" : "\(verb) \(name)"
  }

  private var footer: String {
    var parts: [String] = []
    if model.many { parts.append("\(model.urls.count) files · settings apply to all") }
    if model.tool == .redact && model.many && (model.findFaces || model.findText) { parts.append("faces and text are found in each file") }
    switch model.edit {
    case .resize(let r) where model.isPicture:
      let (w, h) = EditEngine.size(r, Int(model.pixels.width), Int(model.pixels.height))
      if case .iconSet = r { parts.append("16–1024 px PNGs + .icns") } else { parts.append("\(Int(model.pixels.width)) × \(Int(model.pixels.height)) → \(w) × \(h)") }
    case .crop(let c), .cropVideo(let c):
      parts.append("\(Int(c.w * model.pixels.width)) × \(Int(c.h * model.pixels.height)) px")
    case .trim(let a, let b): parts.append("Keeps \(Clock.text(a)) – \(Clock.text(b)) (\(Clock.text(b - a)))")
    case .speed(let x): parts.append("\(Clock.text(model.duration)) → \(Clock.text(model.duration / x))")
    case .snapshot(let t): parts.append("Frame at \(Clock.text(t))")
    case .pages(let p): parts.append("\(p.count) of \(model.thumbs.count) pages")
    case .extract(let p): parts.append(p.isEmpty ? "Click pages to pick them" : "\(p.count) page\(p.count == 1 ? "" : "s") → a new PDF")
    default: break
    }
    if parts.isEmpty { parts.append("Saved beside the original; the original is never changed") }
    return parts.joined(separator: " · ")
  }

  @ViewBuilder private var content: some View {
    switch model.tool {
    case .organize, .extract: PageGrid(model: model)
    case .trim where model.kind == .audio: Waveform(peaks: model.peaks, start: model.start / max(model.duration, 0.001), end: model.end / max(model.duration, 0.001))
    default:
      ZStack {
        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05))
        if let img = shown {
          Fitted(image: img) { size in overlay(size) }.padding(8)
        } else if model.problem == nil {
          ProgressView().controlSize(.small)
        }
      }
    }
  }

  /// The picture to show: the result, or (Before, crop, a video) the original.
  private var shown: CGImage? {
    if model.showBefore || model.tool == .crop || !model.isPicture { return model.before }
    return model.after ?? model.before
  }

  @ViewBuilder private func overlay(_ size: CGSize) -> some View {
    switch model.tool {
    case .crop: CropOverlay(model: model, size: size)
    case .redact where !model.showBefore: BoxOverlay(model: model, size: size)
    case .annotate where !model.showBefore: MarkOverlay(model: model, size: size)
    default: Color.clear
    }
  }

  @ViewBuilder private var controls: some View {
    switch model.tool {
    case .resize: ResizeControls(model: model)
    case .crop:
      HStack(spacing: 5) {
        Text("Shape").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        ForEach(Self.ratios, id: \.0) { name, r in chip(name, on: model.ratio == r) { model.setRatio(r) } }
      }
    case .turn:
      HStack(spacing: 6) {
        Button { model.quarters -= 1 } label: { Label("Left", systemImage: "rotate.left") }.buttonStyle(BrandButtonStyle(small: true))
        Button { model.quarters += 1 } label: { Label("Right", systemImage: "rotate.right") }.buttonStyle(BrandButtonStyle(small: true))
        chip("Flip ↔", on: model.flipH) { model.flipH.toggle() }
        chip("Flip ↕", on: model.flipV) { model.flipV.toggle() }
      }
    case .redact:
      HStack(spacing: 5) {
        chip("Find faces", on: model.findFaces) { model.findFaces.toggle(); model.find() }
        chip("Find text", on: model.findText) { model.findText.toggle(); model.find() }
        Divider().frame(height: 18)
        chip("Black", on: model.style == .black) { model.style = .black }
        chip("Blur", on: model.style == .blur) { model.style = .blur }
          .help("Blur is fine for faces. For passwords, card numbers or addresses use Black: it can't be undone.")
        Spacer()
        Text("Drag to add a box").font(.system(size: 11)).foregroundStyle(.secondary)
      }
    case .annotate: MarkControls(model: model)
    case .background:
      HStack(spacing: 6) {
        ForEach(Self.colours, id: \.0) { name, c in
          Button { model.background = c } label: {
            Circle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b))
              .overlay(Circle().strokeBorder(model.background == c ? Brand.sun : Color.primary.opacity(0.25), lineWidth: model.background == c ? 3 : 1))
              .frame(width: 24, height: 24)
          }
          .buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(model.background == c ? .isSelected : [])
        }
        Divider().frame(height: 18)
        Text("Padding").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        ValueTrack(value: $model.padding, range: 0...0.3, label: "Padding").frame(width: 150)
        Text("\(Int(model.padding * 100)) %").font(.system(size: 12)).monospacedDigit().frame(width: 34, alignment: .trailing)
      }
    case .organize:
      Text("Drag pages to reorder. × removes a page; click it again to bring it back.").font(.system(size: 12)).foregroundStyle(.secondary)
    case .extract:
      HStack(spacing: 6) {
        Text("Click the pages you want.").font(.system(size: 12)).foregroundStyle(.secondary)
        Button("All") { model.picked = Set(model.arrangement) }.buttonStyle(BrandButtonStyle(small: true))
        Button("None") { model.picked = [] }.buttonStyle(BrandButtonStyle(small: true))
      }
    case .trim:
      VStack(alignment: .leading, spacing: 6) {
        RangeTrack(model: model, range: true)
        if model.kind == .audio {
          Button { model.player == nil ? model.play() : model.stop() } label: {
            Label(model.player == nil ? "Play the part you keep" : "Stop", systemImage: model.player == nil ? "play.fill" : "stop.fill")
          }.buttonStyle(BrandButtonStyle(small: true))
        }
      }
    case .snapshot: RangeTrack(model: model, range: false)
    case .speed:
      HStack(spacing: 5) {
        Text("Speed").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        ForEach([0.5, 0.75, 1.25, 1.5, 2], id: \.self) { x in chip("\(x.formatted())×", on: model.speed == x) { model.speed = x } }
        Spacer()
        Text("Sound keeps its pitch").font(.system(size: 11)).foregroundStyle(.secondary)
      }
    default: EmptyView()
    }
  }

  static let ratios: [(String, Double?)] = [("Free", nil), ("1:1", 1), ("4:5", 0.8), ("3:2", 1.5), ("16:9", 16 / 9.0), ("9:16", 9 / 16.0)]
  static let colours: [(String, RGBA)] = [("White", .white), ("Black", .black), ("Sun", .sun), ("Sky", RGBA(0.86, 0.92, 1)),
                                          ("Leaf", RGBA(0.18, 0.62, 0.35)), ("Berry", RGBA(0.85, 0.23, 0.23)), ("Paper", RGBA(1, 0.98, 0.95))]
}

/// A capsule that shows whether it's on (our own: no system toggle, see the memory notes).
@MainActor func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
  Button(action: action) {
    Text(title).font(.system(size: 12, weight: .semibold))
      .foregroundStyle(on ? AnyShapeStyle(Brand.ink) : AnyShapeStyle(.primary))
      .padding(.horizontal, 10).frame(height: 24)
      .background(Capsule().fill(on ? AnyShapeStyle(Brand.sunGradient) : AnyShapeStyle(Color.primary.opacity(0.07))))
      .contentShape(Capsule())
  }
  .buttonStyle(.plain)
  .accessibilityAddTraits(on ? .isSelected : [])
}

enum Clock {
  static func text(_ s: Double) -> String {
    let s = max(0, s)
    return s < 60 ? String(format: "%.1f s", s) : String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
  }
}

/// A picture fitted into the space, with an overlay laid out in the picture's own frame.
struct Fitted<Overlay: View>: View {
  let image: CGImage
  @ViewBuilder var overlay: (CGSize) -> Overlay
  var body: some View {
    GeometryReader { g in
      let s = Self.fit(CGSize(width: image.width, height: image.height), in: g.size)
      ZStack {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: s.width, height: s.height)
        overlay(s).frame(width: s.width, height: s.height)
      }
      .frame(width: g.size.width, height: g.size.height)
    }
  }
  static func fit(_ a: CGSize, in b: CGSize) -> CGSize {
    let k = min(b.width / max(a.width, 1), b.height / max(a.height, 1))
    return CGSize(width: a.width * k, height: a.height * k)
  }
}

extension NRect {
  init(_ a: CGPoint, _ b: CGPoint, in s: CGSize) {
    self.init(x: a.x / s.width, y: a.y / s.height, w: (b.x - a.x) / s.width, h: (b.y - a.y) / s.height)
  }
  func frame(in s: CGSize) -> CGRect { CGRect(x: x * s.width, y: y * s.height, width: w * s.width, height: h * s.height) }
}

// MARK: - Picture overlays

/// The crop box: drag inside to move it, drag a corner to size it (keeps the chosen shape), drag outside to draw a new one.
struct CropOverlay: View {
  @Bindable var model: EditorModel
  let size: CGSize
  @State private var grab: NRect?

  var body: some View {
    let r = model.crop.frame(in: size)
    ZStack(alignment: .topLeading) {
      Hole(hole: r).fill(.black.opacity(0.45), style: FillStyle(eoFill: true))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3).onChanged { g in model.crop = shaped(NRect(g.startLocation, g.location, in: size)).standard })
      Rectangle().strokeBorder(Brand.sun, lineWidth: 2)
        .background(Color.white.opacity(0.001))
        .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
        .gesture(DragGesture().onChanged { g in
          let base = grab ?? model.crop; grab = base
          var n = base
          n.x = min(max(0, base.x + g.translation.width / size.width), 1 - base.w)
          n.y = min(max(0, base.y + g.translation.height / size.height), 1 - base.h)
          model.crop = n
        }.onEnded { _ in grab = nil })
        .accessibilityLabel("Crop area").accessibilityHint("Drag to move. Use the shape buttons to pick a ratio.")
      ForEach(0..<4, id: \.self) { corner in
        let p = CGPoint(x: corner % 2 == 0 ? r.minX : r.maxX, y: corner < 2 ? r.minY : r.maxY)
        let anchor = CGPoint(x: corner % 2 == 0 ? r.maxX : r.minX, y: corner < 2 ? r.maxY : r.minY)
        Circle().fill(Brand.sun).overlay(Circle().stroke(.white, lineWidth: 2)).frame(width: 14, height: 14)
          .position(p)
          .gesture(DragGesture().onChanged { g in model.crop = shaped(NRect(anchor, g.location, in: size)).standard })
          .accessibilityHidden(true)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
  }

  /// Keeps the chosen width ÷ height (in pixels) while dragging from an anchor.
  private func shaped(_ n: NRect) -> NRect {
    guard let ratio = model.ratio else { return n }
    let k = Double(model.pixels.width / model.pixels.height)
    var m = n
    m.h = (abs(n.w) * k / ratio) * (n.h < 0 ? -1 : 1)
    return m
  }
}

/// Everything but `hole` (even-odd fill), for the dimmed area outside the crop.
struct Hole: Shape {
  var hole: CGRect
  func path(in rect: CGRect) -> Path { var p = Path(rect); p.addRect(hole); return p }
}

/// Redact: boxes over the live result. Drag on the picture to add one, drag a box to move it, × removes it.
struct BoxOverlay: View {
  @Bindable var model: EditorModel
  let size: CGSize
  @State private var drawing: NRect?
  @State private var moving: (id: UUID, from: NRect)?

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.white.opacity(0.001)
        .gesture(DragGesture(minimumDistance: 3)
          .onChanged { g in drawing = NRect(g.startLocation, g.location, in: size).standard }
          .onEnded { _ in if let d = drawing, d.w > 0.005, d.h > 0.005 { model.boxes.append(.init(rect: d)) }; drawing = nil })
      ForEach(model.boxes) { b in
        let r = b.rect.frame(in: size)
        Rectangle().strokeBorder(b.found ? Brand.leaf : Brand.sun, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
          .background(Color.white.opacity(0.001))
          .frame(width: max(r.width, 6), height: max(r.height, 6)).offset(x: r.minX, y: r.minY)
          .gesture(DragGesture().onChanged { g in
            let from = moving?.id == b.id ? moving!.from : b.rect
            moving = (b.id, from)
            if let i = model.boxes.firstIndex(where: { $0.id == b.id }) {
              model.boxes[i].rect.x = from.x + g.translation.width / size.width
              model.boxes[i].rect.y = from.y + g.translation.height / size.height
            }
          }.onEnded { _ in moving = nil })
        Button { model.boxes.removeAll { $0.id == b.id } } label: {
          Image(systemName: "xmark.circle.fill").font(.system(size: 15)).symbolRenderingMode(.palette).foregroundStyle(.white, Brand.berry)
        }
        .buttonStyle(.plain).offset(x: r.maxX - 8, y: r.minY - 8)
        .accessibilityLabel("Remove this box")
      }
      if let d = drawing {
        let r = d.frame(in: size)
        Rectangle().strokeBorder(Brand.sun, lineWidth: 2).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
  }
}

/// Annotate: drag on the picture to draw the chosen mark (an arrow points where you let go).
struct MarkOverlay: View {
  @Bindable var model: EditorModel
  let size: CGSize
  @State private var drawing: NRect?

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.white.opacity(0.001)
        .gesture(DragGesture(minimumDistance: 2)
          .onChanged { g in drawing = NRect(g.startLocation, g.location, in: size) }
          .onEnded { _ in
            guard var d = drawing else { return }
            drawing = nil
            if model.markKind != .arrow { d = d.standard }
            if model.markKind == .text { d.h = max(d.h, 0.06); d.w = max(d.w, 0.2) }
            guard abs(d.w) + abs(d.h) > 0.01 else { return }
            model.marks.append(Mark(kind: model.markKind, rect: d, text: model.markKind == .text ? "Text" : "", color: model.markColor))
          })
      if let d = drawing {
        let r = (model.markKind == .arrow ? d : d.standard).frame(in: size)
        if model.markKind == .arrow {
          Path { p in p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + r.width, y: r.minY + r.height)) }
            .stroke(Brand.sun, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
        } else {
          Rectangle().strokeBorder(Brand.sun, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
            .frame(width: abs(r.width), height: abs(r.height)).offset(x: r.minX, y: r.minY)
        }
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
  }
}

struct MarkControls: View {
  @Bindable var model: EditorModel
  var body: some View {
    HStack(spacing: 5) {
      ForEach(Mark.Kind.allCases, id: \.self) { k in chip(k.rawValue.capitalized, on: model.markKind == k) { model.markKind = k } }
      Divider().frame(height: 18)
      ForEach([("Red", RGBA.red), ("Sun", RGBA.sun), ("White", RGBA.white), ("Black", RGBA.black)], id: \.0) { name, c in
        Button { model.markColor = c } label: {
          Circle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b))
            .overlay(Circle().strokeBorder(model.markColor == c ? Brand.sun : Color.primary.opacity(0.25), lineWidth: model.markColor == c ? 3 : 1))
            .frame(width: 20, height: 20)
        }.buttonStyle(.plain).accessibilityLabel(name)
      }
      if let i = model.marks.lastIndex(where: { $0.kind == .text }) {
        TextField("Text", text: $model.marks[i].text).textFieldStyle(.roundedBorder).font(.system(size: 12)).frame(width: 110)
          .accessibilityLabel("Text of the last label")
      }
      Spacer()
      Button("Undo") { _ = model.marks.popLast() }.buttonStyle(BrandButtonStyle(small: true)).disabled(model.marks.isEmpty)
    }
  }
}

struct ResizeControls: View {
  @Bindable var model: EditorModel
  var body: some View {
    HStack(spacing: 5) {
      chip("Web 1600", on: model.resize == .longEdge(1600)) { model.resize = .longEdge(1600) }
      chip("Social 1080", on: model.resize == .longEdge(1080)) { model.resize = .longEdge(1080) }
      chip("Icon set", on: model.resize == .iconSet) { model.resize = .iconSet }
      chip("Percent", on: isPercent) { model.resize = .percent(model.percent) }
      chip("Pixels", on: isSize) { model.resize = .size(Int(model.width) ?? 0, Int(model.height) ?? 0) }
      if isPercent {
        ValueTrack(value: $model.percent, range: 5...200, step: 5, label: "Percent").frame(width: 130)
        Text("\(Int(model.percent)) %").font(.system(size: 12)).monospacedDigit().frame(width: 40, alignment: .trailing)
      }
      if isSize {
        TextField("W", text: $model.width).textFieldStyle(.roundedBorder).frame(width: 58).accessibilityLabel("Width in pixels")
          .onChange(of: model.width) { keepShape(width: true) }
        Text("×").foregroundStyle(.secondary)
        TextField("H", text: $model.height).textFieldStyle(.roundedBorder).frame(width: 58).accessibilityLabel("Height in pixels")
          .onChange(of: model.height) { keepShape(width: false) }
      }
    }
    .font(.system(size: 12))
  }
  private var isPercent: Bool { if case .percent = model.resize { true } else { false } }
  private var isSize: Bool { if case .size = model.resize { true } else { false } }
  @State private var syncing = false
  /// Pixels keep the picture's shape: typing one side fills in the other.
  private func keepShape(width: Bool) {
    guard !syncing, let w = Double(model.width), let h = Double(model.height) else { return }
    syncing = true; defer { syncing = false }
    let k = model.pixels.width / model.pixels.height
    if width { model.height = String(Int((w / k).rounded())) } else { model.width = String(Int((h * k).rounded())) }
    model.resize = .size(Int(model.width) ?? 0, Int(model.height) ?? 0)
  }
}

// MARK: - Tracks (our own: a shape and a drag, no system slider)

struct ValueTrack: View {
  @Binding var value: Double
  let range: ClosedRange<Double>
  var step: Double = 0.01
  let label: String
  var body: some View {
    GeometryReader { g in
      let f = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
      ZStack(alignment: .leading) {
        Capsule().fill(Color.primary.opacity(0.12)).frame(height: 4)
        Capsule().fill(Brand.sunGradient).frame(width: max(4, f * g.size.width), height: 4)
        Circle().fill(.white).overlay(Circle().stroke(Brand.sun, lineWidth: 2)).frame(width: 14, height: 14)
          .offset(x: f * (g.size.width - 14))
      }
      .frame(height: g.size.height)
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0).onChanged { d in
        let x = min(max(0, d.location.x / g.size.width), 1)
        value = ((range.lowerBound + x * (range.upperBound - range.lowerBound)) / step).rounded() * step
      })
    }
    .frame(height: 20)
    .accessibilityElement().accessibilityLabel(label).accessibilityValue(String(format: "%.0f", value * (step < 1 ? 100 : 1)))
    .accessibilityAdjustableAction { d in
      value = min(range.upperBound, max(range.lowerBound, value + (d == .increment ? 1 : -1) * max(step, (range.upperBound - range.lowerBound) / 20)))
    }
  }
}

/// Trim (two handles) or Snapshot (one), over the video's film strip or a plain track.
struct RangeTrack: View {
  @Bindable var model: EditorModel
  let range: Bool

  var body: some View {
    GeometryReader { g in
      let d = max(model.duration, 0.001), w = g.size.width
      let a = (range ? model.start : model.playhead) / d * w, b = model.end / d * w
      ZStack(alignment: .leading) {
        HStack(spacing: 0) {
          ForEach(Array(model.strip.enumerated()), id: \.offset) { _, img in
            Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill).frame(width: w / CGFloat(max(model.strip.count, 1)), height: 40).clipped()
          }
        }
        .frame(width: w, height: 40, alignment: .leading)
        .background(Color.primary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        if range {
          Rectangle().fill(.black.opacity(0.5)).frame(width: max(0, a), height: 40)
          Rectangle().fill(.black.opacity(0.5)).frame(width: max(0, w - b), height: 40).offset(x: b)
          Rectangle().strokeBorder(Brand.sun, lineWidth: 2).frame(width: max(2, b - a), height: 40).offset(x: a)
          handle(x: a, w: w) { model.start = min($0, model.end - 0.1); if model.isVideo { model.showFrame(at: model.start) } }
            .accessibilityLabel("Start").accessibilityValue(Clock.text(model.start))
            .accessibilityAdjustableAction { model.start = max(0, min(model.end - 0.1, model.start + ($0 == .increment ? 0.5 : -0.5))) }
          handle(x: b, w: w) { model.end = max($0, model.start + 0.1); if model.isVideo { model.showFrame(at: model.end) } }
            .accessibilityLabel("End").accessibilityValue(Clock.text(model.end))
            .accessibilityAdjustableAction { model.end = min(model.duration, max(model.start + 0.1, model.end + ($0 == .increment ? 0.5 : -0.5))) }
        } else {
          handle(x: a, w: w) { model.playhead = $0; model.showFrame(at: $0) }
            .accessibilityLabel("Frame").accessibilityValue(Clock.text(model.playhead))
            .accessibilityAdjustableAction { model.playhead = min(model.duration, max(0, model.playhead + ($0 == .increment ? 0.5 : -0.5))); model.showFrame(at: model.playhead) }
        }
      }
      .coordinateSpace(.named("track"))
    }
    .frame(height: 44)
  }

  private func handle(x: CGFloat, w: CGFloat, set: @escaping (Double) -> Void) -> some View {
    Capsule().fill(Brand.sunGradient).overlay(Capsule().stroke(.white, lineWidth: 1.5))
      .frame(width: 12, height: 48).offset(x: x - 6)
      .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("track")).onChanged { g in
        set(min(max(0, g.location.x / w), 1) * model.duration)
      })
      .accessibilityElement()
  }
}

/// The audio Trim editor's picture: peak bars, the kept part in sun colour.
struct Waveform: View {
  let peaks: [Float]
  let start: Double, end: Double
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05))
      Bars(peaks: peaks, from: 0, to: 1).fill(Color.primary.opacity(0.25)).padding(16)
      Bars(peaks: peaks, from: start, to: end).fill(Brand.sunGradient).padding(16)
    }
    .accessibilityElement().accessibilityLabel("Waveform")
  }
  struct Bars: Shape {
    let peaks: [Float]
    let from: Double, to: Double
    func path(in r: CGRect) -> Path {
      var p = Path()
      guard !peaks.isEmpty else { return p }
      let step = r.width / CGFloat(peaks.count)
      for (i, v) in peaks.enumerated() {
        let f = Double(i) / Double(peaks.count)
        guard f >= from, f <= to else { continue }
        let h = max(2, CGFloat(v) * r.height)
        p.addRoundedRect(in: CGRect(x: r.minX + CGFloat(i) * step, y: r.midY - h / 2, width: max(1, step * 0.6), height: h), cornerSize: CGSize(width: 1, height: 1))
      }
      return p
    }
  }
}

// MARK: - PDF pages

/// Organize (drag to reorder, × to remove) and Extract (click to pick).
struct PageGrid: View {
  @Bindable var model: EditorModel
  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 12) {
        ForEach(Array(model.arrangement.enumerated()), id: \.element) { pos, page in tile(page, pos) }
      }
      .padding(12)
    }
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
  }

  private func tile(_ page: Int, _ pos: Int) -> some View {
    let removed = model.removed.contains(page), picked = model.picked.contains(page)
    let on = model.tool == .extract ? picked : !removed
    return VStack(spacing: 4) {
      ZStack(alignment: .topTrailing) {
        if model.thumbs.indices.contains(page) {
          Image(decorative: model.thumbs[page], scale: 1).resizable().aspectRatio(contentMode: .fit)
            .frame(height: 120).background(.white).shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(picked ? Brand.sun : .clear, lineWidth: 3))
            .opacity(on || model.tool == .extract ? 1 : 0.3)
        }
        if model.tool == .organize {
          Button { if removed { model.removed.remove(page) } else { model.removed.insert(page) } } label: {
            Image(systemName: removed ? "arrow.uturn.backward.circle.fill" : "xmark.circle.fill").font(.system(size: 17))
              .symbolRenderingMode(.palette).foregroundStyle(.white, removed ? Brand.leaf : Brand.berry)
          }.buttonStyle(.plain).offset(x: 6, y: -6)
        } else if picked {
          Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).symbolRenderingMode(.palette).foregroundStyle(Brand.ink, Brand.sun).offset(x: 6, y: -6)
        }
      }
      Text("\(page + 1)").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
    }
    .contentShape(Rectangle())
    .onTapGesture { if model.tool == .extract { if picked { model.picked.remove(page) } else { model.picked.insert(page) } } }
    .draggable(String(page)) { Text("Page \(page + 1)").padding(6) }
    .dropDestination(for: String.self) { items, _ in
      guard model.tool == .organize, let moved = items.first.flatMap(Int.init), let from = model.arrangement.firstIndex(of: moved), moved != page else { return false }
      model.arrangement.remove(at: from)
      model.arrangement.insert(moved, at: model.arrangement.firstIndex(of: page).map { from < pos ? $0 + 1 : $0 } ?? model.arrangement.count)
      return true
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Page \(page + 1)\(model.tool == .organize && removed ? ", removed" : "")\(picked ? ", picked" : "")")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(named: "Move earlier") { move(page, by: -1) }
    .accessibilityAction(named: "Move later") { move(page, by: 1) }
    .accessibilityAction(named: model.tool == .extract ? (picked ? "Unpick" : "Pick") : (removed ? "Bring back" : "Remove")) {
      if model.tool == .extract { if picked { model.picked.remove(page) } else { model.picked.insert(page) } }
      else if removed { model.removed.remove(page) } else { model.removed.insert(page) }
    }
  }

  private func move(_ page: Int, by d: Int) {
    guard let i = model.arrangement.firstIndex(of: page), model.arrangement.indices.contains(i + d) else { return }
    model.arrangement.swapAt(i, i + d)
  }
}
