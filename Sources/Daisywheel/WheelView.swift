import AppKit
import DaisywheelCore
import SwiftUI

/// Glass for floating chrome. Reduce Transparency → solid. Offscreen snapshots can't render glass (it is composited
/// by the window server), so they get a frosted fill instead.
struct ChromeGlass<S: Shape>: ViewModifier {
  let shape: S
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var scheme
  @Environment(\.flatGlass) private var flat
  func body(content: Content) -> some View {
    if reduceTransparency {
      content.background(Color(nsColor: .windowBackgroundColor), in: shape)
        .overlay(shape.stroke(Color.primary.opacity(0.15), lineWidth: 1))
    } else if Snapshot.active || flat {
      // The shadow belongs to the shape only: on the content it outlined every translucent button too.
      content.background {
        shape.fill(scheme == .dark ? Color(white: 0.16).opacity(0.86) : Color(white: 0.985).opacity(0.82))
          .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.14), radius: 16, y: 6)
      }
      .overlay(shape.stroke(scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.9), lineWidth: 1))
    } else {
      content.glassEffect(.regular, in: shape)
    }
  }
}

extension View {
  func chromeGlass<S: Shape>(_ shape: S) -> some View { modifier(ChromeGlass(shape: shape)) }
  @ViewBuilder func glassID(_ ns: Namespace.ID?) -> some View {
    if let ns { glassEffectID("shape", in: ns) } else { self }
  }
}

/// One floating surface that is either the wheel or the pill, so a drop morphs one into the other (glassEffectID).
struct WheelRoot: View {
  let model: WheelModel
  weak var panel: WheelPanel?
  @Namespace private var ns
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    // The wheel stays OUT of the GlassEffectContainer: inside one, live Liquid Glass is composited above the
    // petals and blurs them (offscreen snapshots don't show it). Only the pill uses the container.
    Group {
      if model.mode == .wheel { WheelFace(model: model, glassNS: nil) }
    }
    .frame(width: WheelPanel.size, height: WheelPanel.size)
    .overlay {
    GlassEffectContainer {
      switch model.mode {
      case .wheel:
        EmptyView()
      case .pill:
        PillView(model: model, glassNS: ns)
          .scaleEffect(model.open || reduceMotion ? 1 : 0.7) // grows from the drop point; Reduce Motion = fade only
          .opacity(model.open ? 1 : 0)
          .frame(maxHeight: .infinity, alignment: model.pillAtTop ? .top : .center)
          .padding(.top, model.pillAtTop ? 8 : 0)
      case .hidden:
        EmptyView()
      }
    }
    .frame(width: WheelPanel.size, height: WheelPanel.size)
    }
  }
}

/// The wheel: a caption chip above (what you're dragging, or what the hovered petal does + its size estimate),
/// the petals around a calm sun hub (the drag image covers the centre, so no text lives there),
/// and the mode switcher below (Convert · Tools · Actions, morphing on Tab).
struct WheelFace: View {
  let model: WheelModel
  /// Demo/snapshot control: a fixed bloom 0…1 instead of the live spring.
  var bloom: Double?
  /// The disc carries the glass ID the pill shares, so a drop morphs the disc into the pill.
  var glassNS: Namespace.ID?
  static let inner: CGFloat = 52, outer: CGFloat = 150
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast

  var geometry: WheelGeometry { WheelGeometry(count: model.slots, inner: Self.inner, outer: Self.outer) }

