import AppKit
import DaisywheelCore
import SwiftUI

/// Daisywheel's look: crisp white petals around a warm sun centre, on soft paper-and-sky tones (light)
/// or a quiet ink night with ivory petals (dark). One accent, Sun, for the main action, progress and the chosen petal.
enum Brand {
  // Accent. Text on Sun is always Ink (white on yellow fails contrast).
  static let sun = dynamic(light: 0xF6B51E, dark: 0xFFC83D)
  static let sunDeep = dynamic(light: 0xEE8B12, dark: 0xF59E26)
  static let ink = Color(hex: 0x2A2008)
  /// Sun-coloured text that passes 4.5:1 on paper.
  static let sunText = dynamic(light: 0x8F5A00, dark: 0xFFCF5C)
  static let leaf = dynamic(light: 0x2F9E58, dark: 0x4CD47E)
  static let amber = dynamic(light: 0xE08A00, dark: 0xFFB340)
  static let berry = dynamic(light: 0xD93A3A, dark: 0xFF6461)

  // Surfaces.
  static let paper = dynamic(light: 0xFFFBF2, dark: 0x16171D)
  static let sky = dynamic(light: 0xE9F1FF, dark: 0x101523)
  static let petal = dynamic(light: 0xFFFFFF, dark: 0x3A3C46)
  static let petalEdge = dynamicA(light: (0x000000, 0.08), dark: (0xFFFFFF, 0.14))

  static var sunGradient: LinearGradient {
    LinearGradient(colors: [Color(hex: 0xFFD860), Color(hex: 0xF7A21B)], startPoint: .top, endPoint: .bottom)
  }

  // Type scale (SF Pro; Rounded only for the wordmark and petal labels).
  enum Font {
    static let display = SwiftUI.Font.system(size: 30, weight: .bold)
    static let title = SwiftUI.Font.system(size: 22, weight: .bold)
    static let body = SwiftUI.Font.system(size: 14)
    static let petal = SwiftUI.Font.system(size: 13, weight: .bold, design: .rounded)
    static let wordmark = SwiftUI.Font.system(size: 15, weight: .semibold, design: .rounded)
  }

  /// Public source code and the privacy policy, shown in Settings › About.
  static let sourceURL = URL(string: "https://github.com/msshahs/daisywheel")!
  static let privacyURL = URL(string: "https://daisywheel.pages.dev/privacy/")!

  static func dynamic(light: UInt32, dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(hex: dark) : NSColor(hex: light) })
  }
  static func dynamicA(light: (UInt32, CGFloat), dark: (UInt32, CGFloat)) -> Color {
    Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(hex: dark.0, alpha: dark.1) : NSColor(hex: light.0, alpha: light.1) })
  }
}

extension NSAppearance { var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua } }
extension NSColor {
  convenience init(hex: UInt32, alpha: CGFloat = 1) {
    self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
  }
}
extension Color { init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) } }

extension MediaKind {
  var symbol: String {
    switch self {
    case .image: "photo"; case .gif: "livephoto"; case .pdf: "doc.richtext"; case .audio: "waveform"
    case .video: "film"; case .document: "doc.text"; case .sheet: "tablecells"; case .slides: "rectangle.on.rectangle.angled"; case .archive: "doc.zipper"; case .folder: "folder"; case .other: "doc"
    }
  }
}

// MARK: - The daisy

/// The sun centre: a warm disc with florets in a sunflower (golden-angle) spiral. Static, drawn once per size.
/// Drawn with Core Graphics into an NSImage: a SwiftUI `Canvas` here cost ~135 MB of graphics memory on
/// macOS 26 (memory probe, 2026-11-27), more than the rest of the app together.
struct SunCentre: View {
  var florets = true
  var body: some View {
    GeometryReader { geo in
      Image(nsImage: Self.image(size: geo.size, florets: florets)).resizable()
    }
    .accessibilityHidden(true)
  }

  @MainActor private static var cache: [String: NSImage] = [:]

  @MainActor static func image(size: CGSize, florets: Bool) -> NSImage {
    let key = "\(Int(size.width))x\(Int(size.height))\(florets)"
    if let img = cache[key] { return img }
    let img = NSImage(size: size, flipped: false) { rect in
      guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
      let r = min(rect.width, rect.height) / 2, c = CGPoint(x: rect.midX, y: rect.midY)
      ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
      ctx.clip()
      let colors = [0xFFD45A, 0xF6A91C, 0xE88A12].map { NSColor(hex: UInt32($0)).cgColor } as CFArray
      if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.5, 1]) {
        let focus = CGPoint(x: c.x - r * 0.25, y: c.y + r * 0.3) // y-up: the highlight sits upper-left
        ctx.drawRadialGradient(g, startCenter: focus, startRadius: 0, endCenter: focus, endRadius: r * 1.25, options: [.drawsAfterEndLocation])
      }
      guard florets, r > 10 else { return true }
      let n = Int(min(90, r * 1.6)), golden = Double.pi * (3 - sqrt(5))
      for i in 1..<n {
        let d = r * 0.86 * sqrt(Double(i) / Double(n)), a = Double(i) * golden, dot = max(0.8, r * 0.045)
        let p = CGPoint(x: c.x + d * cos(a), y: c.y - d * sin(a))
        ctx.setFillColor(NSColor(hex: 0x9A5A00, alpha: 0.28 + 0.3 * Double(i) / Double(n)).cgColor)
        ctx.fillEllipse(in: CGRect(x: p.x - dot, y: p.y - dot, width: 2 * dot, height: 2 * dot))
      }
      return true
    }
    if cache.count > 32 { cache.removeAll() }
    cache[key] = img
    return img
  }
}

