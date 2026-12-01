import AppKit
import DaisywheelCore
import SwiftUI

extension EnvironmentValues {
  /// The tour window is on screen, uncovered and frontmost. Demos play only then.
  @Entry var demoVisible = true
  /// Snapshots and loop exports: render demos at this time instead of playing them.
  @Entry var demoTime: Double?
  /// Demo wheels and pills (tour, Settings preview) use a frosted fill instead of live Liquid Glass: fading glass
  /// in and out made macOS 26 allocate ~160 MB of graphics memory (memory probe, 2026-11-27).
  @Entry var flatGlass = false
}

/// Plays a demo, a pure function of time, on a continuous loop while the tour window is visible and frontmost.
/// Hidden, covered or minimised: no clock runs at all (a still frame). Low Power Mode: 30 fps.
/// Reduce Motion: a slow storyboard of key frames that cross-fade, still looping.
struct DemoClock<Content: View>: View {
  let duration: Double
  let keyframes: [Double]
  @ViewBuilder let content: (Double) -> Content
  @Environment(\.demoVisible) private var visible
  @Environment(\.demoTime) private var fixed
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var start = Date()

  var body: some View {
    Group {
      if let fixed {
        content(fixed.truncatingRemainder(dividingBy: duration))
      } else if !visible {
        content(keyframes.last ?? 0)
      } else if reduceMotion {
        TimelineView(.periodic(from: start, by: 1.8)) { ctx in
          let i = Int(ctx.date.timeIntervalSince(start) / 1.8) % keyframes.count
          ZStack { content(keyframes[i]).id(i).transition(.opacity) }
            .animation(.easeInOut(duration: 0.6), value: i)
        }
      } else {
        TimelineView(.animation(minimumInterval: ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 / 30 : 1 / 60)) { ctx in
          content(ctx.date.timeIntervalSince(start).truncatingRemainder(dividingBy: duration))
        }
      }
    }
    .onChange(of: visible) { _, v in if v { start = Date() } }
  }
}

// MARK: - Motion helpers

func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double { min(1, max(0, (t - a) / (b - a))) }
func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
func mix(_ a: CGPoint, _ b: CGPoint, _ x: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * x, y: a.y + (b.y - a.y) * x) }
/// In for `a…a+0.25`, out for `b-0.3…b`: fades a scene element in and out.
func inOut(_ t: Double, _ a: Double, _ b: Double) -> Double { ramp(t, a, a + 0.25) * (1 - ramp(t, b - 0.3, b)) }

// MARK: - Stages

enum Demo { case welcome, dragAndTap, modes, pill, shelf, folders }

struct DemoStage: View {
  let demo: Demo
  var body: some View {
    StageFrame {
      switch demo {
      case .welcome: DemoClock(duration: 6.8, keyframes: [1.4, 2.6, 3.4, 4.8]) { WelcomeScene(t: $0) }
      case .dragAndTap: DemoClock(duration: 7, keyframes: [0.9, 2.2, 3.0, 3.8, 5.2]) { DragAndTapScene(t: $0) }
      case .modes: DemoClock(duration: 7.2, keyframes: [1.0, 3.2, 5.4, 6.3]) { ModesScene(t: $0) }
      case .pill: DemoClock(duration: 7.2, keyframes: [1.6, 3.0, 4.4, 5.6, 6.2]) { PillScene(t: $0) }
      case .shelf: DemoClock(duration: 7.8, keyframes: [1.2, 2.3, 4.4, 6.6]) { ShelfScene(t: $0) }
      case .folders: DemoClock(duration: 7, keyframes: [1.8, 3.2, 5.0]) { FoldersScene(t: $0) }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
  }

  var label: String {
    switch demo {
    case .welcome: "Animation: the daisy opens, a photo is dropped on the wheel and turns from HEIC into JPG."
    case .dragAndTap: "Animation: a photo is dragged from a Finder window, Shift is tapped, the wheel opens, the photo is dropped on JPG and a pill says Saved photo.jpg."
    case .modes: "Animation: with the wheel open, Tab flips from Convert to Tools (Compress) to Actions (Zip); a two-finger scroll flips too."
    case .pill: "Animation: three photos are dropped, the pill counts one of three to three of three, then Undo sends the copies to the Trash."
    case .shelf: "Animation: a photo is dropped on the Shelf petal and lands on the floating shelf; in Finder, right-click › Quick Actions › Daisywheel opens the wheel, picked with the arrow keys; in Shortcuts, Convert Files to JPG and Fit Files Under 5 MB run."
    case .folders: "Animation: before, a copy lands in Downloads; the Home folder is allowed; after, the copy lands next to its original."
    }
  }
}

// MARK: - Shared demo pieces

/// Finder-like window with a few files (our own drawing). The last `newRows` rows slide in with `newIn`.
struct MiniFinder: View {
  var title = "Photos"
  var files: [(String, String, Color)]
  var selected: Set<Int> = []
  var lifted: Set<Int> = []
  var newRows = 0
  var newIn = 1.0
  var glow = 0.0
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        ForEach([Color(hex: 0xFF5F57), Color(hex: 0xFEBC2E), Color(hex: 0x28C840)], id: \.self) { Circle().fill($0).frame(width: 9, height: 9) }
        Spacer()
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
        Spacer().frame(width: 40)
      }
      .padding(.horizontal, 10).frame(height: 28)
      Divider().opacity(0.5)
      VStack(spacing: 2) {
        ForEach(Array(files.enumerated()), id: \.offset) { i, f in
          let fresh = i >= files.count - newRows
          HStack(spacing: 8) {
            Image(systemName: f.1).font(.system(size: 12)).foregroundStyle(f.2).frame(width: 18)
            Text(f.0).font(.system(size: 12)).foregroundStyle(selected.contains(i) ? .white : .primary)
            Spacer()
            if fresh { Image(systemName: "sparkle").font(.system(size: 10, weight: .bold)).foregroundStyle(Brand.sunText).opacity(newIn) }
          }
          .padding(.horizontal, 8).frame(height: 24)
          .background(RoundedRectangle(cornerRadius: 6).fill(selected.contains(i) ? Color(hex: 0x2F74E8) : (fresh ? Brand.sun.opacity(0.18 * newIn) : .clear)))
          .opacity(lifted.contains(i) ? 0.55 : (fresh ? newIn : 1))
          .offset(x: fresh ? -10 * (1 - newIn) : 0)
        }
      }
      .padding(6)
      Spacer(minLength: 0)
    }
    .frame(width: 210, height: max(150, 44 + CGFloat(files.count) * 26))
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(scheme == .dark ? Color(hex: 0x2A2B31) : .white))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Brand.leaf, lineWidth: 2.5).opacity(glow))
    .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
  }
}

/// A photo file as an icon with a format badge; the badge flips (0…1) from `badge` to `flipTo`.
struct FileTile: View {
  var name: String
  var badge: String
  var flipTo: String?
  var flip = 0.0
  var size: CGFloat = 56
  var body: some View {
    let flipped = flip >= 0.5, shown = flipped ? (flipTo ?? badge) : badge
    VStack(spacing: 5) {
      ZStack(alignment: .bottomTrailing) {
        RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
          .fill(LinearGradient(colors: [Color(hex: 0x8CC8FF), Color(hex: 0x7CC576)], startPoint: .top, endPoint: .bottom))
          .overlay(DaisyMark(petals: 10).padding(size * 0.2))
          .overlay(RoundedRectangle(cornerRadius: size * 0.16, style: .continuous).strokeBorder(.white, lineWidth: 2))
          .frame(width: size, height: size)
          .shadow(color: .black.opacity(0.2), radius: 5, y: 3)
        Text(shown).font(.system(size: size * 0.17, weight: .heavy, design: .rounded)).foregroundStyle(.white)
          .padding(.horizontal, 5).frame(height: size * 0.28)
          .background(Capsule().fill(flipped ? Color(hex: 0x2F9E58) : Color(hex: 0x6E6E78)))
          .rotation3DEffect(.degrees(flip * 180 + (flipped ? 180 : 0)), axis: (x: 0, y: 1, z: 0))
          .offset(x: 8, y: 6)
      }
      Text(name).font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 6).frame(height: 18).background(Capsule().fill(Brand.paper.opacity(0.9)))
    }
  }
}

