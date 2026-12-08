import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

/// Compress (Tools wheel): photos with ImageIO, PDFs with a Quartz filter (images only, text stays vector).
/// Never grows a file: a result that isn't at least 5 % smaller is dropped and the original kept ("already small").
public enum Compress {
  public static let minSaving = 0.05 // keep only if ≥ 5 % smaller
  public static let smallestEdge = 2560
  public static let minEdge = 320    // "fit under" never shrinks a photo below this long edge

  public static func bytes(_ url: URL) -> Int64 {
    Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
  }

  static func mb(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

  /// "4.8 MB → 1.2 MB (−75 %)".
  public static func sizeLine(_ before: Int64, _ after: Int64) -> String {
    let pct = before > 0 ? Int((Double(before - after) / Double(before) * 100).rounded()) : 0
    return "\(mb(before)) → \(mb(after)) (−\(pct) %)"
  }

  /// A batch's "what changed" lines: each file's "4.7 MB → 4.4 MB (−7 %)" folds into one total for the batch,
  /// then the other lines, once each. One file reads as before.
  public static func summary(_ results: [JobResult]) -> [String] {
    var before: Int64 = 0, after: Int64 = 0, sized = false, rest: [String] = []
    for r in results {
      var lines = r.changes
      if r.sources.count == 1, r.outputs.count == 1 {
        let b = bytes(r.sources[0]), a = bytes(r.outputs[0])
        if let i = lines.firstIndex(of: sizeLine(b, a)) { lines.remove(at: i); before += b; after += a; sized = true }
      }
      rest += lines
    }
    var seen = Set<String>()
    return (sized ? [sizeLine(before, after)] : []) + rest.filter { seen.insert($0).inserted }
  }

  public static func alreadySmall(_ name: String, _ size: Int64, under target: Int64? = nil) -> String {
    target.map { "\(name) is already under \(mb($0)) (\(mb(size))): kept the original" }
      ?? "\(name) is already small (\(mb(size))): kept the original"
  }

  /// Plain-word reason when a target can't be reached.
  public static func cantFit(_ target: Int64, best: Int64?, pdf: Bool) -> ConvertError {
    let smallest = best.map { " (smallest: \(mb($0)))" } ?? ""
    return .cantFit(pdf ? "Couldn't get it under \(mb(target)) without turning the text into pictures\(smallest)."
                        : "Couldn't get it under \(mb(target)) without making it tiny\(smallest).")
  }

  // MARK: Photos

  static let lossy: Set<String> = Set([UTType.jpeg, .heic, .heif, UTType("public.avif")].compactMap { $0?.identifier })
  static let lossless: Set<String> = [UTType.png.identifier, UTType.tiff.identifier]

  /// What a compressed photo is saved as. JPG/HEIC/AVIF keep their format (lower quality).
  /// PNG/TIFF keep theirs (smaller only by resizing) unless "any format" is on; then, like formats macOS
  /// can't write (WebP, RAW, PSD, BMP…), they become JPG, or HEIC when they have transparency.
  public static func imageType(source: String, alpha: Bool, anyFormat: Bool) -> UTType {
    if lossy.contains(source) || (lossless.contains(source) && !anyFormat) { return UTType(source)! }
    return alpha ? .heic : .jpeg
  }

  /// Quality and long edge for a preset (nil quality = lossless format, resize only).
  public static func plan(_ tool: ToolID, long: Int, lossy: Bool) -> (edge: Int, quality: Double)? {
    switch tool {
    case .smaller: (long, lossy ? 0.7 : 1)
    case .smallest: (min(long, smallestEdge), lossy ? 0.5 : 1)
    default: nil
    }
  }

  /// Compresses one photo into `folder` as base.ext. nil = already small (nothing written).
  public static func image(_ source: URL, tool: ToolID, options: ConvertOptions = .init(), into folder: URL, base: String) throws -> (url: URL, lines: [String])? {
    let s = try ImageEngine.open(source)
    guard let srcType = CGImageSourceGetType(s.src) as String? else { throw ConvertError.unreadable }
    let inBytes = bytes(source)
    let before = Facts.image(s.src)
    let alpha = before.hasAlpha == true
    let type = imageType(source: srcType, alpha: alpha, anyFormat: options.anyFormat)
    let sameType = type.identifier == srcType
    let ext = sameType ? source.pathExtension : (type.preferredFilenameExtension ?? "jpg")
    let output = OutputID.allCases.first { $0.imageType == type }
    let lossyOut = lossy.contains(type.identifier)
    let long = max(s.width, s.height)
    let goal = options.fitBytes ?? tool.target // Shortcuts "Fit under X MB" passes any size
    if let t = goal, inBytes <= t { throw Skip.alreadySmall(alreadySmall(source.lastPathComponent, inBytes, under: t)) }

    // Metadata as in Convert (orientation, profile, EXIF, GPS), or only orientation + dpi when stripping.
    var meta = s.props.filter { $0.value is [AnyHashable: Any] || [kCGImagePropertyOrientation, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight].contains($0.key) }
    if options.stripInfo { meta = meta.filter { [kCGImagePropertyOrientation, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight].contains($0.key) } }
    var picture: (edge: Int, image: CGImage)?
    func image(_ edge: Int) throws -> CGImage {
      if let p = picture, p.edge == edge { return p.image }
      picture = nil // never hold two sizes of the picture at once
      var img: CGImage
      if edge >= long { img = try ImageEngine.decoded(s) } else {
        // Pixels stay as stored and the orientation tag travels, so the picture shows the same way up.
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: false,
                                     kCGImageSourceThumbnailMaxPixelSize: edge, kCGImageSourceShouldCacheImmediately: true]
        guard let t = CGImageSourceCreateThumbnailAtIndex(s.src, 0, opts as CFDictionary) else { throw ConvertError.unreadable }
        img = t
      }
      if alpha, type == .jpeg { img = try ImageEngine.flattened(img) }
      picture = (edge, img)
      return img
    }
    func encode(_ edge: Int, _ q: Double) throws -> Data {
      try Task.checkCancellation() // Stop on the pill ends a long "fit under" search between attempts
      return try autoreleasepool { try encodeOnce(edge, q) } // each attempt's encoder buffers go before the next
    }
    func encodeOnce(_ edge: Int, _ q: Double) throws -> Data {
      let img = try image(edge)
      let data = NSMutableData()
      guard let dst = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw ConvertError.encodeFailed }
      var props = meta
      if lossyOut { props[kCGImageDestinationLossyCompressionQuality] = q }
      if edge < long, var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
        exif[kCGImagePropertyExifPixelXDimension] = img.width; exif[kCGImagePropertyExifPixelYDimension] = img.height
        props[kCGImagePropertyExifDictionary] = exif
      }
      CGImageDestinationAddImage(dst, img, props as CFDictionary)
      if edge >= long, !options.stripInfo, [UTType.jpeg, .heic].contains(type) { ImageEngine.copyGainMap(from: s.src, to: dst) }
      guard CGImageDestinationFinalize(dst) else { throw ConvertError.encodeFailed }
      return data as Data
    }

    var best: (data: Data, edge: Int)
    if let p = plan(tool, long: long, lossy: lossyOut) {
      best = (try encode(p.edge, p.quality), p.edge)
    } else if let t = goal {
      best = try fit(t, long: long, lossy: lossyOut, encode: encode)
    } else { throw ConvertError.unsupported(tool.label) }

    // Output check: readable, same shape (scaled), really smaller.
    guard let out = CGImageSourceCreateWithData(best.data as CFData, nil) else { throw ConvertError.checkFailed(["The result can't be read back."]) }
    let after = Facts.image(out)
    let img = try image(best.edge)
    var expected = Facts()
    (expected.width, expected.height) = s.orientation >= 5 ? (img.height, img.width) : (img.width, img.height)
    var problems = OutputCheck.problems(expected: expected, actual: after)
    if let t = goal, Int64(best.data.count) > t { problems.append("Still over \(mb(t)).") }
    if options.stripInfo, after.hasGPS == true { problems.append("Location is still in the file.") }
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    let outBytes = Int64(best.data.count)
    guard Double(outBytes) <= Double(inBytes) * (1 - minSaving) else { throw Skip.alreadySmall(alreadySmall(source.lastPathComponent, inBytes)) }

    let url = folder.appendingPathComponent(base + "." + ext)
    try best.data.write(to: url, options: .withoutOverwriting)
    var lines = [sizeLine(inBytes, outBytes)]
    if best.edge < long { lines.append("Resized to \(expected.width!)×\(expected.height!)") }
    if !sameType {
      let from = source.pathExtension.uppercased(), to = output?.label ?? ext.uppercased()
      lines.append(lossless.contains(srcType) ? "Saved as \(to) (much smaller than \(from))" : "Saved as \(to) (macOS can't write \(from))")
    }
    var changes = OutputCheck.changes(from: before, to: after, output: output)
    if options.stripInfo {
      changes.removeAll { $0.hasPrefix("Location") || $0.hasPrefix("Photo info") }
      if before.hasGPS == true || before.hasEXIF == true { changes.append("Camera info and location removed") }
    }
    return (url, lines + changes)
  }

  /// Highest quality (then the largest size) whose result fits under `target`. Lossy: quality 0.92 → 0.3 by
  /// binary search, then shrink the long edge. Lossless: shrink only.
  static func fit(_ target: Int64, long: Int, lossy: Bool, encode: (Int, Double) throws -> Data) throws -> (data: Data, edge: Int) {
    var edge = long
    var smallest: Int64?
    for _ in 0..<8 {
      let low = try encode(edge, lossy ? 0.3 : 1)
      smallest = min(smallest ?? .max, Int64(low.count))
      if Int64(low.count) <= target {
        guard lossy else { return (low, edge) }
        let top = try encode(edge, 0.92)
        if Int64(top.count) <= target { return (top, edge) }
        var lo = 0.3, hi = 0.92, best = low
        for _ in 0..<6 {
          let mid = (lo + hi) / 2
          let d = try encode(edge, mid)
          if Int64(d.count) <= target { lo = mid; best = d } else { hi = mid }
        }
        return (best, edge)
      }
      // Bytes scale roughly with pixel count: aim 5 % under.
      edge = Int(Double(edge) * (Double(target) / Double(low.count)).squareRoot() * 0.95)
      if edge < minEdge { break }
    }
    throw cantFit(target, best: smallest, pdf: false)
  }

  // MARK: PDF

  /// Image resolution (dpi) and JPEG quality per attempt. Text, vector art and links are never touched.
  /// `maxPixels` (0 = no cap) caps a picture's long side, for PDFs whose pages are poster-sized.
  public static func pdfLadder(_ tool: ToolID) -> [(dpi: Double, quality: Double, maxPixels: Int)] {
    switch tool {
    case .smaller: [(150, 0.7, 0)]
    case .smallest: [(100, 0.5, 0)]
    default: [(150, 0.7, 0), (120, 0.6, 0), (100, 0.5, 0), (72, 0.45, 2400), (60, 0.35, 1600)]
    }
  }

  /// A Quartz filter like Preview's "Reduce File Size", with our resolution and quality.
  static func filter(dpi: Double, quality: Double, maxPixels: Int = 0) -> QuartzFilter? {
    QuartzFilter(properties: [
      "Domains": ["Applications": true], "FilterType": 1, "Name": "Daisywheel Compress",
      "FilterData": ["ColorSettings": ["ImageSettings": [
        "Compression Quality": quality, "ImageCompression": "ImageJPEGCompress",
        "ImageScaleSettings": ["ImageResolution": dpi, "ImageScaleInterpolate": true, "ImageSizeMax": maxPixels, "ImageSizeMin": 0],
      ]]],
    ])
  }

  /// Compresses a PDF's pictures into `target`, keeping every page, the text layer and the links.
  @discardableResult
  public static func pdf(_ source: URL, tool: ToolID, at target: URL, fitBytes: Int64? = nil) throws -> [String] {
    let goal = fitBytes ?? tool.target
    _ = try PDFEngine.open(source) // password and page-count rules
    guard let doc = PDFDocument(url: source) else { throw ConvertError.unreadable }
    let inBytes = bytes(source)
    if let t = goal, inBytes <= t { throw Skip.alreadySmall(alreadySmall(source.lastPathComponent, inBytes, under: t)) }
    let text = PDFEngine.words(doc), links = PDFEngine.links(doc)
    var smallest: Int64?
    var used: (dpi: Double, quality: Double, maxPixels: Int)?
    for step in pdfLadder(tool) {
      guard let f = filter(dpi: step.dpi, quality: step.quality, maxPixels: step.maxPixels),
            doc.write(to: target, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): f]) else { throw ConvertError.encodeFailed }
      let size = bytes(target)
      smallest = min(smallest ?? .max, size)
      if let t = goal, size > t { continue }
      used = step
      break
    }
    if let t = goal, used == nil { throw cantFit(t, best: smallest, pdf: true) }
    // Output check: same pages, same words, same links.
    guard let out = PDFDocument(url: target) else { throw ConvertError.checkFailed(["The result can't be read back."]) }
    var problems: [String] = []
    if out.pageCount != doc.pageCount { problems.append("Pages: \(doc.pageCount) → \(out.pageCount).") }
    if PDFEngine.words(out) != text { problems.append("The text layer changed.") }
    if PDFEngine.links(out) != links { problems.append("Links: \(links) → \(PDFEngine.links(out)).") }
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    let outBytes = bytes(target)
    guard Double(outBytes) <= Double(inBytes) * (1 - minSaving) else { throw Skip.alreadySmall(alreadySmall(source.lastPathComponent, inBytes)) }
    return [sizeLine(inBytes, outBytes), "Pictures at \(Int(used!.dpi)) dpi; text and links kept"]
  }
}

/// Not an error: the job had nothing to do. The pill shows the line; nothing is saved.
public enum Skip: Error, Equatable, LocalizedError {
  case alreadySmall(String)
  public var errorDescription: String? { if case .alreadySmall(let s) = self { s } else { nil } }
}
