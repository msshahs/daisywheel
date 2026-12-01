import CoreGraphics

/// Where a window opens: centred horizontally, a little above centre (like macOS), always fully inside `visible`.
public enum WindowPlacement {
  public static func centred(size: CGSize, in visible: CGRect) -> CGPoint {
    let x = visible.minX + (visible.width - size.width) / 2
    let y = visible.minY + (visible.height - size.height) * 0.6 // AppKit y grows upward: 0.6 sits slightly above centre
    return CGPoint(x: min(max(x, visible.minX), max(visible.minX, visible.maxX - size.width)),
                   y: min(max(y, visible.minY), max(visible.minY, visible.maxY - size.height)))
  }
}