/// The macOS drag image: a thumbnail plus a blue name badge (and a count badge for several files).
struct DragGhost: View {
  var name: String
  var count = 1
  var body: some View {
    VStack(spacing: 3) {
      ZStack(alignment: .topTrailing) {
        RoundedRectangle(cornerRadius: 6).fill(LinearGradient(colors: [Color(hex: 0x8CC8FF), Color(hex: 0x7CC576)], startPoint: .top, endPoint: .bottom))
          .frame(width: 40, height: 32)
          .overlay(Image(systemName: "sun.max.fill").font(.system(size: 11)).foregroundStyle(.white.opacity(0.9)).offset(x: -8, y: -6))
          .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        if count > 1 {
          Text("\(count)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            .frame(width: 18, height: 18).background(Circle().fill(Color(hex: 0xFF3B30))).offset(x: 8, y: -8)
        }
      }
      Text(name).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white)
        .padding(.horizontal, 6).frame(height: 16).background(Capsule().fill(Color(hex: 0x2F74E8)))
    }
    .opacity(0.9)
  }
}

struct Pointer: View {
  var pressed = false
  var body: some View {
    Image(systemName: "cursorarrow")
      .font(.system(size: 22, weight: .regular))
      .foregroundStyle(.black)
      .background(Image(systemName: "cursorarrow").font(.system(size: 22, weight: .black)).foregroundStyle(.white))
      .scaleEffect(pressed ? 0.88 : 1)
      .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
      .offset(x: 6, y: 9) // the arrow tip sits on the point
  }
}

/// "1 Drag · 2 Tap ⇧ · 3 Drop": the step being shown lights up, in sync with the animation.
struct StepTicker: View {
  let steps: [String]
  let current: Int
  var body: some View {
    HStack(spacing: 6) {
      ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
        HStack(spacing: 5) {
          Text("\(i + 1)").font(.system(size: 10, weight: .bold)).frame(width: 16, height: 16)
            .background(Circle().fill(i == current ? AnyShapeStyle(Brand.ink.opacity(0.85)) : AnyShapeStyle(Color.primary.opacity(0.12))))
            .foregroundStyle(i == current ? Brand.sun : .secondary)
          Text(s).font(.system(size: 11.5, weight: .semibold))
        }
        .padding(.leading, 4).padding(.trailing, 9).frame(height: 24)
        .background(Capsule().fill(i == current ? AnyShapeStyle(Brand.sunGradient) : AnyShapeStyle(Brand.paper.opacity(0.85))))
        .foregroundStyle(i == current ? Brand.ink : .primary)
        .scaleEffect(i == current ? 1.04 : 1)
      }
    }
  }
}

/// A trackpad with two fingers sliding (`slide` 0…1): the "or scroll" hint.
struct TrackpadHint: View {
  var slide = 0.0
  var body: some View {
    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Brand.petal)
      .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Brand.petalEdge))
      .frame(width: 70, height: 50)
      .overlay {
        HStack(spacing: 9) {
          ForEach(0..<2, id: \.self) { _ in Circle().fill(Brand.sunDeep.opacity(0.85)).frame(width: 11, height: 11) }
        }
        .offset(y: 12 - 24 * slide)
        .opacity(slide > 0 && slide < 1 ? 1 : 0.35)
      }
      .shadow(color: .black.opacity(0.12), radius: 0, y: 3)
  }
}

/// A small pill built from the real PillView (for demos), with the ✓ drawn by time.
@MainActor func demoPill(_ id: String, _ p: Pill, tick: Double? = nil) -> some View {
  let m = WheelModel.demoPills[id] ?? WheelModel()
  WheelModel.demoPills[id] = m
  if m.pill != p { m.pill = p } // guarded write: an unchanged pill doesn't re-render
  return PillView(model: m, badgeProgress: tick).fixedSize()
}

extension WheelModel {
  /// Demo models live across frames: each frame only writes what changed, so untouched petals skip re-rendering.
  static var demoWheels: [String: WheelModel] = [:]
  static var demoPills: [String: WheelModel] = [:]

  static func demo(_ id: String, page: Int = 0, highlighted: Int? = nil, build: () -> WheelModel) -> WheelModel {
    let m = demoWheels[id] ?? build()
    demoWheels[id] = m
    let p = min(page, m.pages.count - 1)
    if m.page != p { m.page = p }
    if m.highlighted != highlighted { m.highlighted = highlighted }
    return m
  }

  /// A wheel for the tour demos and Settings preview, built from the real planner.
  static func demo(kinds: [MediaKind] = [.image], own: [OutputID?] = [.heic], name: String? = "photo.heic", page: Int = 0,
                   highlighted: Int? = nil, order: [MediaKind: [OutputID]] = [:], hidden: Set<OutputID> = [],
                   caps: Capabilities = Capabilities(outputs: [.jpg, .png, .heic, .pdf, .avif, .tiff, .gif, .bmp]),
                   bytes: Int64? = 2_480_000, recipes: [Recipe] = []) -> WheelModel {
    let m = WheelModel()
    m.pages = WheelPlanner.pages(kinds: kinds, own: own, caps: caps, hidden: hidden, order: order, recipes: recipes)
    m.page = min(page, m.pages.count - 1)
    m.mode = .wheel; m.open = true
    m.highlighted = highlighted
    m.fileCount = kinds.count; m.fileName = name; m.kind = kinds[0]; m.totalBytes = bytes
    m.estimates = [.jpg: 1_160_000, .png: 4_900_000, .heic: 2_480_000, .avif: 640_000, .tiff: 9_800_000]
    m.toolEstimates = [.smaller: 1_240_000, .smallest: 410_000]
    return m
  }
}

private let green = Color(hex: 0x2F9E58), red = Color(hex: 0xD93A3A), pink = Color(hex: 0xE0457B), blue = Color(hex: 0x2F74E8)

// MARK: - Page 1: Welcome