  var body: some View {
    let g = geometry, side = (Self.outer + 14) * 2
    // The wheel's centre is exactly the panel centre (hit-testing relies on it); caption and switcher are overlays.
    ZStack {
      ZStack {
        // Full ring: one glass disc drawn BEHIND the petals. Live Liquid Glass composites a sibling glass view above
        // the other views in a GlassEffectContainer, which blurred every petal;
        // as a background it stays underneath. Few petals fan out over the top with no disc (never a mostly empty disc).
        ForEach(petalKeys, id: \.self) { key in
          let i = key.index
          Petal(model: model, geometry: g, index: i, side: side)
            .modifier(PetalBloom(p: bloom.map { DaisyMark.stagger($0, i, model.slots) } ?? (model.open ? 1 : 0)))
            .animation(bloom == nil ? (model.open ? Motion.resolve(Motion.open).delay(0.022 * Double(i)) : Motion.resolve(Motion.close)) : nil,
                       value: model.open)
            .transition(bloom != nil ? .identity : .asymmetric( // demos bloom by time, not by transition
              insertion: .modifier(active: PetalBloom(p: 0), identity: PetalBloom(p: 1))
                .animation(Motion.resolve(Motion.open).delay(0.025 * Double(i))),
              removal: .opacity.animation(Motion.resolve(Motion.close))))
        }

        Hub(model: model)
          .frame(width: (Self.inner - 4) * 2, height: (Self.inner - 4) * 2)
          .scaleEffect(reduceMotion ? 1 : 0.4 + 0.6 * progress(0))
          .opacity(progress(0))
      }
      .frame(width: side, height: side)
      .background {
        Color.clear.frame(width: (Self.outer + 10) * 2, height: (Self.outer + 10) * 2)
          .chromeGlass(Circle())
          .glassID(glassNS)
          .scaleEffect(reduceMotion ? 1 : 0.6 + 0.4 * progress(0))
          .opacity(g.isFan ? 0 : progress(0))
      }
      .animation(bloom == nil ? Motion.resolve(Motion.open) : nil, value: model.open)
    }
    .frame(width: WheelPanel.size, height: WheelPanel.size)
    .overlay(alignment: .top) {
      Caption(model: model).padding(.top, 2)
        .opacity(progress(0))
        .animation(bloom == nil ? Motion.resolve(Motion.open).delay(0.06) : nil, value: model.open)
    }
    .overlay(alignment: .bottom) {
      ModeSwitcher(model: model).padding(.bottom, 2)
        .offset(y: g.isFan ? -(Self.outer - Self.inner - 20) : 0) // a fan leaves the bottom empty: tuck the switcher under the hub
        .opacity(progress(0))
        .animation(bloom == nil ? Motion.resolve(Motion.open).delay(0.08) : nil, value: model.open)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(model.current?.kind.title ?? "Convert") wheel. Drop on a choice. Tab for the next wheel, Escape to cancel.")
  }

  struct Key: Hashable { var page: Int; var ring: Int; var index: Int }
  /// Keys change with the page, so Tab replaces every petal and each blooms in on its own delay.
  var petalKeys: [Key] { (0..<model.items.count).map { Key(page: model.page, ring: model.ring, index: $0) } }

  func progress(_ i: Int) -> Double { bloom.map { min(1, $0 * 2.5) } ?? (model.open ? 1 : 0) }
}

/// Bloom in: petals grow out from the centre with a small swirl. Reduce Motion: fade only.
struct PetalBloom: ViewModifier {
  var p: Double
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  func body(content: Content) -> some View {
    content
      .scaleEffect(reduceMotion ? 1 : 0.35 + 0.65 * p)
      .rotationEffect(.degrees(reduceMotion ? 0 : -28 * (1 - p)))
      .opacity(min(1, max(0, p)))
  }
}

struct Petal: View {
  let model: WheelModel
  let geometry: WheelGeometry
  let index: Int
  let side: CGFloat
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let on = model.enabled(index), hot = model.highlighted == index
    let c = geometry.labelCentre(of: index), a = geometry.angle(of: index)
    let lift: CGFloat = hot && !reduceMotion ? 7 : 0
    let shape = PetalShape(geometry: geometry, index: index)
    ZStack {
      // The sun fill fades in as its own layer: animating a fill from a colour to a gradient made macOS 26
      // allocate ~160 MB of graphics memory on every hover (memory probe, 2026-11-27).
      shape
        .fill(fill)
        .overlay(shape.fill(Brand.sunGradient).opacity(hot ? 1 : 0))
        .shadow(color: hot ? Color(hex: 0xF0A020).opacity(0.45) : .black.opacity(scheme == .dark ? 0.35 : 0.13),
                radius: hot ? 10 : 4, y: hot ? 3 : 1.5)
        .overlay(shape.stroke(hot ? Color.white.opacity(0.5) : (contrast == .increased ? Color.primary.opacity(0.6) : Brand.petalEdge),
                              lineWidth: contrast == .increased ? 1.5 : 1))
      if let item = model.item(index) {
        PetalLabel(item: item, hot: hot)
          .position(x: side / 2 + c.x, y: side / 2 - c.y)
      }
    }
    .frame(width: side, height: side)
    .opacity(on ? 1 : 0.42)
    .scaleEffect(hot && !reduceMotion ? 1.045 : 1, anchor: UnitPoint(x: 0.5 + c.x / side, y: 0.5 - c.y / side))
    .offset(x: lift * sin(a), y: -lift * cos(a))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(model.spoken(index))
    .accessibilityAddTraits(on ? .isButton : [])
    .accessibilityAction { // VoiceOver: choose this petal (click / keyboard wheel only; a drag picks by dropping)
      if model.interactive, let panel = (NSApp.delegate as? AppDelegate)?.panel, panel.model === model { panel.pick(index) }
    }
  }

