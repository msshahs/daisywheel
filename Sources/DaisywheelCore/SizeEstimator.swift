import Foundation
import ImageIO

/// "JPG ≈ 1.2 MB" on hover. Encodes a small sample once per format and scales by pixel count.
/// Runs only while the wheel is open, on one file, and only when we can already read it (a granted folder).
public enum SizeEstimator {
  public static let sampleEdge = 384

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
          w * h <= SafetyLimits.maxPixels else { return [:] }
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceThumbnailMaxPixelSize: min(sampleEdge, max(w, h))]
    guard let sample = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return [:] }
    let samplePixels = sample.width * sample.height
    var out: [OutputID: Int64] = [:]
    for o in outputs {
      if Task.isCancelled { break }
      if o == .bmp { out[o] = Int64(w * h * 4 + 138); continue } // ImageIO writes 32-bit BMP: exact
      guard let type = o.imageType else { continue }
      let data = NSMutableData()
      guard let dst = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { continue }
      CGImageDestinationAddImage(dst, sample, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
      guard CGImageDestinationFinalize(dst) else { continue }
      out[o] = Int64(extrapolate(sampleBytes: data.length, samplePixels: samplePixels, fullPixels: w * h))
    }
    return out
  }

  /// Estimates for the Compress presets (Smaller, Smallest) of one photo, by the same rules as `Compress.image`.
  /// "Fit under" needs no estimate: its result is at most the target.
  public static func compress(_ url: URL, tools: [ToolID], anyFormat: Bool = false) -> [ToolID: Int64] {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let srcType = CGImageSourceGetType(src) as String?,
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
          w * h <= SafetyLimits.maxPixels else { return [:] }
    let type = Compress.imageType(source: srcType, alpha: p[kCGImagePropertyHasAlpha] as? Bool == true, anyFormat: anyFormat)
    let lossy = Compress.lossy.contains(type.identifier)
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: min(sampleEdge, max(w, h))]
    guard let sample = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return [:] }
    var out: [ToolID: Int64] = [:]
    for t in tools {
      guard !Task.isCancelled, let plan = Compress.plan(t, long: max(w, h), lossy: lossy) else { continue }
      let data = NSMutableData()
      guard let dst = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { continue }
      CGImageDestinationAddImage(dst, sample, [kCGImageDestinationLossyCompressionQuality: plan.quality] as CFDictionary)
      guard CGImageDestinationFinalize(dst) else { continue }
      let k = Double(plan.edge) / Double(max(w, h))
      out[t] = Int64(extrapolate(sampleBytes: data.length, samplePixels: sample.width * sample.height, fullPixels: Int(Double(w * h) * k * k)))
    }
    return out
  }
}