/// The daisy blooms; a photo flies onto the wheel, a petal is picked, and its badge flips HEIC → JPG.
struct WelcomeScene: View {
  let t: Double
  var body: some View {
    let c = CGPoint(x: 490, y: 168), jpg = CGPoint(x: c.x, y: c.y - 101 * 0.56)
    let cursor: CGPoint = t < 2.2 ? mix(CGPoint(x: 700, y: 330), c, smooth(ramp(t, 1.5, 2.2)))
      : t < 2.9 ? c : mix(c, jpg, smooth(ramp(t, 2.9, 3.3)))
    let carried = t >= 1.5 && t < 3.7
    let settle = smooth(ramp(t, 3.7, 4.0))
    let tilePos = carried ? CGPoint(x: cursor.x + 12, y: cursor.y + 34) : mix(CGPoint(x: jpg.x + 12, y: jpg.y + 34), c, settle)
    ZStack(alignment: .topLeading) {
      VStack(spacing: 16) {
        DaisyMark(petals: 12, bloom: ramp(t, 0, 1.4)).frame(width: 170, height: 170)
        HStack(spacing: 5) {
          ForEach(Array(["JPG", "PNG", "PDF", "MP4", "M4A"].enumerated()), id: \.offset) { i, f in
            let a = ramp(t, 0.9 + Double(i) * 0.08, 1.2 + Double(i) * 0.08)
            Text(f).font(.system(size: 11, weight: .bold, design: .rounded))
              .padding(.horizontal, 8).frame(height: 22)
              .background(Capsule().fill(Brand.petal)).overlay(Capsule().strokeBorder(Brand.petalEdge))
              .opacity(a).offset(y: 6 * (1 - a))
          }
        }
      }
      .position(x: 190, y: 160)
      if t >= 2.2 && t < 4.0 {
        WheelFace(model: .demo("welcome", highlighted: t >= 3.2 ? 0 : nil) { .demo() }, bloom: ramp(t, 2.2, 2.95))
          .scaleEffect(0.56).frame(width: 224, height: 224).position(c)
          .opacity(1 - ramp(t, 3.7, 3.95))
      }
      FileTile(name: t < 4.1 ? "photo.heic" : "photo.jpg", badge: "HEIC", flipTo: "JPG", flip: ramp(t, 4.0, 4.4), size: carried ? 40 : 40 + 22 * settle)
        .position(tilePos)
        .opacity(ramp(t, 1.5, 1.7))
      if t >= 4.4 {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(.white, Brand.leaf)
          .scaleEffect(0.5 + 0.5 * DaisyMark.ease(ramp(t, 4.4, 4.8))).position(x: c.x + 40, y: c.y - 40)
      }
      if t >= 1.5 && t < 4.0 { Pointer(pressed: carried).position(cursor) }
    }
    .frame(width: 680, height: 340)
    .opacity(1 - ramp(t, 6.3, 6.8))
    .allowsHitTesting(false)
  }
}

// MARK: - Page 2: Drag + tap

struct DragAndTapScene: View {
  let t: Double
  var body: some View {
    let file = CGPoint(x: 140, y: 112), wheelAt = CGPoint(x: 440, y: 172)
    let jpg = CGPoint(x: wheelAt.x, y: wheelAt.y - 101 * 0.62)
    let cursor: CGPoint = t < 0.9 ? mix(CGPoint(x: 560, y: 300), file, smooth(ramp(t, 0, 0.9)))
      : t < 1.9 ? mix(file, wheelAt, smooth(ramp(t, 1.1, 1.9)))
      : t < 3.0 ? wheelAt : mix(wheelAt, jpg, smooth(ramp(t, 3.0, 3.6)))
    let dragging = t >= 1.0 && t < 4.3
    let keyDown = t >= 2.0 && t < 2.4
    let hot = t >= 3.45 && t < 4.4 ? 0 : nil
    let step = t < 2.0 ? 0 : t < 3.0 ? 1 : 2
    ZStack(alignment: .topLeading) {
      MiniFinder(files: [("photo.heic", "photo", green), ("report.pdf", "doc.richtext", red), ("song.m4a", "music.note", pink)]
                 + (t >= 4.8 ? [("photo.jpg", "photo", green)] : []),
                 selected: t >= 0.9 && t < 4.3 ? [0] : [], lifted: dragging ? [0] : [], newRows: t >= 4.8 ? 1 : 0, newIn: ramp(t, 4.8, 5.2))
        .position(x: 145, y: 150)
      if t >= 2.15 && t < 4.45 {
        WheelFace(model: .demo("drag", highlighted: hot) { .demo() }, bloom: ramp(t, 2.15, 3.0))
          .scaleEffect(0.62).frame(width: 248, height: 248)
          .position(wheelAt)
          .opacity(1 - ramp(t, 4.25, 4.45))
      }
      if t >= 4.3 && t < 6.6 {
        demoPill("drag", Pill(phase: .done, title: "Saved photo.jpg", lines: ["Next to photo.heic"], canUndo: true, canShow: true), tick: ramp(t, 4.35, 4.8))
          .scaleEffect(0.8 + 0.02 * ramp(t, 4.3, 4.55))
          .position(wheelAt)
          .opacity(ramp(t, 4.3, 4.55) * (1 - ramp(t, 6.2, 6.6)))
      }
      if dragging { DragGhost(name: "photo.heic").position(x: cursor.x + 14, y: cursor.y + 30) }
      Pointer(pressed: dragging).position(cursor)
      Keycap(symbol: "⇧", label: "shift", pressed: keyDown, size: 46)
        .scaleEffect(keyDown ? 1.08 : 1)
        .position(x: 616, y: 286)
        .opacity(t >= 1.6 && t < 3.2 ? 1 : 0.7)
      StepTicker(steps: ["Drag", "Tap ⇧", "Drop on a petal"], current: step).position(x: 168, y: 300)
    }
    .frame(width: 680, height: 340)
    .opacity(ramp(t, 0, 0.2) * (1 - ramp(t, 6.6, 7.0)))
    .allowsHitTesting(false)
  }
}

// MARK: - Page 4: Tab

struct ModesScene: View {
  let t: Double
  var body: some View {
    let starts = [0.1, 1.9, 4.1], page = t < 1.9 ? 0 : t < 4.1 ? 1 : (t < 6.2 ? 2 : 0)
    let bloom = ramp(t, page == 0 && t >= 6.2 ? 6.2 : starts[page], (page == 0 && t >= 6.2 ? 6.2 : starts[page]) + 0.6)
    let hot: Int? = (t >= 2.8 && t < 3.9) ? 1 : (t >= 5.0 && t < 5.9) ? 2 : nil // Under 5 MB, then Zip (the top petal)
    let tabDown = (t >= 1.75 && t < 2.05) || (t >= 3.95 && t < 4.25)
    let centre = CGPoint(x: 340, y: 172)
    let model = WheelModel.demo("modes", page: page, highlighted: hot) { .demo() }
    let g = WheelGeometry(count: model.slots, inner: WheelFace.inner, outer: WheelFace.outer)
    let p0 = g.labelCentre(of: hot ?? (page == 2 ? 2 : 1)) // the pointer rests on the hot petal (y up in geometry)
    let target = CGPoint(x: centre.x + p0.x * 0.74, y: centre.y - p0.y * 0.74)
    let cursor = hot == nil ? centre : target
    ZStack(alignment: .topLeading) {
      WheelFace(model: model, bloom: bloom)
        .scaleEffect(0.74).frame(width: 296, height: 296)
        .position(centre)
      DragGhost(name: "photo.heic").position(x: cursor.x + 14, y: cursor.y + 30)
      Pointer(pressed: true).position(cursor)
      HStack(spacing: 18) {
        VStack(spacing: 6) {
          Keycap(symbol: "⇥", label: "tab", pressed: tabDown, size: 46).scaleEffect(tabDown ? 1.08 : 1)
          Text("Tab").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
        VStack(spacing: 6) {
          TrackpadHint(slide: ramp(t, 5.85, 6.25))
          Text("or scroll").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
      }
      .position(x: 588, y: 266)
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(["Convert", "Tools", "Actions"].enumerated()), id: \.offset) { i, s in
          HStack(spacing: 8) {
            Image(systemName: [WheelKind.convert, .tools, .actions][i].symbol).font(.system(size: 12, weight: .semibold)).frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
              Text(s).font(.system(size: 12.5, weight: .semibold))
              Text(["JPG, PNG, PDF, MP4…", "Remove BG, Copy Text, Trim…", "Zip, Copy Path, AirDrop"][i]).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
          }
          .padding(.horizontal, 10).padding(.vertical, 6)
          .frame(width: 180, alignment: .leading)
          .background(RoundedRectangle(cornerRadius: 10).fill(i == page ? AnyShapeStyle(Brand.paper) : AnyShapeStyle(Brand.paper.opacity(0.45))))
          .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(i == page ? Brand.sun : .clear, lineWidth: 1.5))
          .scaleEffect(i == page ? 1.03 : 1, anchor: .leading)
        }
      }
      .position(x: 112, y: 150)
      .animation(Motion.content, value: page)
    }
    .frame(width: 680, height: 340)
    .opacity(ramp(t, 0, 0.15) * (1 - ramp(t, 6.85, 7.2)))
    .allowsHitTesting(false)
  }
}