  var fill: LinearGradient {
    scheme == .dark
      ? LinearGradient(colors: [Color(hex: 0x4A4C57), Color(hex: 0x33353E)], startPoint: .top, endPoint: .bottom)
      : LinearGradient(colors: [.white, Color(hex: 0xFFF8EA)], startPoint: .top, endPoint: .bottom)
  }
}

struct PetalLabel: View {
  let item: WheelItem
  var hot = false
  var body: some View {
    VStack(spacing: 3) {
      Image(systemName: item.symbol).font(.system(size: 13, weight: .semibold))
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(hot ? AnyShapeStyle(Brand.ink) : AnyShapeStyle(Brand.sunText))
      Text(item.shortLabel).font(Brand.Font.petal).lineLimit(1).minimumScaleFactor(0.75)
        .foregroundStyle(hot ? AnyShapeStyle(Brand.ink) : AnyShapeStyle(.primary))
    }
    .frame(width: 66)
  }
}

extension WheelItem {
  var symbol: String {
    switch self {
    case .convert(let o): o.symbol; case .tool(let t): t.symbol; case .action(let a): a.symbol; case .recipe: "list.bullet.rectangle"
    case .more: "ellipsis"; case .back: "arrow.uturn.backward"
    }
  }
  var shortLabel: String { self == .more ? "More" : label }
  /// The caption line while hovered: says what dropping here does.
  var caption: String {
    switch self {
    case .convert(let o): "Save as \(o.label)"
    case .tool(let t):
      switch t {
      case .stripLocation: "Copy without location"
      case .stripMetadata: "Copy without photo info"
      case .smaller: "Smaller copy"
      case .smallest: "Smallest copy"
      case .share: "1080p (for sharing): smaller copy to send"
      case .merge: "Merge into one PDF"
      case .split: "One PDF per page"
      case .rotate: "Turn pages 90°"
      case .removeBackground: "Cut out the subject (transparent PNG)"
      case .copyText: "Copy the words in it"
      case .resize: "Resize…"; case .crop: "Crop…"; case .turn: "Rotate or flip…"; case .redact: "Hide faces and text…"
      case .annotate: "Draw arrows, boxes, text…"; case .background: "Add a background colour…"
      case .organize: "Reorder or delete pages…"; case .extract: "Pick pages for a new PDF…"
      case .trim: "Trim…"; case .speed: "Change speed…"; case .mute: "Copy without sound"; case .snapshot: "Save a frame as PNG…"
      case .normalize: "Even out loudness (−16 LUFS)"; case .channels: "Mono ↔ stereo"
      default: "Fit under \(t.target! / 1_000_000) MB"
      }
    case .recipe(let r): r.summary
    case .action(let a): a.spoken
    case .more: "Rest here for more"
    case .back: "Rest here to go back"
    }
  }
}

/// The centre: a calm sun with the mode's glyph. The drag image sits on top of it, so nothing to read here.
struct Hub: View {
  let model: WheelModel
  var body: some View {
    ZStack {
      SunCentre()
      Image(systemName: model.current?.kind.symbol ?? "arrow.triangle.2.circlepath")
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(Brand.ink.opacity(0.55))
        .contentTransition(.opacity)
    }
    .overlay(Circle().stroke(.white.opacity(0.55), lineWidth: 1.5))
    .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
    .accessibilityHidden(true)
  }
}

extension WheelKind {
  var symbol: String {
    switch self { case .convert: "arrow.triangle.2.circlepath"; case .tools: "wand.and.stars"; case .actions: "bolt.fill" }
  }
}

