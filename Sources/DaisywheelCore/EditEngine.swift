import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision
import VideoToolbox

/// A rectangle in a picture as fractions of its upright size (0…1, top-left origin), so one setting fits every file of a batch.
public struct NRect: Codable, Equatable, Hashable, Sendable {
  public var x, y, w, h: Double
  public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
  public static let full = NRect(x: 0, y: 0, w: 1, h: 1)
  /// Width/height may be negative while dragging (an arrow points back); `standard` makes them positive and clamps to 0…1.
  public var standard: NRect {
    let x0 = max(0, min(x, x + w)), y0 = max(0, min(y, y + h)), x1 = min(1, max(x, x + w)), y1 = min(1, max(y, y + h))
    return NRect(x: x0, y: y0, w: max(0, x1 - x0), h: max(0, y1 - y0))
  }
  /// In pixels, Core Graphics style (bottom-left origin).
  func cg(_ width: Int, _ height: Int) -> CGRect {
    CGRect(x: x * Double(width), y: (1 - y - h) * Double(height), width: w * Double(width), height: h * Double(height))
  }
}

public struct RGBA: Codable, Equatable, Hashable, Sendable {
  public var r, g, b, a: Double
  public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
  var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
  public static let white = RGBA(1, 1, 1), black = RGBA(0, 0, 0), sun = RGBA(1, 0.85, 0.38), red = RGBA(0.92, 0.2, 0.2)
}

public enum RedactStyle: String, Codable, CaseIterable, Sendable { case black, blur }

/// One annotation: an arrow (from the rect's origin to its far corner), a box, a highlight or a text label.
public struct Mark: Codable, Equatable, Hashable, Sendable, Identifiable {
  public enum Kind: String, Codable, CaseIterable, Sendable { case arrow, box, highlight, text }
  public var id = UUID()
  public var kind: Kind
  public var rect: NRect
  public var text = ""
  public var color = RGBA.red
  public init(kind: Kind, rect: NRect, text: String = "", color: RGBA = .red) { self.kind = kind; self.rect = rect; self.text = text; self.color = color }
}

public enum Resize: Codable, Equatable, Hashable, Sendable {
  case longEdge(Int)      // never enlarges
  case percent(Double)
  case size(Int, Int)     // exact pixels
  case iconSet            // 16…1024 px PNGs + an .icns, in a folder
}

/// What an editor (or a one-drop tool) asks for. Codable, so recipes can store it.
public enum Edit: Codable, Equatable, Hashable, Sendable {
  case resize(Resize)
  case crop(NRect)
  case turn(quarters: Int, flipH: Bool, flipV: Bool)
  case removeBackground
  case redact(boxes: [NRect], faces: Bool, text: Bool, style: RedactStyle) // faces/text: found again in every file
  case annotate([Mark])
  case background(RGBA, padding: Double)                                    // padding: share of the long edge per side
  case pages([Int])      // Organize: the pages to keep, in their new order (0-based)
  case extract([Int])    // Extract: these pages into a new PDF
  case trim(start: Double, end: Double)
  case cropVideo(NRect)
  case speed(Double)
  case mute
  case snapshot(at: Double)
  case normalize(lufs: Double)
  case channels(mono: Bool)

  /// The one-drop edit for this file (Mono/Stereo looks at its channels).
  public static func instant(_ t: ToolID, for url: URL) -> Edit? {
    instant(t, channels: t == .channels ? Int((try? AVAudioFile(forReading: url))?.fileFormat.channelCount ?? 2) : 2)
  }

  /// The edit a one-drop tool runs with (nil = the tool needs an editor).
  public static func instant(_ t: ToolID, channels: Int = 2) -> Edit? {
    switch t {
    case .removeBackground: .removeBackground
    case .mute: .mute
    case .normalize: .normalize(lufs: -16)
    case .channels: .channels(mono: channels != 1)
    default: nil
    }
  }
}

/// Picture edits, Remove Background, text recognition and PDF page edits. The editors' previews call the same
/// `render` on a small copy, so what you see is what is saved.
public enum EditEngine {
  // MARK: Pictures