// MARK: - Page 5: Batch, pill, Undo

struct PillScene: View {
  let t: Double
  var body: some View {
    let start = CGPoint(x: 140, y: 112), at = CGPoint(x: 430, y: 180), undo = CGPoint(x: 458, y: 199)
    let trash = CGPoint(x: 612, y: 288)
    let cursor: CGPoint = t < 1.0 ? mix(start, at, smooth(ramp(t, 0.1, 1.0))) : t < 4.2 ? at : mix(at, undo, smooth(ramp(t, 4.2, 4.75)))
    let f = ramp(t, 2.1, 3.9)
    let pill: Pill = t < 3.9
      ? Pill(phase: .working(f), title: "Converting \(min(3, Int(f * 3) + 1)) of 3…", lines: [["beach.heic", "cat.heic", "sunset.heic"][min(2, Int(f * 3))]])
      : t < 4.95 ? Pill(phase: .done, title: "Saved 3 files", lines: ["Next to the originals"], canUndo: true, canShow: true)
      : Pill(phase: .done, title: "3 files moved to Trash", lines: ["Your originals are untouched"])
    let made = t >= 3.9 && t < 5.4
    let names = ["beach.png", "cat.png", "sunset.png"]
    ZStack(alignment: .topLeading) {
      MiniFinder(files: [("beach.heic", "photo", green), ("cat.heic", "photo", green), ("sunset.heic", "photo", green)]
                 + (made ? names.map { ($0, "photo", blue) } : []),
                 selected: t < 2.1 ? [0, 1, 2] : [], lifted: t < 2.1 ? [0, 1, 2] : [], newRows: made ? 3 : 0,
                 newIn: ramp(t, 3.9, 4.2) * (1 - ramp(t, 4.95, 5.2)))
        .position(x: 145, y: 150)
      if t >= 1.0 && t < 2.2 {
        WheelFace(model: .demo("pill", highlighted: t > 1.6 ? 1 : nil) { .demo(kinds: [.image, .image, .image], name: nil) }, bloom: ramp(t, 1.0, 1.6))
          .scaleEffect(0.62).frame(width: 248, height: 248).position(at)
          .opacity(1 - ramp(t, 2.0, 2.2))
      }
      if t >= 2.05 {
        demoPill("pill", pill, tick: t < 4.95 ? ramp(t, 3.9, 4.3) : 1)
          .scaleEffect(0.86).position(at)
          .opacity(ramp(t, 2.05, 2.3) * (1 - ramp(t, 6.6, 7.0)))
      }
      // Undo: the three new files fly into the Trash.
      ForEach(0..<3, id: \.self) { i in
        let p = smooth(ramp(t, 4.95 + 0.1 * Double(i), 5.55 + 0.1 * Double(i)))
        if p > 0 && p < 1 {
          Image(systemName: "photo.fill").font(.system(size: 18)).foregroundStyle(blue)
            .scaleEffect(1 - 0.5 * p).opacity(1 - 0.6 * p)
            .position(mix(CGPoint(x: 90, y: 190 + 26 * Double(i)), trash, p))
            .offset(y: -50 * sin(.pi * p))
        }
      }
      RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Brand.petal)
        .overlay(Image(systemName: t >= 5.5 && t < 6.6 ? "trash.fill" : "trash").font(.system(size: 22)).foregroundStyle(.secondary))
        .frame(width: 50, height: 50).shadow(color: .black.opacity(0.15), radius: 6, y: 3)
        .scaleEffect(1 + 0.12 * sin(.pi * ramp(t, 5.55, 5.95)))
        .position(trash)
      if t < 2.1 { DragGhost(name: "beach.heic", count: 3).position(x: cursor.x + 14, y: cursor.y + 30) }
      Pointer(pressed: t < 2.1 || (t >= 4.85 && t < 4.98)).position(cursor).opacity(t < 2.1 || t >= 4.2 ? 1 : 0)
      StepTicker(steps: ["Drop many", "Watch the pill", "Undo"], current: t < 2.1 ? 0 : t < 4.4 ? 1 : 2).position(x: 200, y: 304)
    }
    .frame(width: 680, height: 340)
    .opacity(ramp(t, 0, 0.15) * (1 - ramp(t, 6.8, 7.2)))
    .allowsHitTesting(false)
  }
}

// MARK: - Page 6: Shelf, Finder and Shortcuts

/// Three ways in, one after another: the Shelf petal (0–2.6 s), Finder's Quick Action with the keyboard (2.6–5.0 s),
/// and Shortcuts actions (5.0–7.4 s). Everything is drawn from our own parts (wheel, pill, keycaps).
struct ShelfScene: View {
  let t: Double
  var body: some View {
    let act = t < 2.6 ? 0 : t < 5.0 ? 1 : 2
    ZStack(alignment: .topLeading) {
      if act == 0 { shelfAct.opacity(inOut(t, 0, 2.6)) }
      if act == 1 { finderAct.opacity(inOut(t, 2.6, 5.0)) }
      if act == 2 { shortcutsAct.opacity(inOut(t, 5.0, 7.4)) }
      StepTicker(steps: ["Shelf", "Finder › Quick Actions", "Shortcuts"], current: act).position(x: 340, y: 306)
    }
    .frame(width: 680, height: 340)
    .opacity(ramp(t, 0, 0.15) * (1 - ramp(t, 7.4, 7.8)))
    .allowsHitTesting(false)
  }

  // Act 1: a photo is picked up in Finder, the Actions wheel opens, drop on Shelf; it lands on the floating shelf.
  private var shelfAct: some View {
    let c = CGPoint(x: 322, y: 150)
    let model = WheelModel.demo("shelf", page: 2, highlighted: t > 0.95 && t < 1.5 ? 1 : nil) { .demo() }
    let g = WheelGeometry(count: model.slots, inner: WheelFace.inner, outer: WheelFace.outer)
    let p = g.labelCentre(of: 1)
    let petal = CGPoint(x: c.x + p.x * 0.6, y: c.y - p.y * 0.6)
    let cursor = mix(CGPoint(x: 92, y: 96), petal, smooth(ramp(t, 0.15, 0.95)))
    let fly = smooth(ramp(t, 1.5, 2.0))
    let shelfAt = CGPoint(x: 548, y: 150)
    return ZStack(alignment: .topLeading) {
      MiniFinder(title: "Desktop", files: [("beach.heic", "photo", Color(hex: 0x2F9E58)), ("notes.txt", "doc.text", .gray)],
                 selected: t < 1.5 ? [0] : [], lifted: t < 1.5 ? [0] : [])
        .position(x: 112, y: 128)
      if t < 1.55 {
        // Fades in already open: the bloom is shown on pages 1–4, and re-blooming here cost ~2.5 MB of graphics memory.
        WheelFace(model: model, bloom: 1).scaleEffect(0.6).frame(width: 240, height: 240).position(c)
          .opacity(ramp(t, 0.3, 0.55) * (1 - ramp(t, 1.45, 1.6)))
        DragGhost(name: "beach.heic").position(x: cursor.x + 14, y: cursor.y + 30)
        Pointer(pressed: true).position(cursor)
      }
      if fly > 0 && fly < 1 {
        Image(systemName: "photo.fill").font(.system(size: 22)).foregroundStyle(Color(hex: 0x2F74E8))
          .position(mix(petal, CGPoint(x: shelfAt.x + 70, y: shelfAt.y + 4), fly)).offset(y: -40 * sin(.pi * fly))
      }
      MiniShelf(names: t >= 1.95 ? ["report.pdf", "song.m4a", "beach.heic"] : ["report.pdf", "song.m4a"], fresh: ramp(t, 1.95, 2.25))
        .position(shelfAt)
    }
  }

