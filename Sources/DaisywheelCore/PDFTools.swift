import CoreGraphics
import Foundation
import PDFKit

/// Tools wheel for PDFs: Merge, Split, Rotate (PDFKit; pages are copied, so text, links and forms stay).
public extension PDFEngine {
  /// The text layer as words, for "nothing changed" checks.
  static func words(_ doc: PDFDocument) -> [Substring] {
    (doc.string ?? "").split(whereSeparator: \.isWhitespace)
  }

  /// Link annotations (web and in-document).
  static func links(_ doc: PDFDocument) -> Int {
    (0..<doc.pageCount).reduce(0) { n, i in
      n + (doc.page(at: i)?.annotations.filter { $0.type == "Link" || $0.url != nil || $0.destination != nil }.count ?? 0)
    }
  }

  static func document(_ url: URL) throws -> PDFDocument {
    _ = try open(url) // password and page-count rules
    guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { throw ConvertError.unreadable }
    if doc.isLocked, !doc.unlock(withPassword: "") { throw ConvertError.locked }
    return doc
  }

  /// PDFs and images → one PDF, in drop order. Images become a page at their own size (as Convert › PDF).
  @discardableResult
  static func merge(_ sources: [URL], at target: URL, scratch: URL) throws -> [String] {
    let out = PDFDocument()
    var expected = 0
    for (i, url) in sources.enumerated() {
      let doc: PDFDocument
      if MediaKind(url: url) == .pdf { doc = try document(url) } else {
        let tmp = scratch.appendingPathComponent("image-\(i).pdf")
        try imagesToPDF([url], at: tmp)
        guard let d = PDFDocument(url: tmp) else { throw ConvertError.unreadable }
        doc = d
      }
      expected += doc.pageCount
      guard expected <= SafetyLimits.maxPages else { throw ConvertError.tooManyPages }
      for p in 0..<doc.pageCount {
        guard let page = doc.page(at: p)?.copy() as? PDFPage else { throw ConvertError.unreadable }
        out.insert(page, at: out.pageCount)
      }
    }
    guard out.write(to: target) else { throw ConvertError.encodeFailed }
    let pages = PDFDocument(url: target)?.pageCount ?? 0
    guard pages == expected else { throw ConvertError.checkFailed(["Pages: \(expected) → \(pages)."]) }
    return ["\(sources.count) files → \(pages) pages, in drop order"]
  }

  /// One PDF per page into `folder` ("base 1.pdf", "base 2.pdf"…). Returns them in page order.
  static func split(_ source: URL, in folder: URL, base: String) throws -> [URL] {
    let doc = try document(source)
    guard doc.pageCount > 1 else { throw ConvertError.limit("This PDF has only one page, so there's nothing to split.") }
    let digits = String(doc.pageCount).count
    return try (0..<doc.pageCount).map { i in
      let one = PDFDocument()
      guard let page = doc.page(at: i)?.copy() as? PDFPage else { throw ConvertError.unreadable }
      one.insert(page, at: 0)
      let n = String(repeating: "0", count: digits - String(i + 1).count) + String(i + 1) // "07" sorts before "10"
      let url = folder.appendingPathComponent("\(base) \(n).pdf")
      guard one.write(to: url), PDFDocument(url: url)?.pageCount == 1 else { throw ConvertError.checkFailed(["Page \(i + 1) couldn't be saved."]) }
      return url
    }
  }

  /// Every page turned 90° clockwise.
  @discardableResult
  static func rotate(_ source: URL, at target: URL) throws -> [String] {
    let doc = try document(source)
    let before = (0..<doc.pageCount).map { doc.page(at: $0)?.rotation ?? 0 }
    for i in 0..<doc.pageCount { doc.page(at: i)?.rotation = (before[i] + 90) % 360 }
    guard doc.write(to: target), let out = PDFDocument(url: target) else { throw ConvertError.encodeFailed }
    let after = (0..<out.pageCount).map { out.page(at: $0)?.rotation ?? -1 }
    guard after == before.map({ ($0 + 90) % 360 }) else { throw ConvertError.checkFailed(["Some pages didn't turn."]) }
    return [doc.pageCount == 1 ? "Turned 90° clockwise" : "\(doc.pageCount) pages turned 90° clockwise"]
  }
}
