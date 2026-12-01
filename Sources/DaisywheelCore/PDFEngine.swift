import CoreGraphics
import Foundation
import ImageIO
import PDFKit

/// PDF ↔ images and PDF → text. Core Graphics for drawing, PDFKit only for the text layer.
public enum PDFEngine {
  /// Pages render at 2× (144 dpi): sharp on Retina, about 1.6k px wide for A4/Letter.
  public static let renderScale: CGFloat = 2

  /// All images → one PDF, one page each, in drop order. Page size = the picture at its own dpi (72 if unset).
  public static func imagesToPDF(_ sources: [URL], at target: URL) throws {
    guard sources.count <= SafetyLimits.maxPages else { throw ConvertError.tooManyPages }
    guard let ctx = CGContext(target as CFURL, mediaBox: nil, nil) else { throw ConvertError.encodeFailed }
    for url in sources {
      let s = try ImageEngine.open(url)
      let image = try s.orientation == 1 ? ImageEngine.decoded(s) : ImageEngine.oriented(s)
      let dpi = (s.props[kCGImagePropertyDPIWidth] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? 72
      var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) * 72 / dpi, height: CGFloat(image.height) * 72 / dpi)
      ctx.beginPage(mediaBox: &box)
      ctx.draw(image, in: box)
      ctx.endPage()
    }
    ctx.closePDF()
    let pages = CGPDFDocument(target as CFURL)?.numberOfPages
    var e = Facts(); e.pages = sources.count
    var a = Facts(); a.pages = pages
    let problems = OutputCheck.problems(expected: e, actual: a)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
  }

  public static func open(_ url: URL) throws -> CGPDFDocument {
    guard let doc = CGPDFDocument(url as CFURL) else { throw ConvertError.unreadable }
    if doc.isEncrypted && !doc.isUnlocked && !doc.unlockWithPassword("") { throw ConvertError.locked }
    guard doc.numberOfPages > 0 else { throw ConvertError.unreadable }
    guard doc.numberOfPages <= SafetyLimits.maxPages else { throw ConvertError.tooManyPages }
    return doc
  }

  /// One image per page into `folder`, named "base 1.png", "base 2.png"… (or "base.png" for a single page).
  /// Returns the written files in page order.
  public static func pdfToImages(_ source: URL, to output: OutputID, in folder: URL, base: String, quality: Double = 0.9) throws -> [URL] {
    guard let type = output.imageType else { throw ConvertError.unsupported(output.label) }
    let doc = try open(source)
    let n = doc.numberOfPages
    var files: [URL] = []
    for i in 1...n {
      guard let page = doc.page(at: i) else { throw ConvertError.unreadable }
      let image = try render(page)
      let url = folder.appendingPathComponent(n == 1 ? "\(base).\(output.ext)" : "\(base) \(i).\(output.ext)")
      guard let dst = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw ConvertError.encodeFailed }
      CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality: quality,
                                              kCGImagePropertyDPIWidth: 72 * renderScale, kCGImagePropertyDPIHeight: 72 * renderScale] as CFDictionary)
      guard CGImageDestinationFinalize(dst) else { throw ConvertError.encodeFailed }
      // Output check: each page reads back at the size we rendered.
      let back = CGImageSourceCreateWithURL(url as CFURL, nil).map(Facts.image) ?? Facts()
      var e = Facts(); e.width = image.width; e.height = image.height
      let problems = OutputCheck.problems(expected: e, actual: back)
      guard problems.isEmpty else { throw ConvertError.checkFailed(["Page \(i):"] + problems) }
      files.append(url)
    }
    return files
  }

  /// Page drawn on white at 2×, with the page's own rotation applied.
  static func render(_ page: CGPDFPage) throws -> CGImage {
    let box = page.getBoxRect(.cropBox)
    let rotated = page.rotationAngle % 180 != 0
    let size = CGSize(width: (rotated ? box.height : box.width) * renderScale, height: (rotated ? box.width : box.height) * renderScale)
    let w = Int(size.width.rounded()), h = Int(size.height.rounded())
    guard w > 0, h > 0, w * h <= SafetyLimits.maxPixels,
          let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw ConvertError.tooLarge }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.scaleBy(x: renderScale, y: renderScale)
    ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: CGSize(width: size.width / renderScale, height: size.height / renderScale)), rotate: 0, preserveAspectRatio: true))
    ctx.drawPDFPage(page)
    guard let image = ctx.makeImage() else { throw ConvertError.unreadable }
    return image
  }

  /// The PDF's text layer as UTF-8 text. Scans (no text layer) fail with a plain reason.
  public static func pdfToText(_ source: URL, at target: URL) throws {
    _ = try open(source)
    guard let doc = PDFDocument(url: source) else { throw ConvertError.unreadable }
    let text = (doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw ConvertError.noText }
    try Data((text + "\n").utf8).write(to: target, options: .withoutOverwriting)
  }
}