  // Act 2: right-click a file › Quick Actions › Daisywheel; the wheel blooms and the arrow keys pick PDF.
  private var finderAct: some View {
    let u = t - 2.6
    let hot: Int? = u < 1.2 ? nil : u < 1.55 ? 0 : u < 1.9 ? 1 : 2
    let model = WheelModel.demo("quick", highlighted: hot) { .demo() }
    let rightDown = u > 1.15 && u < 1.25
    return ZStack(alignment: .topLeading) {
      MiniFinder(title: "Desktop", files: [("beach.heic", "photo", Color(hex: 0x2F9E58)), ("notes.txt", "doc.text", .gray)], selected: [0])
        .position(x: 112, y: 128)
      if u < 1.0 {
        ContextMenuMock(highlight: u > 0.45 ? 1 : nil, sub: u > 0.6).position(x: 300, y: 130).opacity(ramp(u, 0.15, 0.3))
      } else {
        WheelFace(model: model, bloom: ramp(u, 1.0, 1.5)).scaleEffect(0.6).frame(width: 240, height: 240).position(x: 400, y: 160)
        HStack(spacing: 8) {
          Keycap(symbol: "→", pressed: (u > 1.5 && u < 1.62) || (u > 1.85 && u < 1.97), size: 34)
          Keycap(symbol: "↩", label: "return", pressed: u > 2.15 && u < 2.3, size: 34)
        }
        .position(x: 590, y: 250)
      }
      if !rightDown && u < 1.0 { Pointer().position(x: 92, y: 96) }
    }
  }

  // Act 3: two Shortcuts actions run one after the other and tick.
  private var shortcutsAct: some View {
    let u = t - 5.0
    return VStack(alignment: .leading, spacing: 10) {
      ShortcutBlock(symbol: "photo", title: "Convert", value: "Files", to: "JPG", done: ramp(u, 0.7, 0.95))
      ShortcutBlock(symbol: "scalemass", title: "Fit", value: "Converted Files", to: "under 5 MB", done: ramp(u, 1.3, 1.55))
      ShortcutBlock(symbol: "doc.zipper", title: "Zip", value: "Files", to: nil, done: ramp(u, 1.8, 2.05))
    }
    .padding(16)
    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Brand.paper)
      .shadow(color: .black.opacity(0.16), radius: 8, y: 4)) // shadow on the shape only: a blurred copy of the whole card cost memory
    .position(x: 340, y: 150)
  }
}

/// A small drawing of the floating Shelf: header and tiles (the real one is ShelfView).
struct MiniShelf: View {
  var names: [String]
  var fresh = 1.0
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        SquircleIcon(symbol: "tray.full.fill", colors: [Color(hex: 0xFFC83D), Color(hex: 0xF08F12)], size: 18)
        Text("Shelf").font(.system(size: 12, weight: .bold))
        Text("\(names.count) items").font(.system(size: 10.5)).foregroundStyle(.secondary)
        Spacer()
        Text("Convert All").font(.system(size: 10, weight: .semibold)).foregroundStyle(Brand.ink)
          .padding(.horizontal, 8).frame(height: 20).background(Capsule().fill(Brand.sunGradient))
      }
      HStack(spacing: 8) {
        ForEach(Array(names.enumerated()), id: \.offset) { i, n in
          let last = i == names.count - 1 && names.count == 3
          VStack(spacing: 4) {
            Image(systemName: n.hasSuffix("pdf") ? "doc.richtext.fill" : n.hasSuffix("m4a") ? "music.note" : "photo.fill")
              .font(.system(size: 22)).foregroundStyle(n.hasSuffix("pdf") ? Color(hex: 0xD93A3A) : n.hasSuffix("m4a") ? Color(hex: 0xE0457B) : Color(hex: 0x2F74E8))
              .frame(width: 44, height: 40)
            Text(n).font(.system(size: 9.5)).lineLimit(1)
          }
          .frame(width: 62, height: 66)
          .background(RoundedRectangle(cornerRadius: 9).fill(last ? Brand.sun.opacity(0.25 * fresh) : Color.primary.opacity(0.04)))
          .scaleEffect(last ? 0.7 + 0.3 * fresh : 1).opacity(last ? fresh : 1)
        }
      }
    }
    .padding(12)
    .frame(width: 236)
    .background { MiniCard() } // not chromeGlass: its shadow blurs a copy of everything inside, every frame
  }
}

/// The frosted card behind demo chrome, with the shadow on the shape alone.
struct MiniCard: View {
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    shape.fill(scheme == .dark ? Color(white: 0.16).opacity(0.9) : Color(white: 0.985).opacity(0.88))
      .overlay(shape.stroke(scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.9), lineWidth: 1))
      .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.14), radius: 12, y: 5)
  }
}

/// Finder's right-click menu, drawn: Quick Actions › Daisywheel.
private struct ContextMenuMock: View {
  var highlight: Int?
  var sub = false
  var body: some View {
    HStack(alignment: .top, spacing: 2) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(["Open", "Quick Actions", "Services", "Copy"].enumerated()), id: \.offset) { i, s in
          HStack { Text(s); Spacer(); if i == 1 || i == 2 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)) } }
            .font(.system(size: 11.5)).padding(.horizontal, 10).frame(width: 130, height: 22)
            .foregroundStyle(highlight == i ? .white : .primary)
            .background(RoundedRectangle(cornerRadius: 5).fill(highlight == i ? Color(hex: 0x2F74E8) : .clear))
        }
      }
      .padding(5).background(RoundedRectangle(cornerRadius: 9).fill(Brand.paper)).shadow(color: .black.opacity(0.2), radius: 8, y: 3)
      if sub {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(["Rotate Left", "Daisywheel", "Create PDF"].enumerated()), id: \.offset) { i, s in
            HStack(spacing: 6) {
              if i == 1 { DaisyMark(petals: 8).frame(width: 13, height: 13) } else { Image(systemName: "wand.and.stars").font(.system(size: 10)) }
              Text(s)
            }
            .font(.system(size: 11.5, weight: i == 1 ? .semibold : .regular)).padding(.horizontal, 10).frame(width: 130, height: 22, alignment: .leading)
            .foregroundStyle(i == 1 ? .white : .primary)
            .background(RoundedRectangle(cornerRadius: 5).fill(i == 1 ? Color(hex: 0x2F74E8) : .clear))
          }
        }
        .padding(5).background(RoundedRectangle(cornerRadius: 9).fill(Brand.paper)).shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        .offset(y: 22)
      }
    }
  }
}

