import CoreGraphics
import CWebP
import Foundation
import ImageIO

/// WebP output through libwebp's encoder (vendored, BSD-3-Clause): ImageIO reads WebP but can't write it.
/// Lossy at the Photo quality setting, transparency kept, orientation baked in, colours converted to sRGB.
/// The simple encoder writes no EXIF, location or colour profile, and the pill says so.
public enum WebP {
  public static let maxSide = 16_383 // the format's limit

  public static func convert(_ source: URL, at target: URL, options: ConvertOptions = .init()) throws -> [String] {
    let s = try ImageEngine.open(source)
    let before = Facts.image(s.src)
    let image = try s.orientation != 1 ? ImageEngine.oriented(s) : ImageEngine.decoded(s)
    try encode(image, quality: options.quality).write(to: target, options: .withoutOverwriting)

    guard let out = CGImageSourceCreateWithURL(target as CFURL, nil) else { throw ConvertError.checkFailed(["The result can't be read back."]) }
    var after = Facts.image(out)
    let (w, h) = s.orientedSize
    var expected = Facts(); expected.width = w; expected.height = h
    let problems = OutputCheck.problems(expected: expected, actual: after)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    after.profile = before.profile // pixels were converted, not tagged: say it in our own words below
    var lines = OutputCheck.changes(from: before, to: after, output: nil)
    if let p = before.profile, !p.contains("sRGB") { lines.append("Colours converted to sRGB") }
    return lines
  }

  /// RGBA → WebP bytes. `quality` 0…1.
  public static func encode(_ image: CGImage, quality: Double) throws -> Data {
    let w = image.width, h = image.height
    guard w > 0, h > 0, w <= maxSide, h <= maxSide else { throw ConvertError.limit("WebP pictures can be at most 16,383 pixels wide and tall.") }
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let drawn = px.withUnsafeMutableBytes { buf -> Bool in
      guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { throw ConvertError.unreadable }
    // Core Graphics draws premultiplied; WebP wants straight alpha.
    for i in stride(from: 0, to: px.count, by: 4) {
      let a = Int(px[i + 3])
      guard a > 0, a < 255 else { continue }
      for c in 0..<3 { px[i + c] = UInt8(min(255, (Int(px[i + c]) * 255 + a / 2) / a)) }
    }
    var out: UnsafeMutablePointer<UInt8>?
    let size = WebPEncodeRGBA(px, Int32(w), Int32(h), Int32(w * 4), Float(min(max(quality, 0), 1) * 100), &out)
    guard size > 0, let out else { throw ConvertError.encodeFailed }
    defer { WebPFree(out) }
    return Data(bytes: out, count: size)
  }

  /// Capability probe: encode a tiny picture and read it back with ImageIO.
  static func probe(_ image: CGImage) -> Bool {
    guard let d = try? encode(image, quality: 0.8), let src = CGImageSourceCreateWithData(d as CFData, nil) else { return false }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)?.width == image.width
  }
}
