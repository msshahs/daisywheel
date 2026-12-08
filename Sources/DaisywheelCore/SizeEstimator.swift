import Foundation
import ImageIO

/// "JPG ≈ 1.2 MB" on hover. Encodes a small sample once per format and scales by pixel count.
/// Runs only while the wheel is open, on one file, and only when we can already read it (a granted folder).
/// A batch's estimate is that file's, scaled by bytes to the batch (`batch`).
public enum SizeEstimator {
  public static let tiles = 4, tileEdge = 128 // a 512 × 512 sample

  /// The picture as it would be saved at `scale`, sampled as 4 × 4 tiles cut across the frame at full detail.
  /// A whole-picture thumbnail packs far more detail per pixel than the full photo and overestimated 2–3×.
  /// ImageIO decodes only the cropped regions, so this stays cheap on a 48 MP photo.
  static func sample(_ src: CGImageSource, w: Int, h: Int, scale k: Double, alpha: Bool) -> CGImage? {
    let n = tiles, t = tileEdge
    if Double(w * h) * k * k <= Double(n * n * t * t) { // small enough: the whole picture at its saved size
      let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                   kCGImageSourceThumbnailMaxPixelSize: max(1, Int(Double(max(w, h)) * k))]
      return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
    guard let full = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
    let space = full.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: n * t, height: n * t, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue) else { return nil }
    ctx.interpolationQuality = .high
    let r = min(Int((Double(t) / k).rounded()), w, h) // a tile's side in the original's pixels
    for i in 0..<n {
      for j in 0..<n {
        let x = (w - r) * (2 * i + 1) / (2 * n), y = (h - r) * (2 * j + 1) / (2 * n)
        guard let tile = full.cropping(to: CGRect(x: x, y: y, width: r, height: r)) else { return nil }
        ctx.draw(tile, in: CGRect(x: i * t, y: j * t, width: t, height: t))
      }
    }
    return ctx.makeImage()
  }

  /// Full-size bytes from encoding `sample`; a 16 px encode measures the fixed part (headers, colour profile).
  static func bytes(_ sample: CGImage, type: String, quality: Double, fullPixels: Int) -> Int64? {
    func encoded(_ img: CGImage) -> Int? {
      let data = NSMutableData()
      guard let dst = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
      CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
      return CGImageDestinationFinalize(dst) ? data.length : nil
    }
    guard let tiny = sample.cropping(to: CGRect(x: 0, y: 0, width: 16, height: 16)),
          let fixed = encoded(tiny), let all = encoded(sample) else { return nil }
    return Int64(extrapolate(sampleBytes: all, samplePixels: sample.width * sample.height, fullPixels: fullPixels, overhead: fixed))
  }

  /// One file's estimate → the whole batch's, scaled by bytes. Only for alike files (one type), e.g. 20 photos.
  public static func batch(_ one: Int64, first: Int64, total: Int64) -> Int64? {
    first > 0 ? Int64((Double(one) * Double(total) / Double(first)).rounded()) : nil
  }

  /// Bytes for the full image from a sample's bytes, by pixel ratio. Never below the container overhead.
  public static func extrapolate(sampleBytes: Int, samplePixels: Int, fullPixels: Int, overhead: Int = 600) -> Int {
    guard samplePixels > 0 else { return 0 }
    let payload = max(0, sampleBytes - overhead)
    return overhead + Int((Double(payload) * Double(fullPixels) / Double(samplePixels)).rounded())
  }

  public static func label(_ bytes: Int64) -> String {
    "≈ " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  /// Estimates for each still-image output. Missing keys = no estimate (unreadable, PDF, etc.).
  public static func estimate(_ url: URL, outputs: [OutputID], quality: Double) -> [OutputID: Int64] {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
          w * h <= SafetyLimits.maxPixels,
          let sample = sample(src, w: w, h: h, scale: 1, alpha: p[kCGImagePropertyHasAlpha] as? Bool == true) else { return [:] }
    var out: [OutputID: Int64] = [:]
    for o in outputs {
      if Task.isCancelled { break }
      if o == .bmp { out[o] = Int64(w * h * 4 + 138); continue } // ImageIO writes 32-bit BMP: exact
      guard let type = o.imageType else { continue }
      out[o] = bytes(sample, type: type.identifier, quality: quality, fullPixels: w * h)
    }
    return out
  }

  /// Estimates for the Compress presets (Smaller, Smallest) of one photo, by the same rules as `Compress.image`.
  /// "Fit under" needs no estimate: its result is at most the target. No estimate when the result wouldn't be
  /// at least `Compress.minSaving` smaller: Compress then keeps the original, so a "smaller copy" figure would lie.
  public static func compress(_ url: URL, tools: [ToolID], anyFormat: Bool = false) -> [ToolID: Int64] {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let srcType = CGImageSourceGetType(src) as String?,
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
          w * h <= SafetyLimits.maxPixels else { return [:] }
    let type = Compress.imageType(source: srcType, alpha: p[kCGImagePropertyHasAlpha] as? Bool == true, anyFormat: anyFormat)
    let lossy = Compress.lossy.contains(type.identifier), alpha = p[kCGImagePropertyHasAlpha] as? Bool == true
    let limit = Double(Compress.bytes(url)) * (1 - Compress.minSaving)
    var out: [ToolID: Int64] = [:]
    for t in tools {
      guard !Task.isCancelled, let plan = Compress.plan(t, long: max(w, h), lossy: lossy) else { continue }
      let k = Double(plan.edge) / Double(max(w, h))
      guard let sample = sample(src, w: w, h: h, scale: k, alpha: alpha),
            let b = bytes(sample, type: type.identifier, quality: plan.quality, fullPixels: Int(Double(w * h) * k * k)),
            Double(b) <= limit else { continue }
      out[t] = b
    }
    return out
  }
}