/// One Shortcuts action, drawn: icon, "Convert Files to JPG", ticks when it has run.
private struct ShortcutBlock: View {
  let symbol: String, title: String, value: String
  let to: String?
  var done = 0.0
  var body: some View {
    HStack(spacing: 10) {
      RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Brand.sunGradient).frame(width: 28, height: 28)
        .overlay(Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.ink))
      HStack(spacing: 5) {
        Text(title).font(.system(size: 13, weight: .semibold))
        Token(value)
        if let to { Text(to.hasPrefix("under") ? "" : "to").font(.system(size: 13)); Token(to) }
      }
      Spacer(minLength: 12)
      Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(Brand.leaf)
        .scaleEffect(0.5 + 0.5 * done).opacity(done)
    }
    .padding(.horizontal, 12).frame(width: 380, height: 46)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
  }
  private func Token(_ s: String) -> some View {
    Text(s).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color(hex: 0x2F74E8))
      .padding(.horizontal, 7).frame(height: 22).background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0x2F74E8).opacity(0.12)))
  }
}

// MARK: - Page 7: Folders (before / allow / after)

struct FoldersScene: View {
  let t: Double
  var body: some View {
    let desk = CGPoint(x: 170, y: 150), down = CGPoint(x: 510, y: 150)
    let fly = smooth(ramp(t, 0.6, 1.4))
    let allowed = t >= 3.05
    let besideIn = ramp(t, 4.4, 4.8)
    let cardIn = inOut(t, 2.3, 3.9)
    let cursor: CGPoint = mix(CGPoint(x: 420, y: 300), CGPoint(x: 402, y: 180), smooth(ramp(t, 2.5, 2.95)))
    ZStack(alignment: .topLeading) {
      MiniFinder(title: "Desktop", files: [("photo.heic", "photo", green)] + (t >= 4.4 ? [("photo.jpg", "photo", green)] : []),
                 newRows: t >= 4.4 ? 1 : 0, newIn: besideIn, glow: inOut(t, 4.4, 6.4))
        .position(desk)
      MiniFinder(title: "Downloads", files: t >= 1.35 ? [("photo.jpg", "photo", green)] : [], newRows: 1, newIn: ramp(t, 1.35, 1.6))
        .position(down)
      if fly > 0 && fly < 1 {
        Image(systemName: "photo.fill").font(.system(size: 20)).foregroundStyle(green)
          .position(mix(CGPoint(x: desk.x - 40, y: 112), CGPoint(x: down.x - 40, y: 112), fly)).offset(y: -40 * sin(.pi * fly))
      }
      Label(t < 2.3 ? "Saved to Downloads" : "Saved next to photo.heic", systemImage: t < 2.3 ? "arrow.down.circle.fill" : "checkmark.circle.fill")
        .font(.system(size: 12, weight: .semibold)).foregroundStyle(t < 2.3 ? Brand.amber : Brand.leaf)
        .padding(.horizontal, 12).frame(height: 28).background(Capsule().fill(Brand.paper.opacity(0.95)))
        .position(x: 340, y: 248)
        .opacity(inOut(t, 1.3, 2.3) + inOut(t, 4.6, 6.4))
      // The Home grant card: the button is pressed and turns into "Allowed".
      HStack(spacing: 12) {
        Image(systemName: "house.fill").font(.system(size: 20)).foregroundStyle(.white).frame(width: 40, height: 40)
          .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(LinearGradient(colors: [Color(hex: 0x5AA8FF), blue], startPoint: .top, endPoint: .bottom)))
        VStack(alignment: .leading, spacing: 2) {
          Text("Home folder").font(.system(size: 14, weight: .semibold))
          Text("Desktop, Documents, Downloads…").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        if allowed {
          Label("Allowed", systemImage: "checkmark.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.leaf)
        } else {
          Text("Allow Home Folder…").font(.system(size: 12, weight: .semibold)).foregroundStyle(Brand.ink)
            .padding(.horizontal, 12).frame(height: 28).background(Capsule().fill(Brand.sunGradient))
            .scaleEffect(t >= 2.95 && t < 3.05 ? 0.94 : 1)
        }
      }
      .padding(16)
      .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Brand.paper))
      .shadow(color: .black.opacity(0.2), radius: 18, y: 8)
      .scaleEffect(0.9 + 0.1 * cardIn).opacity(cardIn)
      .position(x: 340, y: 175)
      if t >= 2.5 && t < 3.7 { Pointer(pressed: t >= 2.95 && t < 3.05).position(cursor) }
      StepTicker(steps: ["Before: Downloads", "Allow Home once", "After: next to the original"],
                 current: t < 2.3 ? 0 : t < 4.0 ? 1 : 2).position(x: 340, y: 304)
    }
    .frame(width: 680, height: 340)
    .opacity(ramp(t, 0, 0.2) * (1 - ramp(t, 6.6, 7.0)))
    .allowsHitTesting(false)
  }
}

// MARK: - Page 7: Your key

/// The four keys take turns: each is pressed and the wheel blooms for it; ⌘ shows its Finder clash.
struct KeyScene: View {
  let t: Double
  var body: some View {
    let i = min(3, Int(t / 1.6)), tau = t - 1.6 * Double(i), m = Modifier.allCases[i]
    let down = tau >= 0.25 && tau < 0.55
    ZStack {
      VStack(spacing: 8) {
        Keycap(symbol: m.symbol, label: m.name.lowercased(), pressed: down, size: 58).scaleEffect(down ? 1.08 : 1)
        HStack(spacing: 5) {
          ForEach(Modifier.allCases, id: \.rawValue) { k in
            Capsule().fill(k == m ? AnyShapeStyle(Brand.sunGradient) : AnyShapeStyle(Color.primary.opacity(0.18)))
              .frame(width: k == m ? 16 : 6, height: 6)
          }
        }
      }
      .position(x: 90, y: 150)
      WheelFace(model: .demo("key") { .demo() }, bloom: ramp(tau, 0.35, 0.95))
        .scaleEffect(0.5).frame(width: 200, height: 200)
        .opacity(1 - ramp(tau, 1.3, 1.55))
        .position(x: 250, y: 150)
      DragGhost(name: "photo.heic").position(x: 264, y: 180).opacity(0.9)
      if m == .command {
        Label("Finder also uses ⌘ to move files", systemImage: "exclamationmark.triangle.fill")
          .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Brand.amber)
          .padding(.horizontal, 10).frame(height: 26).background(Capsule().fill(Brand.paper.opacity(0.95)))
          .opacity(ramp(tau, 0.3, 0.5) * (1 - ramp(tau, 1.35, 1.55)))
          .position(x: 180, y: 300)
      }
    }
    .frame(width: 360, height: 340)
    .allowsHitTesting(false)
  }
}