/// A petal of the wheel as a SwiftUI shape (geometry from Core, so drawing and hit-testing agree).
struct PetalShape: Shape {
  let geometry: WheelGeometry
  let index: Int
  func path(in rect: CGRect) -> Path {
    // Core paths are y-up around the centre; flip into SwiftUI's y-down rect.
    var t = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: 1, y: -1)
    return Path(geometry.petalPath(index).copy(using: &t) ?? geometry.petalPath(index))
  }
}

/// The brand mark: white petals around the sun. `bloom` 0…1 opens it petal by petal (welcome page, about).
struct DaisyMark: View {
  var petals = 12
  var bloom: Double = 1
  var body: some View {
    GeometryReader { geo in
      let s = min(geo.size.width, geo.size.height)
      let g = WheelGeometry(count: petals, inner: s * 0.2, outer: s * 0.5)
      ZStack {
        ForEach(0..<petals, id: \.self) { i in
          let p = Self.stagger(bloom, i, petals)
          PetalShape(geometry: g, index: i)
            .fill(LinearGradient(colors: [.white, Color(hex: 0xFFF6E2)], startPoint: .top, endPoint: .bottom))
            .overlay(PetalShape(geometry: g, index: i).stroke(Color.black.opacity(0.07), lineWidth: max(0.5, s / 400)))
            .shadow(color: .black.opacity(0.12), radius: s / 90, y: s / 200)
            .scaleEffect(0.3 + 0.7 * p)
            .rotationEffect(.degrees(-40 * (1 - p)))
            .opacity(min(1, p * 1.6))
        }
        SunCentre().frame(width: s * 0.46, height: s * 0.46)
          .scaleEffect(0.6 + 0.4 * Self.ease(min(1, bloom * 3)))
      }
      .frame(width: geo.size.width, height: geo.size.height)
    }
    .accessibilityHidden(true)
  }

  /// Per-petal progress for a staggered bloom, with a little spring overshoot.
  static func stagger(_ t: Double, _ i: Int, _ n: Int) -> Double {
    let start = 0.55 * Double(i) / Double(max(n - 1, 1)), x = min(max((t - start) / 0.45, 0), 1)
    return ease(x)
  }
  /// easeOutBack: overshoots ~6 %, settles at 1.
  static func ease(_ x: Double) -> Double { let c = 1.4; return 1 + (c + 1) * pow(x - 1, 3) + c * pow(x - 1, 2) }
}

/// Menu bar glyph: a template daisy (outline petals, solid centre) drawn in code, so the system tints it.
enum MenuGlyph {
  static func image(done: Bool = false) -> NSImage {
    let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
      let c = NSPoint(x: rect.midX, y: rect.midY)
      NSColor.black.setStroke(); NSColor.black.setFill()
      for i in 0..<8 {
        let p = NSBezierPath(ovalIn: NSRect(x: -2.3, y: 3.2, width: 4.6, height: 5.4))
        var t = AffineTransform(translationByX: c.x, byY: c.y)
        t.rotate(byDegrees: CGFloat(i) * 45)
        p.transform(using: t)
        p.lineWidth = 1.1
        p.stroke()
      }
      if done { // a tick in the centre for 1.5 s after a conversion
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: c.x - 2.2, y: c.y)); tick.line(to: NSPoint(x: c.x - 0.5, y: c.y - 1.8)); tick.line(to: NSPoint(x: c.x + 2.4, y: c.y + 1.9))
        tick.lineWidth = 1.6; tick.lineCapStyle = .round; tick.lineJoinStyle = .round; tick.stroke()
      } else {
        NSBezierPath(ovalIn: NSRect(x: c.x - 2.6, y: c.y - 2.6, width: 5.2, height: 5.2)).fill()
      }
      return true
    }
    img.isTemplate = true
    img.accessibilityDescription = done ? "Converted" : "Daisywheel"
    return img
  }
}

// MARK: - Controls