/// Above the wheel, where the drag image can't hide it: what you're dragging, or what the hovered petal does.
struct Caption: View {
  let model: WheelModel
  var body: some View {
    HStack(spacing: 7) {
      Image(systemName: model.captionSymbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Brand.sunText)
      Text(model.captionTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
      if let d = model.captionDetail {
        Text(d).font(.system(size: 13, weight: .medium)).monospacedDigit()
          .foregroundStyle(model.highlighted == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Brand.sunText))
      }
    }
    .padding(.horizontal, 14).frame(height: 30)
    .fixedSize()
    .chromeGlass(Capsule())
    // No animation here: animating the chip's text and width on hover made macOS 26 allocate ~160 MB of
    // graphics memory every time (memory probe, 2026-11-27). It updates instantly instead.
    .accessibilityElement(children: .combine)
  }
}

/// Convert · Tools · Actions, with a sun capsule that slides to the active one when Tab flips the wheel.
struct ModeSwitcher: View {
  let model: WheelModel
  @Namespace private var ns
  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 2) {
        ForEach(Array(model.pages.enumerated()), id: \.offset) { i, p in
          let on = i == model.page
          Text(p.kind.title)
            .font(.system(size: 11.5, weight: on ? .bold : .medium))
            .foregroundStyle(on ? AnyShapeStyle(Brand.ink) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 10).frame(height: 22)
            .background { if on { Capsule().fill(Brand.sunGradient).matchedGeometryEffect(id: "on", in: ns) } }
        }
      }
      .padding(3)
      .chromeGlass(Capsule())
      if model.interactive {
        // Opened from Finder, a Service or the Shelf: the keys work (arrows, 1–8, Return).
        HStack(spacing: 4) {
          ForEach(["←", "→", "1–8", "return"], id: \.self) { k in
            Text(k).font(.system(size: 10, weight: .semibold)).padding(.horizontal, 5).frame(height: 16)
              .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.6)))
          }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8).frame(height: 28)
        .chromeGlass(Capsule())
      } else if model.showHint && model.pages.count > 1 {
        HStack(spacing: 4) {
          Text("tab").font(.system(size: 10, weight: .semibold)).padding(.horizontal, 5).frame(height: 16)
            .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.6)))
          Text("or scroll").font(.system(size: 11))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8).frame(height: 28)
        .chromeGlass(Capsule())
      }
    }
    .opacity(model.pages.count > 1 || model.showHint || model.interactive ? 1 : 0)
    .animation(Motion.resolve(Motion.content), value: model.page)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Wheel \(model.page + 1) of \(model.pages.count): \(model.current?.kind.title ?? ""). Tab for the next." + (model.interactive ? " Arrow keys move, 1 to 8 pick, Return runs." : ""))
  }
}

// MARK: - Pill

struct PillView: View {
  let model: WheelModel
  var glassNS: Namespace.ID?
  /// Demos: draw the ✓ by time instead of animating it.
  var badgeProgress: Double?
  var pill: Pill { model.pill }

  /// Result buttons ignore clicks for 0.4 s after Stop leaves: a late click on Stop opened Share….
  func settled(_ action: () -> Void) { if Date().timeIntervalSince(model.stopGone) > 0.4 { action() } }