struct KeyStage: View {
  let app: AppDelegate
  let state: AppState
  @AppStorage("trigger") private var trigger = Modifier.shift.rawValue
  var body: some View {
    StageFrame {
      HStack(spacing: 0) {
        DemoClock(duration: 6.4, keyframes: [0.6, 2.2, 3.8, 5.4]) { KeyScene(t: $0) }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Animation: Shift, Option, Control and Command take turns opening the wheel.")
        VStack(alignment: .leading, spacing: 14) {
          Text("Your key").font(.system(size: 13, weight: .semibold))
          KeyPicker(trigger: $trigger, compact: true)
          if state.conflicts.isEmpty {
            Label("No other drag app is using it.", systemImage: "checkmark.seal.fill")
              .font(.system(size: 12, weight: .medium)).foregroundStyle(Brand.leaf)
          }
          ForEach(state.conflicts, id: \.self) { w in
            Label(w, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(Brand.amber)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .padding(18)
        .frame(width: 300, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Brand.paper.opacity(0.96)))
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
      }
    }
    .onChange(of: trigger) { app.refreshShellState() }
  }
}

// MARK: - Page 8: Done

/// The menu bar daisy glows; the Mac restarts; Daisywheel comes back by itself and says it's ready.
struct DoneScene: View {
  let t: Double
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let dim = inOut(t, 1.5, 3.3), back = ramp(t, 3.4, 3.8), glow = inOut(t, 0.3, 1.4) + inOut(t, 3.5, 4.5)
    let daisyOn = t < 1.6 || t >= 3.4
    ZStack(alignment: .top) {
      LinearGradient(colors: scheme == .dark ? [Color(hex: 0x24304F), Color(hex: 0x3A3358)] : [Color(hex: 0x9CCBFF), Color(hex: 0xF5E3C6)],
                     startPoint: .top, endPoint: .bottom)
      HStack(spacing: 10) {
        Image(systemName: "apple.logo").font(.system(size: 11))
        Text("Finder").font(.system(size: 11, weight: .bold))
        Spacer()
        ZStack {
          Circle().fill(Brand.sun.opacity(0.55 * glow)).frame(width: 26, height: 26).blur(radius: 4)
          Image(nsImage: MenuGlyph.image()).renderingMode(.template)
            .scaleEffect(t >= 3.4 ? 0.6 + 0.4 * DaisyMark.ease(back) : 1)
        }
        .opacity(daisyOn ? 1 : 0)
        Image(systemName: "wifi").font(.system(size: 11))
        Image(systemName: "battery.75percent").font(.system(size: 12))
        Text("9:41").font(.system(size: 11, weight: .medium))
      }
      .padding(.horizontal, 10).frame(height: 22)
      .background(Color.white.opacity(scheme == .dark ? 0.08 : 0.4))
      demoPill("done", Pill(phase: .done, title: "Daisywheel is ready", lines: ["Drag any file and tap ⇧"]), tick: ramp(t, 4.0, 4.4))
        .scaleEffect(0.72)
        .offset(x: 34, y: 18)
        .opacity(inOut(t, 3.9, 5.9))
      Color.black.opacity(0.85 * dim)
      VStack(spacing: 8) {
        Image(systemName: "arrow.clockwise").font(.system(size: 26, weight: .semibold))
        Text("Restarting…").font(.system(size: 12, weight: .medium))
      }
      .foregroundStyle(.white).opacity(inOut(t, 1.9, 3.1)).offset(y: 100)
    }
    .frame(width: 320, height: 250)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
    .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
    .allowsHitTesting(false)
  }
}

struct DoneStage: View {
  let app: AppDelegate
  let state: AppState
  @AppStorage("trigger") private var trigger = Modifier.shift.rawValue
  var body: some View {
    StageFrame {
      HStack(spacing: 26) {
        DemoClock(duration: 6.4, keyframes: [0.8, 2.4, 4.6]) { DoneScene(t: $0) }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Animation: the menu bar daisy glows, the Mac restarts, and Daisywheel comes back ready.")
        VStack(alignment: .leading, spacing: 12) {
          Summary(symbol: "keyboard", title: "Your key", value: "\((Modifier(rawValue: trigger) ?? .shift).symbol) while dragging")
          Summary(symbol: "folder", title: "Copies go", value: state.folders.isEmpty ? "to Downloads" : "next to the originals")
          Summary(symbol: "wifi.slash", title: "Privacy", value: "Nothing leaves your Mac")
          Toggle(isOn: Binding(get: { state.loginStatus == .enabled || state.loginStatus == .requiresApproval },
                               set: { app.setLaunchAtLogin($0) })) {
            VStack(alignment: .leading, spacing: 1) {
              Text("Open at login").font(.system(size: 13, weight: .semibold))
              Text("So the wheel is there after a restart").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
          }
          .toggleStyle(SunSwitchStyle())
          .padding(.top, 4)
          if state.loginStatus == .requiresApproval {
            Text("Allow Daisywheel in System Settings › Login Items to finish.").font(.system(size: 11.5)).foregroundStyle(Brand.amber)
          }
        }
        .padding(18)
        .frame(width: 290, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Brand.paper.opacity(0.96)))
        .shadow(color: .black.opacity(0.14), radius: 16, y: 6)
      }
    }
  }

  struct Summary: View {
    let symbol: String, title: String, value: String
    var body: some View {
      HStack(spacing: 10) {
        Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.sunText).frame(width: 20)
        Text(title).font(.system(size: 12.5)).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
        Text(value).font(.system(size: 12.5, weight: .semibold))
      }
      .accessibilityElement(children: .combine)
    }
  }
}

/// Our own switch (Sun when on): looks the same everywhere, including offscreen renders.
/// Our switch, used everywhere instead of the system one: on macOS 26 each system `.switch` on screen costs
/// ~150 MB of graphics memory (Notchpod finding, measured here too). A Button, so Space toggles it; VoiceOver
/// hears a switch with its on/off value.
struct SunSwitchStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button { configuration.isOn.toggle() } label: {
      HStack {
        configuration.label
        Spacer(minLength: 12)
        Capsule().fill(configuration.isOn ? AnyShapeStyle(Brand.sunGradient) : AnyShapeStyle(Color.primary.opacity(0.16)))
          .frame(width: 40, height: 24)
          .overlay(Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1.5, y: 1).padding(2.5)
            .offset(x: configuration.isOn ? 8 : -8))
          .animation(Motion.press, value: configuration.isOn)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityRemoveTraits(.isButton)
    .accessibilityAddTraits(.isToggle)
    .accessibilityValue(configuration.isOn ? "on" : "off")
  }
}

// MARK: - Page 3: live practice

struct PracticeStage: View {
  let app: AppDelegate
  let tour: TourModel
  @AppStorage("trigger") private var trigger = Modifier.shift.rawValue
  @State private var burst = false
  @State private var dragging = false

  var body: some View {
    let p = tour.tour.practice, key = (Modifier(rawValue: trigger) ?? .shift).symbol
    StageFrame {
      ZStack {
        // Ghost hint: the gesture loops beside the card until you start dragging; then a quiet before/after loop.
        if p == .waiting && !dragging {
          DemoClock(duration: 4.8, keyframes: [1.0, 2.0, 2.9, 3.6]) { GhostHint(t: $0, key: key) }
            .accessibilityHidden(true)
        } else if p.isDone {
          DemoClock(duration: 2.4, keyframes: [0.6, 1.4]) { ResultLoop(t: $0, name: p.savedName) }
            .accessibilityHidden(true)
        }
        if p.isDone { Burst(on: burst).frame(width: 240, height: 240).position(x: 150, y: 160) }
        PracticeCard(done: p.isDone) { dragging = true; app.beginPracticeDrag() } onEnd: { dragging = false }
          .position(x: 150, y: 165)
        VStack(alignment: .leading, spacing: 12) {
          Check(n: 1, text: "Drag the photo", done: p != .waiting)
          Check(n: 2, text: "Tap \(key) while you hold it", done: p != .waiting)
          Check(n: 3, text: "Drop it on JPG", done: p.isDone)
          if case .converted(let name) = p {
            Label("Saved \(name) next to Daisy.png", systemImage: "checkmark.circle.fill")
              .font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.leaf)
              .padding(.top, 6)
          } else {
            Text(p == .wheelOpened ? "The wheel is open: drop on any petal." : "Tip: start dragging first, then tap \(key).")
              .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 6)
          }
        }
        .padding(20)
        .frame(width: 290, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Brand.paper.opacity(0.95)))
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .position(x: 510, y: 165)
      }
      .frame(width: 680, height: 340)
    }
    .onChange(of: p.isDone) { _, done in if done { withAnimation(Motion.resolve(Motion.success)) { burst = true } } }
  }

  struct Check: View {
    let n: Int, text: String, done: Bool
    var body: some View {
      HStack(spacing: 10) {
        ZStack {
          Circle().fill(done ? AnyShapeStyle(Brand.leaf) : AnyShapeStyle(Color.primary.opacity(0.08)))
          if done { Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white) }
          else { Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary) }
        }
        .frame(width: 22, height: 22)
        Text(text).font(.system(size: 14, weight: done ? .semibold : .regular))
      }
      .animation(Motion.resolve(Motion.success), value: done)
      .accessibilityElement(children: .combine)
      .accessibilityValue(done ? "done" : "to do")
    }
  }
}