/// Capsule buttons. Prominent = Sun with Ink text (the one main action); plain = a quiet tinted capsule.
struct BrandButtonStyle: ButtonStyle {
  var prominent = false
  var wide = false
  var small = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorSchemeContrast) private var contrast

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(small ? .system(size: 12, weight: .semibold) : .system(size: 14, weight: .semibold))
      .foregroundStyle(prominent ? AnyShapeStyle(Brand.ink) : AnyShapeStyle(.primary))
      .padding(.horizontal, small ? 11 : 18).frame(height: small ? 26 : 38)
      .frame(minWidth: wide ? 240 : nil)
      .background {
        if prominent {
          Capsule().fill(Brand.sunGradient)
            .overlay(Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 1).blendMode(.overlay))
            .shadow(color: Color(hex: 0xF0A020).opacity(0.35), radius: 8, y: 3)
        } else {
          Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.14 : 0.07))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.5 : 0.1), lineWidth: 1))
        }
      }
      .contentShape(Capsule())
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .opacity(enabled ? 1 : 0.45)
      .animation(Motion.press, value: configuration.isPressed)
  }
}

/// A key as a keycap (onboarding demos, the key picker).
struct Keycap: View {
  let symbol: String
  var label: String?
  var pressed = false
  var size: CGFloat = 44
  var body: some View {
    VStack(spacing: 1) {
      Text(symbol).font(.system(size: size * 0.38, weight: .medium))
      if let label { Text(label).font(.system(size: max(9, size * 0.2), weight: .medium)).foregroundStyle(.secondary) }
    }
    .foregroundStyle(pressed ? AnyShapeStyle(Brand.ink) : AnyShapeStyle(.primary))
    .frame(minWidth: size, minHeight: size)
    .padding(.horizontal, label == nil ? 0 : 6)
    .background {
      RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        .fill(pressed ? AnyShapeStyle(Brand.sunGradient) : AnyShapeStyle(Brand.petal))
        .shadow(color: .black.opacity(pressed ? 0.08 : 0.18), radius: 0, y: pressed ? 1 : 3)
        .overlay(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).strokeBorder(Brand.petalEdge, lineWidth: 1))
    }
    .offset(y: pressed ? 2 : 0)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label ?? symbol)
  }
}

/// ⓘ next to a row: short help on demand (NotchNook pattern), so the page itself stays clean.
struct InfoButton: View {
  let text: String
  @State private var shown = false
  var body: some View {
    Button { shown.toggle() } label: { Image(systemName: "info.circle").foregroundStyle(.secondary) }
      .buttonStyle(.plain)
      .accessibilityLabel("More info")
      .help(text)
      .popover(isPresented: $shown, arrowEdge: .trailing) {
        Text(text).font(.callout).fixedSize(horizontal: false, vertical: true).frame(width: 260).padding(14)
      }
  }
}

/// The artwork behind the tour: paper and sky with a warm glow and a few large, faint daisies. Static.
struct MeadowBackground: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  var body: some View {
    let dark = scheme == .dark
    ZStack {
      LinearGradient(colors: [Brand.sky, Brand.paper], startPoint: .top, endPoint: .bottom)
      if !reduceTransparency {
        RadialGradient(colors: [Color(hex: 0xFFC83D).opacity(dark ? 0.22 : 0.35), .clear], center: UnitPoint(x: 0.88, y: 0.05),
                       startRadius: 0, endRadius: 420)
        RadialGradient(colors: [Color(hex: 0x7FB2FF).opacity(dark ? 0.16 : 0.22), .clear], center: UnitPoint(x: 0.05, y: 0.95),
                       startRadius: 0, endRadius: 460)
        GeometryReader { g in
          FaintDaisy().frame(width: 300, height: 300).position(x: -20, y: g.size.height * 0.78).opacity(dark ? 0.06 : 0.5)
          FaintDaisy().frame(width: 200, height: 200).position(x: g.size.width + 10, y: g.size.height * 0.62).opacity(dark ? 0.05 : 0.45)
          FaintDaisy().frame(width: 110, height: 110).position(x: g.size.width * 0.9, y: g.size.height * 0.92).opacity(dark ? 0.05 : 0.4)
        }
      }
    }
    .ignoresSafeArea()
    .accessibilityHidden(true)
  }
}

private struct FaintDaisy: View {
  var body: some View {
    GeometryReader { geo in
      let s = min(geo.size.width, geo.size.height), g = WheelGeometry(count: 10, inner: s * 0.18, outer: s * 0.5)
      ZStack {
        ForEach(0..<10, id: \.self) { PetalShape(geometry: g, index: $0).fill(.white) }
        Circle().fill(Color(hex: 0xFFD45A).opacity(0.7)).frame(width: s * 0.36)
      }
    }
  }
}

/// Settings page header and sidebar icon: one colour per page, white symbol on a squircle.
struct SquircleIcon: View {
  let symbol: String
  let colors: [Color]
  var size: CGFloat = 20
  var body: some View {
    RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
      .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
      .overlay(Image(systemName: symbol).font(.system(size: size * 0.52, weight: .semibold)).foregroundStyle(.white))
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}