  var body: some View {
    let tint: Color? = switch pill.phase { case .partial: Brand.amber; case .failed: Brand.berry; default: nil }
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    HStack(alignment: .top, spacing: 12) {
      StatusBadge(phase: pill.phase, doneProgress: badgeProgress).frame(width: 34, height: 34)
      VStack(alignment: .leading, spacing: 3) {
        Text(pill.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
          .contentTransition(.opacity)
        ForEach(Array(pill.lines.prefix(3).enumerated()), id: \.offset) { _, line in
          Text(line).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        if pill.allowHere || pill.canShow || pill.canUndo || pill.canShare || pill.canStop {
          HStack(spacing: 6) {
            if pill.canStop {
              Button { app?.stopAll() } label: { Label("Stop", systemImage: "stop.fill") }
                .buttonStyle(BrandButtonStyle(small: true)).accessibilityLabel("Stop: skip the files not done yet")
            }
            if pill.allowHere {
              Button { settled { app?.allowHere() } } label: { Label("Allow Saving Here…", systemImage: "folder.badge.plus") }
                .buttonStyle(BrandButtonStyle(prominent: true, small: true))
            }
            if pill.canShare {
              Button { settled { app?.shareLast() } } label: { Label("Share…", systemImage: "square.and.arrow.up") }
                .buttonStyle(BrandButtonStyle(small: true)).accessibilityLabel("Share the new file")
                .background(GeometryReader { g in Color.clear.onAppear { model.shareAnchor = g.frame(in: .global) } })
            }
            if pill.canShow {
              Button { settled { app?.showLast() } } label: { Label("Show", systemImage: "magnifyingglass") }
                .buttonStyle(BrandButtonStyle(small: true)).accessibilityLabel("Show in Finder")
            }
            if pill.canUndo {
              Button { settled { app?.undoLast() } } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .buttonStyle(BrandButtonStyle(small: true)).accessibilityLabel("Undo: move the new files to the Trash")
            }
          }
          .labelStyle(.titleAndIcon)
          .fixedSize()
          .padding(.top, 5)
        }
      }
      .frame(minWidth: 150, maxWidth: 290, alignment: .leading)
      Button { app?.dismissPill() } label: {
        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
          .frame(width: 20, height: 20).background(Circle().fill(Color.primary.opacity(0.08)))
      }
      .buttonStyle(.plain).accessibilityLabel("Close")
    }
    .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 11)
    .background { if let tint { shape.fill(tint.opacity(0.1)) } }
    .overlay { if let tint { shape.strokeBorder(tint.opacity(0.55), lineWidth: 1) } }
    .chromeGlass(shape)
    .glassID(glassNS)
    .frame(maxWidth: WheelPanel.size - 12)
    .accessibilityElement(children: .contain)
  }

  var app: AppDelegate? { NSApp.delegate as? AppDelegate }
}

/// Progress ring → ✓: the ring fills, a leaf-green disc grows into it and the tick draws on (Motion.success).
/// Amber ! for partial, berry × for failed. Never colour alone: every state has its own glyph.
struct StatusBadge: View {
  let phase: Pill.Phase
  var doneProgress: Double?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let done = phase == .done
    let d = doneProgress.map { DaisyMark.ease($0) } ?? (done ? 1 : (reduceMotion ? 1 : 0))
    ZStack {
      Circle().stroke(Color.primary.opacity(0.1), lineWidth: 3.5)
      switch phase {
      case .working(let f):
        Circle().trim(from: 0, to: f ?? 0.22)
          .stroke(AngularGradient(colors: [Color(hex: 0xFFD45A), Color(hex: 0xF29A16)], center: .center),
                  style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
          .rotationEffect(.degrees(-90))
        if let f {
          // No .numericText() / .symbolEffect transitions: on macOS 26 each one costs ~150 MB of graphics memory.
          Text("\(Int(f * 100))").font(.system(size: 10, weight: .bold, design: .rounded)).monospacedDigit()
        }
      case .partial, .failed:
        Circle().fill(phase == .partial ? Brand.amber : Brand.berry)
        Image(systemName: phase == .partial ? "exclamationmark" : "xmark").font(.system(size: 15, weight: .heavy)).foregroundStyle(.white)
      case .done:
        EmptyView()
      }
      Circle().fill(Brand.leaf)
        .scaleEffect(done ? 0.2 + 0.8 * d : (reduceMotion ? 1 : 0.2))
        .opacity(done ? min(1, d * 3) : 0)
      Tick().trim(from: 0, to: done ? min(1, max(0, (d - 0.3) / 0.7)) : 0)
        .stroke(.white, style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
        .padding(10)
        .opacity(done ? 1 : 0)
    }
    .animation(doneProgress != nil ? nil : (reduceMotion ? Motion.fade : Motion.success), value: done)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
  }

  var label: String {
    switch phase {
    case .working(let f): f.map { "\(Int($0 * 100)) percent" } ?? "Working"
    case .done: "Done"; case .partial: "Some files failed"; case .failed: "Failed"
    }
  }
}

struct Tick: Shape {
  func path(in r: CGRect) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: r.minX, y: r.midY + r.height * 0.02))
    p.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.maxY - r.height * 0.12))
    p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.14))
    return p
  }
}
