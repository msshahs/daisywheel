import Foundation
import ImageIO

/// Plain-word errors: what happened and what to do. Shown in the pill, never as a code.
public enum ConvertError: Error, Equatable, LocalizedError {
  case unreadable, tooLarge, tooManyPages, tooManyFrames, encodeFailed, locked, noText, noAudio, noVideo, notAnimated
  case unsupported(String)
  case cantFit(String)
  case limit(String)
  case checkFailed([String])

  public var errorDescription: String? {
    switch self {
    case .unreadable: "Couldn't read this file. It may be damaged, or macOS can't open this format."
    case .tooLarge: "This image is too large (over 150 megapixels)."
    case .tooManyPages: "This PDF has more than 1,000 pages."
    case .tooManyFrames: "This animation has more than 1,000 frames."
    case .encodeFailed: "macOS couldn't write this format. Try another one."
    case .locked: "This PDF is password-protected. Open it in Preview, unlock it, then try again."
    case .noText: "This PDF has no text layer (it may be a scan). Text from scans comes in a later version."
    case .noAudio: "This video has no sound to extract."
    case .noVideo: "This file has no video track."
    case .notAnimated: "This GIF has only one frame. Pick an image format instead."
    case .unsupported(let f): "\(f) can't be made from this file."
    case .cantFit(let s), .limit(let s): s
    case .checkFailed(let lines): "The result didn't match the original, so it wasn't saved. " + lines.joined(separator: " ")
    }
  }
}

/// What we know about a file, for the output check. nil = not measured / doesn't apply.
public struct Facts: Equatable, Sendable {
  public var width: Int?, height: Int?
  public var duration: Double?
  public var videoTracks: Int?, audioTracks: Int?, textTracks: Int?
  public var sampleRate: Double?, channels: Int?
  public var pages: Int?, frames: Int?
  public var hasAlpha: Bool?, hasEXIF: Bool?, hasGPS: Bool?, hasGainMap: Bool?
  public var profile: String?
  public init() {}

  public static func image(_ src: CGImageSource) -> Facts {
    var f = Facts()
    f.frames = CGImageSourceGetCount(src)
    guard let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return f }
    let w = p[kCGImagePropertyPixelWidth] as? Int, h = p[kCGImagePropertyPixelHeight] as? Int
    let o = (p[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
    (f.width, f.height) = o >= 5 ? (h, w) : (w, h) // as displayed
    f.hasAlpha = (p[kCGImagePropertyHasAlpha] as? Bool ?? false) && hasVisibleAlpha(src)
    f.hasEXIF = hasPersonalEXIF(p)
    f.hasGPS = (p[kCGImagePropertyGPSDictionary] as? [CFString: Any]).map { !$0.isEmpty } ?? false
    f.hasGainMap = ImageEngine.gainMapTypes.contains { CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, $0) != nil }
    f.profile = p[kCGImagePropertyProfileName] as? String
    return f
  }

  /// The alpha flag is set on many opaque files (GIFs, screenshots), so look at the pixels of a 256 px thumbnail.
  static func hasVisibleAlpha(_ src: CGImageSource) -> Bool {
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256]
    guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return false }
    let w = img.width, h = img.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return stride(from: 3, to: px.count, by: 4).contains { px[$0] < 250 }
  }

  /// Camera/date info a person would call "photo info" (ImageIO adds a few EXIF keys to every file it writes).
  static func hasPersonalEXIF(_ p: [CFString: Any]) -> Bool {
    let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
    let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
    return exif[kCGImagePropertyExifDateTimeOriginal] != nil || exif[kCGImagePropertyExifLensModel] != nil
      || tiff[kCGImagePropertyTIFFModel] != nil || tiff[kCGImagePropertyTIFFMake] != nil
  }
}

/// Research 13, A2: after every job, compare the result with the source and fail loudly.
public enum OutputCheck {
  public static let durationTolerance = 0.1

  /// Mismatches that make the result wrong. Only fields set in `expected` are compared.
  /// Track counts: having none where the source had some is a failure; fewer is a "what changed" line.
  public static func problems(expected e: Facts, actual a: Facts, sizeTolerance: Int = 0, durationTolerance: Double = durationTolerance) -> [String] {
    var out: [String] = []
    if let w = e.width, let h = e.height {
      if let aw = a.width, let ah = a.height {
        if abs(aw - w) > sizeTolerance || abs(ah - h) > sizeTolerance {
          out.append("Size changed: \(w)×\(h) → \(aw)×\(ah)\((aw == h && ah == w) ? " (turned sideways)" : "").")
        }
      } else { out.append("The result has no picture size.") }
    }
    if let d = e.duration {
      if let ad = a.duration { if abs(ad - d) > durationTolerance { out.append("Length changed: \(secs(d)) → \(secs(ad)).") } }
      else { out.append("The result has no length.") }
    }
    if let v = e.videoTracks, v > 0, (a.videoTracks ?? 0) == 0 { out.append("The picture is missing.") }
    if let s = e.audioTracks, s > 0, (a.audioTracks ?? 0) == 0 { out.append("The sound is missing.") }
    if let r = e.sampleRate, a.sampleRate != r { out.append("Sample rate changed: \(khz(r)) → \(a.sampleRate.map(khz) ?? "none").") }
    if let c = e.channels, a.channels != c { out.append("Channels changed: \(c) → \(a.channels ?? 0).") }
    if let p = e.pages, a.pages != p { out.append("Pages: \(p) → \(a.pages ?? 0).") }
    if let f = e.frames, a.frames != f { out.append("Frames: \(f) → \(a.frames ?? 0).") }
    return out
  }

  /// "What changed" lines for things the target format can't keep (shown in the pill; nothing fails).
  public static func changes(from s: Facts, to o: Facts, output: OutputID? = nil, locationRemoved: Bool = false) -> [String] {
    var out: [String] = []
    if s.hasAlpha == true, o.hasAlpha == false { out.append("Transparency → white background") }
    if (s.frames ?? 1) > 1, (o.frames ?? 1) == 1, s.duration == nil { out.append("Animation → first frame only") }
    if s.hasGPS == true, o.hasGPS != true { out.append(locationRemoved ? "Location removed" : "Location not kept") }
    if s.hasEXIF == true, o.hasEXIF == false { out.append("Photo info (camera, date) not kept\(output.map { " — \($0.label) can't store it" } ?? "")") }
    if s.hasGainMap == true, o.hasGainMap != true { out.append("HDR brightness boost not kept") }
    if let a = s.profile, let b = o.profile, a != b { out.append("Colour profile \(a) → \(b)") }
    if output == .gif, s.frames == 1 || s.duration != nil { out.append("Colours reduced to 256 (GIF limit)") }
    if let a = s.audioTracks, let b = o.audioTracks, b < a { out.append(b == 0 ? "Sound removed" : "Sound tracks \(a) → \(b)") }
    if let a = s.textTracks, let b = o.textTracks, b < a { out.append("Subtitles \(a) → \(b)") }
    if let a = s.sampleRate, let b = o.sampleRate, a != b { out.append("Sample rate \(khz(a)) → \(khz(b))") }
    return out
  }

  static func secs(_ d: Double) -> String { String(format: "%.1f s", d) }
  static func khz(_ r: Double) -> String {
    let k = r / 1000
    return (k == k.rounded() ? String(format: "%.0f", k) : String(format: "%.1f", k)) + " kHz"
  }
}
