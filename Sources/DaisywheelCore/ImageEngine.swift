import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Input limits (after LocalConvert's `SafetyLimits`). Decoding stays in-process, inside the sandbox.
public enum SafetyLimits {
  public static let maxPixels = 150_000_000
  public static let maxPages = 1_000
  public static let maxFrames = 1_000
  public static let maxGIFSeconds = 15.0
}

/// User choices that change the output (Settings › Formats).
public struct ConvertOptions: Sendable, Equatable {
  public var quality: Double = 0.9         // lossy images: 0.6 Compact · 0.8 Balanced · 0.9 High · 1.0 Maximum
  public var stripLocation = false         // remove GPS from converted photos
  public var aacBitrate = 256_000
  public var gifWidth = 640
  public var gifFPS = 10                   // 10 fps = exact 10 cs GIF delays
  public var anyFormat = false             // Compress: PNG/TIFF may become JPG/HEIC
  public var stripInfo = false             // Compress: drop camera info and location
  public var pageSize = "auto"             // Word → PDF: auto, a4, letter
  public var fitBytes: Int64?              // Fit under: any target (Shortcuts); nil = the tool's own
  public init() {}
}

/// ImageIO still-image conversion. Metadata (EXIF, GPS, ICC) travels with the image; orientation is baked in;
/// the HDR gain map is carried to JPG/HEIC/HEIF when the image needs no rotation.
public enum ImageEngine {
  struct Source {
    let src: CGImageSource
    let props: [CFString: Any]
    let width: Int, height: Int
    let orientation: UInt32
    var orientedSize: (Int, Int) { orientation >= 5 ? (height, width) : (width, height) }
  }

  static func open(_ url: URL) throws -> Source {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          CGImageSourceGetCount(src) > 0,
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
    else { throw ConvertError.unreadable }
    guard w * h <= SafetyLimits.maxPixels else { throw ConvertError.tooLarge }
    return Source(src: src, props: props, width: w, height: h,
                  orientation: (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1)
  }

  /// Converts one still image and checks the result. Returns the "what changed" lines.
  @discardableResult
  public static func convert(_ source: URL, to output: OutputID, at target: URL, options: ConvertOptions = .init()) throws -> [String] {
    if output == .webp { return try WebP.convert(source, at: target, options: options) } // ImageIO can't write WebP
    guard let type = output.imageType else { throw ConvertError.unsupported(output.label) }
    let s = try open(source)
    let before = Facts.image(s.src)
    guard let dst = CGImageDestinationCreateWithURL(target as CFURL, type.identifier as CFString, 1, nil)
    else { throw ConvertError.encodeFailed }

    let flatten = s.props[kCGImagePropertyHasAlpha] as? Bool == true && !output.keepsAlpha
    let bake = s.orientation != 1
    // Only the metadata travels; file-level keys (size, depth, alpha) come from the pixels we write.
    var props = s.props.filter { $0.value is [AnyHashable: Any] || [kCGImagePropertyOrientation, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight].contains($0.key) }
    props[kCGImageDestinationLossyCompressionQuality] = options.quality
    if options.stripLocation { props[kCGImagePropertyGPSDictionary] = kCFNull }

    if bake || flatten {
      var image = try bake ? oriented(s) : decoded(s)
      if flatten { image = try flattened(image) }
      if bake {
        props[kCGImagePropertyOrientation] = 1
        var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        props[kCGImagePropertyTIFFDictionary] = tiff
        var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        exif?[kCGImagePropertyExifPixelXDimension] = image.width
        exif?[kCGImagePropertyExifPixelYDimension] = image.height
        if let exif { props[kCGImagePropertyExifDictionary] = exif }
      }
      if options.stripLocation { props.removeValue(forKey: kCGImagePropertyGPSDictionary) }
      CGImageDestinationAddImage(dst, image, props as CFDictionary)
    } else {
      CGImageDestinationAddImageFromSource(dst, s.src, 0, props as CFDictionary)
    }
    if !bake, [.jpg, .heic, .heif].contains(output) { copyGainMap(from: s.src, to: dst) }
    guard CGImageDestinationFinalize(dst) else { throw ConvertError.encodeFailed }

    // Output check: readable, same oriented size.
    guard let out = CGImageSourceCreateWithURL(target as CFURL, nil) else { throw ConvertError.checkFailed(["The result can't be read back."]) }
    let after = Facts.image(out)
    let (w, h) = s.orientedSize
    var expected = Facts(); expected.width = w; expected.height = h
    var problems = OutputCheck.problems(expected: expected, actual: after)
    if options.stripLocation, after.hasGPS == true { problems.append("Location is still in the file.") }
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    return OutputCheck.changes(from: before, to: after, output: output, locationRemoved: options.stripLocation)
  }

  /// Remove Location / Remove Metadata (Tools wheel). Lossless where ImageIO can rewrite the same type;
  /// orientation and the colour profile are always kept, so the picture looks the same.
  @discardableResult
  public static func strip(_ tool: ToolID, _ source: URL, at target: URL) throws -> [String] {
    let s = try open(source)
    guard let type = CGImageSourceGetType(s.src) else { throw ConvertError.encodeFailed }
    // GIF has no EXIF or GPS, and ImageIO can't copy one losslessly: say so instead of "couldn't write this format".
    if UTType(type as String) == .gif { throw ConvertError.limit("A GIF holds no location or camera info: there is nothing to remove.") }
    guard let dst = CGImageDestinationCreateWithURL(target as CFURL, type, 1, nil) else { throw ConvertError.encodeFailed }
    // ImageIO rules (checked on 26.6): ExcludeGPS alone drops *all* metadata, and Orientation can't be combined
    // with ExcludeGPS or Metadata. So pass the metadata we want explicitly, with merge off.
    var options: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true, kCGImageDestinationMergeMetadata: false]
    if tool == .stripMetadata {
      let meta = CGImageMetadataCreateMutable()
      if s.orientation != 1 {
        CGImageMetadataSetValueMatchingImageProperty(meta, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, s.orientation as CFNumber)
      }
      options[kCGImageDestinationMetadata] = meta
      options[kCGImageMetadataShouldExcludeXMP] = true
    } else if let meta = CGImageSourceCopyMetadataAtIndex(s.src, 0, nil) {
      options[kCGImageDestinationMetadata] = meta
    }
    var error: Unmanaged<CFError>?
    if !CGImageDestinationCopyImageSource(dst, s.src, options as CFDictionary, &error) {
      throw ConvertError.encodeFailed
    }
    func check() throws -> (Facts, [String]) {
      guard let out = CGImageSourceCreateWithURL(target as CFURL, nil) else { throw ConvertError.checkFailed(["The result can't be read back."]) }
      let after = Facts.image(out)
      let (w, h) = s.orientedSize
      var expected = Facts(); expected.width = w; expected.height = h
      var problems = OutputCheck.problems(expected: expected, actual: after)
      if after.hasGPS == true { problems.append("Location is still in the file.") }
      let outProps = CGImageSourceCopyPropertiesAtIndex(out, 0, nil) as? [CFString: Any] ?? [:]
      if (outProps[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1 != s.orientation { problems.append("Orientation changed.") }
      if tool == .stripMetadata, Facts.hasPersonalEXIF(outProps) { problems.append("Camera info is still in the file.") }
      return (after, problems)
    }
    var (after, problems) = try check()
    var lines: [String] = []
    // A lossless HEIC copy keeps the capture date whatever the options (ImageIO, macOS 26): save the picture again at
    // high quality with no metadata at all, orientation and HDR gain map kept.
    if tool == .stripMetadata, problems == ["Camera info is still in the file."], [UTType.heic.identifier, UTType.heif.identifier].contains(type as String) {
      try? FileManager.default.removeItem(at: target)
      guard let again = CGImageDestinationCreateWithURL(target as CFURL, type, 1, nil) else { throw ConvertError.encodeFailed }
      let none: [CFString: Any] = [kCGImagePropertyExifDictionary: kCFNull!, kCGImagePropertyTIFFDictionary: kCFNull!, kCGImagePropertyGPSDictionary: kCFNull!,
                                   kCGImagePropertyIPTCDictionary: kCFNull!, kCGImagePropertyOrientation: s.orientation, kCGImageDestinationLossyCompressionQuality: 0.95]
      CGImageDestinationAddImageFromSource(again, s.src, 0, none as CFDictionary)
      copyGainMap(from: s.src, to: again)
      guard CGImageDestinationFinalize(again) else { throw ConvertError.encodeFailed }
      (after, problems) = try check()
      lines.append("Saved again at high quality (HEIC can't drop the date otherwise)")
    }
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    let before = Facts.image(s.src)
    if before.hasGPS == true { lines.append("Location removed") } else if tool == .stripLocation { lines.append("There was no location to remove") }
    if tool == .stripMetadata { lines.append("Camera, date and other photo info removed") }
    return lines
  }

  /// The image with its EXIF orientation applied (pixels rotated, tag becomes 1).
  static func oriented(_ s: Source) throws -> CGImage {
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceThumbnailMaxPixelSize: max(s.width, s.height), kCGImageSourceShouldCacheImmediately: true]
    guard let img = CGImageSourceCreateThumbnailAtIndex(s.src, 0, opts as CFDictionary) else { throw ConvertError.unreadable }
    return img
  }

  static func decoded(_ s: Source) throws -> CGImage {
    guard let img = CGImageSourceCreateImageAtIndex(s.src, 0, nil) else { throw ConvertError.unreadable }
    return img
  }

  /// No alpha in the target: flatten onto white instead of letting transparent pixels turn black.
  static func flattened(_ image: CGImage) throws -> CGImage {
    let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ConvertError.unreadable }
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(rect)
    ctx.draw(image, in: rect)
    guard let out = ctx.makeImage() else { throw ConvertError.unreadable }
    return out
  }

  nonisolated(unsafe) static let gainMapTypes = [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap]

  static func copyGainMap(from src: CGImageSource, to dst: CGImageDestination) {
    for t in gainMapTypes {
      if let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, t) {
        CGImageDestinationAddAuxiliaryDataInfo(dst, t, info)
        return
      }
    }
  }
}
