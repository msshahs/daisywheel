import CoreGraphics
import Foundation

/// Which petal a point falls on, and the petal shapes. `offset` is from the wheel centre in y-up coordinates (AppKit).
/// Six or more petals make a full ring, petal 0 at 12 o'clock, then clockwise. Fewer petals fan out over the top,
/// centred on 12 o'clock, each as wide as one sixth of the ring, so a 2-item wheel never looks like an empty disc.
/// The hub is "no petal" (a drop there cancels). Hit areas are whole sectors (forgiving); the drawn petals sit inside them.
public struct WheelGeometry: Sendable {
  public var count: Int
  public var inner: CGFloat
  public var outer: CGFloat
  public static let fullRing = 6
  public init(count: Int = 6, inner: CGFloat = 44, outer: CGFloat = 140) {
    self.count = max(count, 1); self.inner = inner; self.outer = outer
  }

  /// Angular width of one petal, radians.
  public var span: Double { 2 * .pi / Double(max(count, Self.fullRing)) }
  public var isFan: Bool { count < Self.fullRing }

  /// Centre angle of petal `i` in radians (0 = 12 o'clock, clockwise).
  public func angle(of i: Int) -> Double { span * (Double(i) - (isFan ? Double(count - 1) / 2 : 0)) }

  public func petal(at offset: CGPoint) -> Int? {
    let r = hypot(offset.x, offset.y)
    guard r >= inner, r <= outer else { return nil }
    var a = atan2(Double(offset.x), Double(offset.y)) - angle(of: 0) + span / 2 // 0 at the leading edge of petal 0
    a = a.truncatingRemainder(dividingBy: 2 * .pi)
    if a < 0 { a += 2 * .pi }
    let i = Int(a / span)
    return i < count ? i : (isFan ? nil : count - 1) // count - 1: float edge at exactly 2π
  }

  /// More than 80 pt outside the rim: the wheel fades and the original drag keeps going.
  public func isAway(_ offset: CGPoint) -> Bool { hypot(offset.x, offset.y) > outer + 80 }

  /// Widest half-width of a drawn petal: fits its sector with `gap` to spare, and never fatter than a daisy petal.
  public func petalHalfWidth(gap: CGFloat = 4) -> CGFloat {
    let mid = inner + (outer - inner) * 0.58
    return max(8, min(mid * CGFloat(sin(span / 2)) - gap, (outer - inner) * 0.42))
  }

  /// A rounded daisy petal for slot `i`, y-up, centred on the wheel centre. Its base tucks `tuck` pt under the hub.
  public func petalPath(_ i: Int, gap: CGFloat = 4, tuck: CGFloat = 10) -> CGPath {
    let base = inner - tuck, length = outer - base
    let mid = inner + (outer - inner) * 0.58, w = petalHalfWidth(gap: gap)
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 0, y: base))
    p.addCurve(to: CGPoint(x: w, y: mid), control1: CGPoint(x: w * 0.3, y: base + length * 0.08), control2: CGPoint(x: w, y: mid - length * 0.24))
    p.addCurve(to: CGPoint(x: 0, y: outer), control1: CGPoint(x: w, y: mid + length * 0.28), control2: CGPoint(x: w * 0.62, y: outer))
    p.addCurve(to: CGPoint(x: -w, y: mid), control1: CGPoint(x: -w * 0.62, y: outer), control2: CGPoint(x: -w, y: mid + length * 0.28))
    p.addCurve(to: CGPoint(x: 0, y: base), control1: CGPoint(x: -w, y: mid - length * 0.24), control2: CGPoint(x: -w * 0.3, y: base + length * 0.08))
    p.closeSubpath()
    let a = angle(of: i), c = CGFloat(cos(a)), s = CGFloat(sin(a))
    var t = CGAffineTransform(a: c, b: -s, c: s, d: c, tx: 0, ty: 0) // clockwise from 12 o'clock in y-up
    return p.copy(using: &t) ?? p
  }

  /// Where a petal's icon and label go: centre of its widest part, y-up.
  public func labelCentre(of i: Int) -> CGPoint {
    let r = Double(inner + (outer - inner) * 0.56), a = angle(of: i)
    return CGPoint(x: r * sin(a), y: r * cos(a))
  }
}

/// Where the fixed-size wheel panel goes: centred on the cursor, then pushed fully inside the visible frame
/// (menu bar and Dock excluded) of the screen under the cursor. AppKit screen coordinates (y-up).
public enum WheelPlacement {
  public struct Screen: Sendable { public var frame: CGRect; public var visible: CGRect
    public init(frame: CGRect, visible: CGRect) { self.frame = frame; self.visible = visible } }

  public static func origin(cursor: CGPoint, size: CGFloat, screens: [Screen]) -> CGPoint {
    var o = CGPoint(x: cursor.x - size / 2, y: cursor.y - size / 2)
    // Closed bounds: a cursor on the very edge (x == maxX) still belongs to its screen. Else the nearest screen.
    let inside = screens.first { $0.frame.minX <= cursor.x && cursor.x <= $0.frame.maxX && $0.frame.minY <= cursor.y && cursor.y <= $0.frame.maxY }
    guard let v = (inside ?? screens.min { distance(cursor, $0.frame) < distance(cursor, $1.frame) })?.visible else { return o }
    o.x = v.width < size ? v.midX - size / 2 : min(max(o.x, v.minX), v.maxX - size)
    o.y = v.height < size ? v.midY - size / 2 : min(max(o.y, v.minY), v.maxY - size)
    return o
  }

  static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
    hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
  }
}