  /// The upright picture (orientation applied), at most `maxPixel` on the long edge (nil = full size).
  public static func upright(_ url: URL, maxPixel: Int? = nil) throws -> CGImage {
    let s = try ImageEngine.open(url)
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceThumbnailMaxPixelSize: maxPixel ?? max(s.width, s.height), kCGImageSourceShouldCacheImmediately: true]
    guard let img = CGImageSourceCreateThumbnailAtIndex(s.src, 0, opts as CFDictionary) else { throw ConvertError.unreadable }
    return img
  }

  static func context(_ w: Int, _ h: Int, like image: CGImage? = nil) throws -> CGContext {
    let space = image?.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    guard w > 0, h > 0, w * h <= SafetyLimits.maxPixels,
          let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ConvertError.tooLarge }
    ctx.interpolationQuality = .high
    return ctx
  }

  static func image(_ ctx: CGContext) throws -> CGImage {
    guard let img = ctx.makeImage() else { throw ConvertError.encodeFailed }
    return img
  }

  /// The pixel size `resize` gives for a w × h picture.
  public static func size(_ r: Resize, _ w: Int, _ h: Int) -> (Int, Int) {
    let long = Double(max(w, h))
    switch r {
    case .longEdge(let px): let s = min(1, Double(px) / long); return (max(1, Int((Double(w) * s).rounded())), max(1, Int((Double(h) * s).rounded())))
    case .percent(let p): return (max(1, Int((Double(w) * p / 100).rounded())), max(1, Int((Double(h) * p / 100).rounded())))
    case .size(let a, let b): return (max(1, a), max(1, b))
    case .iconSet: return (1024, 1024)
    }
  }

  /// Faces and text Vision finds in the picture, as boxes (padded a little so nothing peeks out).
  public static func detect(_ image: CGImage, faces: Bool, text: Bool) throws -> [NRect] {
    var requests: [VNRequest] = []
    // The classic detectors: boxes only, no recognition model (the text recognizer alone cost ~120 MB in the memory probe).
    let f = VNDetectFaceRectanglesRequest(), t = VNDetectTextRectanglesRequest()
    if faces { requests.append(f) }
    if text { requests.append(t) }
    guard !requests.isEmpty else { return [] }
    let small = max(image.width, image.height) > 1024 ? try render(.resize(.longEdge(1024)), image) : image // boxes only: no need for every pixel
    try VNImageRequestHandler(cgImage: small).perform(requests)
    let boxes = (faces ? f.results ?? [] : []).map(\.boundingBox) + (text ? t.results ?? [] : []).map(\.boundingBox)
    return boxes.map { b in // Vision: bottom-left origin
      let pad = 0.15 * b.height
      return NRect(x: b.minX - pad, y: 1 - b.maxY - pad, w: b.width + 2 * pad, h: b.height + 2 * pad).standard
    }
  }

  /// One picture edit on an upright CGImage. Pure apart from Vision (Remove Background, Redact's detection).
  public static func render(_ edit: Edit, _ img: CGImage) throws -> CGImage {
    let w = img.width, h = img.height
    switch edit {
    case .resize(let r):
      let (nw, nh) = size(r, w, h)
      let ctx = try context(nw, nh, like: img)
      ctx.draw(img, in: CGRect(x: 0, y: 0, width: nw, height: nh))
      return try image(ctx)
    case .crop(let r):
      let px = r.standard.cg(w, h).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
      guard px.width >= 1, px.height >= 1, let out = img.cropping(to: CGRect(x: px.minX, y: CGFloat(h) - px.maxY, width: px.width, height: px.height))
      else { throw ConvertError.limit("The crop is empty. Drag a bigger area.") }
      return out
    case .turn(let q, let fh, let fv):
      let quarters = ((q % 4) + 4) % 4
      let (nw, nh) = quarters % 2 == 1 ? (h, w) : (w, h)
      let ctx = try context(nw, nh, like: img)
      ctx.translateBy(x: CGFloat(nw) / 2, y: CGFloat(nh) / 2)
      if fh { ctx.scaleBy(x: -1, y: 1) }
      if fv { ctx.scaleBy(x: 1, y: -1) }
      ctx.rotate(by: -CGFloat(quarters) * .pi / 2) // clockwise
      ctx.draw(img, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
      return try image(ctx)
    case .removeBackground:
      return try cutOut(img)
    case .redact(let boxes, let faces, let text, let style):
      let all = boxes + (try detect(img, faces: faces, text: text))
      let ctx = try context(w, h, like: img)
      let full = CGRect(x: 0, y: 0, width: w, height: h)
      ctx.draw(img, in: full)
      for b in all {
        let r = b.standard.cg(w, h).integral.intersection(full)
        guard r.width >= 1, r.height >= 1 else { continue }
        if style == .black { ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(r); continue }
        // Blur: the area shrunk to a few pixels and stretched back (smooth, unreadable at a glance; not safe for secrets).
        guard let part = img.cropping(to: CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height)) else { continue }
        let small = try context(max(2, Int(r.width / 24)), max(2, Int(r.height / 24)), like: img)
        small.draw(part, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
        ctx.draw(try image(small), in: r)
      }
      return try image(ctx)
    case .annotate(let marks):
      let ctx = try context(w, h, like: img)
      ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
      for m in marks { draw(m, in: ctx, w, h) }
      return try image(ctx)
    case .background(let color, let padding):
      let pad = Int((Double(max(w, h)) * max(0, min(padding, 0.5))).rounded())
      let ctx = try context(w + 2 * pad, h + 2 * pad, like: img)
      ctx.setFillColor(color.cg)
      ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
      ctx.draw(img, in: CGRect(x: pad, y: pad, width: w, height: h))
      return try image(ctx)
    default:
      throw ConvertError.unsupported("This edit")
    }
  }

  /// Annotation drawing, sized to the picture so it reads the same on a thumbnail and on the full file.
  static func draw(_ m: Mark, in ctx: CGContext, _ w: Int, _ h: Int) {
    let line = max(2, CGFloat(max(w, h)) / 220)
    ctx.saveGState(); defer { ctx.restoreGState() }
    ctx.setStrokeColor(m.color.cg); ctx.setFillColor(m.color.cg)
    ctx.setLineWidth(line); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    switch m.kind {
    case .arrow:
      let a = CGPoint(x: m.rect.x * Double(w), y: (1 - m.rect.y) * Double(h))
      let b = CGPoint(x: (m.rect.x + m.rect.w) * Double(w), y: (1 - m.rect.y - m.rect.h) * Double(h))
      let angle = atan2(b.y - a.y, b.x - a.x), head = line * 4.5
      ctx.move(to: a); ctx.addLine(to: CGPoint(x: b.x - cos(angle) * head * 0.6, y: b.y - sin(angle) * head * 0.6)); ctx.strokePath()
      ctx.move(to: b)
      ctx.addLine(to: CGPoint(x: b.x - head * cos(angle - 0.45), y: b.y - head * sin(angle - 0.45)))
      ctx.addLine(to: CGPoint(x: b.x - head * cos(angle + 0.45), y: b.y - head * sin(angle + 0.45)))
      ctx.closePath(); ctx.fillPath()
    case .box:
      ctx.stroke(m.rect.standard.cg(w, h).insetBy(dx: line / 2, dy: line / 2))
    case .highlight:
      ctx.setBlendMode(.multiply)
      ctx.setFillColor(m.color.cg.copy(alpha: 0.4) ?? m.color.cg)
      ctx.fill(m.rect.standard.cg(w, h))
    case .text:
      let r = m.rect.standard.cg(w, h)
      let size = max(10, r.height * 0.8)
      let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
      let text = NSAttributedString(string: m.text, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): m.color.cg])
      ctx.setShadow(offset: .zero, blur: size / 6, color: CGColor(gray: 1, alpha: 0.9))
      ctx.textPosition = CGPoint(x: r.minX, y: r.minY + r.height * 0.2)
      CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
    }
  }

  /// Vision's subject lift (the same model as Photos' "Copy Subject"): everything but the subjects becomes transparent.
  static func cutOut(_ img: CGImage) throws -> CGImage {
    let request = VNGenerateForegroundInstanceMaskRequest()
    let handler = VNImageRequestHandler(cgImage: img)
    try handler.perform([request])
    guard let result = request.results?.first, !result.allInstances.isEmpty else {
      throw ConvertError.limit("No clear subject found to cut out. It works best on people, pets and objects in front of a background.")
    }
    let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
    var out: CGImage?
    VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &out)
    guard let out else { throw ConvertError.encodeFailed }
    return out
  }

  /// The words in a picture (Vision, on this Mac), for Copy Text and Convert › TXT.
  public static func text(_ url: URL) throws -> String { try ClipboardConvert.ocr(try upright(url, maxPixel: 4096)) }

  public static func textFile(_ source: URL, at target: URL) throws -> [String] {
    let words = try text(source)
    try Data(words.utf8).write(to: target)
    guard let back = try? String(contentsOf: target, encoding: .utf8), back == words else { throw ConvertError.checkFailed(["The text file can't be read back."]) }
    return ["Read with text recognition on this Mac: check names and numbers"]
  }

  /// Saves a picture edit beside the original's type when macOS can write it, else PNG (transparent) or JPG.
  /// Photo info travels (orientation is baked in). Returns the file and the "what changed" lines.
  public static func image(_ edit: Edit, _ source: URL, into folder: URL, base: String, quality: Double = 0.9) throws -> (url: URL, lines: [String]) {
    let s = try ImageEngine.open(source)
    let before = try upright(source)
    if case .resize(.iconSet) = edit { return try iconSet(before, into: folder, base: base) }
    if case .resize(.longEdge(let px)) = edit, max(before.width, before.height) <= px {
      throw Skip.alreadySmall("\(source.lastPathComponent) is already \(before.width) × \(before.height): nothing to shrink")
    }
    let after = try render(edit, before)
    let opaque: Bool = if case .background(let c, _) = edit { c.a >= 1 } else { false }
    let alpha = edit == .removeBackground || (!opaque && Facts.image(s.src).hasAlpha == true)
    let srcType = CGImageSourceGetType(s.src).map { $0 as String } ?? ""
    let writable = (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(srcType)
    let keepsAlpha = [UTType.png.identifier, UTType.heic.identifier, UTType.tiff.identifier].contains(srcType)
    let type: UTType = writable && (!alpha || keepsAlpha) ? UTType(srcType) ?? .png : alpha ? (srcType == UTType.heic.identifier ? .heic : .png) : .jpeg
    let ext = type.preferredFilenameExtension.map { $0 == "jpeg" ? "jpg" : $0 } ?? "png"
    let url = folder.appendingPathComponent(base + "." + (type.identifier == srcType ? source.pathExtension : ext))
    guard let dst = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw ConvertError.encodeFailed }
    var props = s.props.filter { $0.value is [AnyHashable: Any] }
    props[kCGImagePropertyOrientation] = 1
    var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
    tiff[kCGImagePropertyTIFFOrientation] = 1
    props[kCGImagePropertyTIFFDictionary] = tiff
    if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
      exif[kCGImagePropertyExifPixelXDimension] = after.width; exif[kCGImagePropertyExifPixelYDimension] = after.height
      props[kCGImagePropertyExifDictionary] = exif
    }
    props[kCGImageDestinationLossyCompressionQuality] = quality
    CGImageDestinationAddImage(dst, after, props as CFDictionary)
    guard CGImageDestinationFinalize(dst) else { throw ConvertError.encodeFailed }
    guard let out = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ConvertError.checkFailed(["The result can't be read back."]) }
    let facts = Facts.image(out)
    var expected = Facts(); expected.width = after.width; expected.height = after.height
    let problems = OutputCheck.problems(expected: expected, actual: facts)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    var lines = [describe(edit, before, after)]
    if type.identifier != srcType {
      let name = type == .jpeg ? "JPG" : type.preferredFilenameExtension?.uppercased() ?? "PNG"
      lines.append(alpha && !keepsAlpha && writable ? "Saved as \(name) to keep the transparency" : "Saved as \(name) (macOS can't write \(source.pathExtension.uppercased()))")
    }
    return (url, lines.filter { !$0.isEmpty })
  }

  static func describe(_ edit: Edit, _ a: CGImage, _ b: CGImage) -> String {
    switch edit {
    case .resize, .crop, .turn, .background: "\(a.width) × \(a.height) → \(b.width) × \(b.height)"
    case .removeBackground: "Background removed: transparent around the subject"
    case .redact(_, _, _, let style): style == .black ? "Covered in solid black (safe for secrets)" : "Blurred (fine for faces; don't rely on blur for secrets)"
    case .annotate(let m): "\(m.count) mark\(m.count == 1 ? "" : "s") drawn"
    default: ""
    }
  }

  /// Resize › Icon set: a folder with the PNG sizes macOS and the web use, plus an .icns.
  static func iconSet(_ img: CGImage, into folder: URL, base: String) throws -> (url: URL, lines: [String]) {
    guard img.width == img.height else { throw ConvertError.limit("An icon set needs a square picture (this one is \(img.width) × \(img.height)). Crop it to 1:1 first.") }
    let dir = folder.appendingPathComponent(base + " icons", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let icns = CGImageDestinationCreateWithURL(dir.appendingPathComponent(base + ".icns") as CFURL, "com.apple.icns" as CFString, 10, nil)
    for px in [16, 32, 64, 128, 256, 512, 1024] {
      let one = try render(.resize(.size(px, px)), img)
      guard let d = CGImageDestinationCreateWithURL(dir.appendingPathComponent("icon_\(px)x\(px).png") as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw ConvertError.encodeFailed }
      CGImageDestinationAddImage(d, one, nil)
      guard CGImageDestinationFinalize(d) else { throw ConvertError.encodeFailed }
      if let icns, px >= 16 { CGImageDestinationAddImage(icns, one, nil) }
    }
    if let icns, !CGImageDestinationFinalize(icns) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(base + ".icns")) }
    let made = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).count) ?? 0
    guard made >= 7 else { throw ConvertError.checkFailed(["Only \(made) icon files were written."]) }
    return (dir, ["7 PNG sizes (16–1024 px)" + (made == 8 ? " and an .icns" : "")])
  }

  // MARK: PDF pages

  /// Organize (keep these pages, in this order) and Extract (these pages into a new PDF). Page copies: text, links, forms stay.
  public static func pdf(_ source: URL, pages: [Int], at target: URL, extract: Bool) throws -> [String] {
    let doc = try PDFEngine.document(source)
    guard !pages.isEmpty else { throw ConvertError.limit(extract ? "Pick at least one page to extract." : "Keep at least one page.") }
    guard pages.allSatisfy({ (0..<doc.pageCount).contains($0) }) else { throw ConvertError.limit("Those pages aren't in this PDF.") }
    let out = PDFDocument()
    for p in pages {
      guard let page = doc.page(at: p)?.copy() as? PDFPage else { throw ConvertError.unreadable }
      out.insert(page, at: out.pageCount)
    }
    guard out.write(to: target), let back = PDFDocument(url: target) else { throw ConvertError.encodeFailed }
    let want = pages.compactMap { doc.page(at: $0)?.string }.joined(separator: " ").split(whereSeparator: \.isWhitespace).count
    let got = PDFEngine.words(back).count
    guard back.pageCount == pages.count, got >= want else { throw ConvertError.checkFailed(["Pages: \(pages.count) → \(back.pageCount), words \(want) → \(got)."]) }
    if extract { return ["\(DocEngine.pageList(pages.map { $0 + 1 })) of \(doc.pageCount) in a new PDF"] }
    let removed = doc.pageCount - pages.count, moved = pages != Array(pages.sorted())
    return [removed > 0 ? "\(removed) page\(removed == 1 ? "" : "s") removed" : "", moved ? "Pages reordered" : ""].filter { !$0.isEmpty }
  }

  /// Small page pictures for the Organize / Extract grid.
  public static func thumbnails(_ url: URL, width: CGFloat = 120) throws -> [CGImage] {
    let doc = try PDFEngine.document(url)
    return (0..<min(doc.pageCount, 200)).compactMap { i in
      guard let page = doc.page(at: i) else { return nil }
      let b = page.bounds(for: .cropBox)
      let size = CGSize(width: width, height: width * b.height / max(b.width, 1))
      return page.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
  }
}