extension Tour.Practice {
  var savedName: String { if case .converted(let n) = self { n } else { "Daisy.jpg" } }
}

/// A see-through hand shows the gesture: pick up the photo, tap the key, the wheel blooms, drop on JPG.
struct GhostHint: View {
  let t: Double
  let key: String
  var body: some View {
    let from = CGPoint(x: 160, y: 150), to = CGPoint(x: 300, y: 112)
    let move = smooth(ramp(t, 0.5, 1.5)), w = CGPoint(x: to.x, y: to.y)
    let jpg = CGPoint(x: w.x, y: w.y - 101 * 0.34)
    let hand = t < 2.6 ? mix(from, to, move) : mix(to, jpg, smooth(ramp(t, 2.6, 3.0)))
    let keyDown = t >= 1.7 && t < 2.0
    ZStack(alignment: .topLeading) {
      WheelFace(model: .demo("ghost", highlighted: t >= 3.0 ? 0 : nil) { .demo(name: "Daisy.png") }, bloom: ramp(t, 1.85, 2.5))
        .scaleEffect(0.34).frame(width: 136, height: 136).position(w)
        .opacity(0.75 * (t >= 1.85 ? 1 - ramp(t, 3.5, 3.8) : 0))
      RoundedRectangle(cornerRadius: 6).fill(LinearGradient(colors: [Color(hex: 0x8CC8FF), Color(hex: 0x7CC576)], startPoint: .top, endPoint: .bottom))
        .frame(width: 34, height: 34).overlay(DaisyMark(petals: 8).padding(6))
        .position(x: hand.x + 16, y: hand.y + 26).opacity(t >= 0.5 && t < 3.5 ? 0.6 : 0)
      Image(systemName: "hand.point.up.left.fill").font(.system(size: 26)).foregroundStyle(Brand.ink.opacity(0.55))
        .background(Image(systemName: "hand.point.up.left.fill").font(.system(size: 28)).foregroundStyle(.white.opacity(0.7)))
        .scaleEffect(t >= 0.4 && t < 3.5 ? 0.9 : 1)
        .position(x: hand.x + 4, y: hand.y + 12)
        .opacity(inOut(t, 0.1, 4.2))
      Keycap(symbol: key, pressed: keyDown, size: 34).scaleEffect(keyDown ? 1.1 : 1)
        .position(x: 300, y: 262).opacity(inOut(t, 1.3, 2.6) * 0.95)
    }
    .frame(width: 680, height: 340)
    .allowsHitTesting(false)
  }
}

/// After the practice: Daisy.png → Daisy.jpg, with a light sweeping along the arrow.
struct ResultLoop: View {
  let t: Double
  let name: String
  var body: some View {
    HStack(spacing: 6) {
      ForEach(0..<3, id: \.self) { i in
        Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold))
          .foregroundStyle(Brand.sunText.opacity(0.25 + 0.75 * inOut(t, 0.3 * Double(i), 0.3 * Double(i) + 1.0)))
      }
      FileTile(name: name, badge: "JPG", size: 34)
    }
    .position(x: 300, y: 265)
    .frame(width: 680, height: 340)
    .allowsHitTesting(false)
  }
}

/// The practice photo as a real drag source (file URL on the drag pasteboard, copy only).
struct PracticeCard: View {
  var done = false
  let onBegin: () -> Void
  var onEnd: () -> Void = {}
  var body: some View {
    VStack(spacing: 8) {
      Group {
        if let img = NSImage(contentsOf: Practice.sample) { Image(nsImage: img).resizable() }
        else { SampleArt().frame(width: 300, height: 300).scaleEffect(0.44).frame(width: 132, height: 132) }
      }
      .frame(width: 132, height: 132)
      .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white, lineWidth: 3))
      .shadow(color: .black.opacity(0.22), radius: 10, y: 5)
      .rotationEffect(.degrees(-3))
      Text("Daisy.png").font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 8).frame(height: 20).background(Capsule().fill(Brand.paper.opacity(0.9)))
      Label("Drag me", systemImage: "hand.draw").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        .opacity(done ? 0 : 1)
    }
    .overlay { if !Snapshot.active { DragSource(url: Practice.sample, onBegin: onBegin, onEnd: onEnd) } }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Practice photo, Daisy.png. Drag it, then tap your key.")
  }
}

/// A one-shot ring of petals flying outward on success (no loop).
struct Burst: View {
  let on: Bool
  var body: some View {
    let g = WheelGeometry(count: 10, inner: 30, outer: 70)
    ZStack {
      ForEach(0..<10, id: \.self) { i in
        PetalShape(geometry: g, index: i).fill(i.isMultiple(of: 2) ? AnyShapeStyle(Brand.sunGradient) : AnyShapeStyle(Color.white))
          .shadow(color: .black.opacity(0.1), radius: 2)
          .scaleEffect(on ? 1.6 : 0.3)
          .opacity(on ? 0.0 : 1)
      }
    }
    .animation(.easeOut(duration: 1.1), value: on)
    .accessibilityHidden(true)
  }
}

/// AppKit drag source over the SwiftUI card: begins a file drag and tells the app when it starts and ends.
struct DragSource: NSViewRepresentable {
  let url: URL
  let onBegin: () -> Void
  let onEnd: () -> Void
  func makeNSView(context: Context) -> SourceView { let v = SourceView(); update(v); return v }
  func updateNSView(_ v: SourceView, context: Context) { update(v) }
  private func update(_ v: SourceView) { v.url = url; v.onBegin = onBegin; v.onEnd = onEnd }

  final class SourceView: NSView, NSDraggingSource {
    var url: URL?
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    private var down: NSPoint?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { down = convert(e.locationInWindow, from: nil) }
    override func mouseDragged(with e: NSEvent) {
      guard let start = down, let url, FileManager.default.fileExists(atPath: url.path) else { return }
      let p = convert(e.locationInWindow, from: nil)
      guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
      down = nil
      let item = NSDraggingItem(pasteboardWriter: url as NSURL)
      let img = NSImage(contentsOf: url) ?? NSWorkspace.shared.icon(forFile: url.path)
      item.setDraggingFrame(NSRect(x: p.x - 36, y: p.y - 36, width: 72, height: 72), contents: img)
      beginDraggingSession(with: [item], event: e, source: self)
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ s: NSDraggingSession, willBeginAt p: NSPoint) { onBegin() }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { onEnd() }
  }
}
