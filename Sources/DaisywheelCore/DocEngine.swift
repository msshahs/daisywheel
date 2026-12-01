import AppKit // the text system (NSAttributedString import, NSLayoutManager); the only Core file that needs it
import CoreGraphics
import Foundation
import PDFKit
import Vision

/// Word ↔ PDF. Word → PDF: the macOS text system reads DOCX/DOC/RTF and lays it out on pages (real text,
/// fonts, bold/italic, lists, tables, pictures). PDF → Word: editable text rebuilt from the text layer
/// (paragraphs, headings by size, bold/italic), Vision text recognition for scanned pages, pictures for
/// pages with no text. Layout is never pixel-perfect, and the pill says so.
public enum DocEngine {
  public static let a4 = CGSize(width: 595.28, height: 841.89)
  public static let letter = CGSize(width: 612, height: 792)

  static func documentType(_ url: URL) -> NSAttributedString.DocumentType? {
    switch url.pathExtension.lowercased() {
    case "docx": .officeOpenXML
    case "doc": .docFormat
    case "rtf": .rtf
    default: nil
    }
  }

  /// "a4", "letter", or "auto": the document's own size, else Letter in the US and A4 elsewhere.
  public static func pageSize(_ setting: String, document: CGSize?, us: Bool = Locale.current.measurementSystem == .us) -> CGSize {
    switch setting {
    case "a4": return a4
    case "letter": return letter
    default:
      if let d = document, d.width >= 144, d.height >= 144, d.width <= 5000, d.height <= 5000 { return d }
      return us ? letter : a4
    }
  }

  // MARK: Word → PDF

  @discardableResult
  public static func toPDF(_ source: URL, at target: URL, pageSize setting: String = "auto") throws -> [String] {
    guard let type = documentType(source) else { throw ConvertError.unsupported("PDF") }
    var info: NSDictionary?
    let text: NSAttributedString
    do { text = try NSAttributedString(url: source, options: [.documentType: type], documentAttributes: &info) }
    catch { throw ConvertError.unreadable }
    let attrs = info as? [NSAttributedString.DocumentAttributeKey: Any] ?? [:]
    let paper = pageSize(setting, document: (attrs[.paperSize] as? NSValue)?.sizeValue)
    func margin(_ k: NSAttributedString.DocumentAttributeKey) -> CGFloat {
      guard setting == "auto", let m = (attrs[k] as? NSNumber).map({ CGFloat($0.doubleValue) }), m >= 0, m < paper.width / 3 else { return 72 }
      return m
    }
    let margins = NSEdgeInsets(top: margin(.topMargin), left: margin(.leftMargin), bottom: margin(.bottomMargin), right: margin(.rightMargin))
    let pages = try layoutPDF(text, paper: paper, margins: margins, at: target)
    return [pagesLine(pages, paper), "Layout may differ from Word (headers, footers and text boxes aren't kept)"]
  }

  /// "3 pages · A4" for the pill.
  static func pagesLine(_ pages: Int, _ paper: CGSize) -> String {
    let name = paper == a4 ? "A4" : paper == letter ? "Letter" : "\(Int(paper.width.rounded()))×\(Int(paper.height.rounded())) pt"
    return "\(pages) page\(pages == 1 ? "" : "s") · \(name)"
  }

  /// Lays `text` out page by page with TextKit into a new PDF at `target` and runs the output check
  /// (every page there, the words made it). Returns the page count.
  static func layoutPDF(_ text: NSAttributedString, paper: CGSize, margins: NSEdgeInsets, at target: URL) throws -> Int {
    let left = margins.left, right = margins.right, top = margins.top, bottom = margins.bottom
    let storage = NSTextStorage(attributedString: text)
    let layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    let size = CGSize(width: paper.width - left - right, height: paper.height - top - bottom)
    var containers: [NSTextContainer] = []
    var stuck = 0
    while containers.count < SafetyLimits.maxPages {
      let c = NSTextContainer(size: size)
      c.lineFragmentPadding = 0
      layout.addTextContainer(c)
      containers.append(c)
      let range = layout.glyphRange(for: c) // lays out this page
      if NSMaxRange(range) >= layout.numberOfGlyphs { break }
      stuck = range.length == 0 ? stuck + 1 : 0
      if stuck >= 3 { throw ConvertError.limit("Something in this document is larger than a page, so it can't be laid out.") }
    }
    guard containers.count < SafetyLimits.maxPages else { throw ConvertError.tooManyPages }

    var box = CGRect(origin: .zero, size: paper)
    guard let ctx = CGContext(target as CFURL, mediaBox: &box, [kCGPDFContextCreator: "Daisywheel"] as CFDictionary) else { throw ConvertError.encodeFailed }
    let origin = CGPoint(x: left, y: top)
    for c in containers {
      ctx.beginPDFPage(nil)
      let range = layout.glyphRange(for: c)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
      ctx.saveGState()
      ctx.translateBy(x: 0, y: paper.height); ctx.scaleBy(x: 1, y: -1)
      layout.drawBackground(forGlyphRange: range, at: origin)
      layout.drawGlyphs(forGlyphRange: range, at: origin)
      ctx.restoreGState()
      NSGraphicsContext.restoreGraphicsState()
      // Web links stay clickable.
      let chars = layout.characterRange(forGlyphRange: range, actualGlyphRange: nil)
      storage.enumerateAttribute(.link, in: chars) { value, r, _ in
        guard let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)) else { return }
        let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: c)
        ctx.setURL(url as CFURL, for: CGRect(x: rect.minX + left, y: paper.height - top - rect.maxY, width: rect.width, height: rect.height))
      }
      ctx.endPDFPage()
    }
    ctx.closePDF()

    // Output check: every page there, and the words made it (list markers and hyphens may add a few).
    guard let out = PDFDocument(url: target), out.pageCount == containers.count else { throw ConvertError.checkFailed(["The PDF can't be read back."]) }
    let want = text.string.split(whereSeparator: \.isWhitespace).count
    let got = PDFEngine.words(out).count
    guard want == 0 || Double(got) >= Double(want) * 0.9 else { throw ConvertError.checkFailed(["Only \(got) of \(want) words made it into the PDF."]) }
    return out.pageCount
  }

  /// Clipboard text → PDF: the same layout as Word → PDF, through a temporary RTF file.
  static func pdf(from text: NSAttributedString) throws -> Data {
    guard text.length > 0, let rtf = text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:])
    else { throw ConvertError.limit("The clipboard's text is empty.") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try rtf.write(to: dir.appendingPathComponent("Clipboard.rtf"))
    try toPDF(dir.appendingPathComponent("Clipboard.rtf"), at: dir.appendingPathComponent("Clipboard.pdf"))
    return try Data(contentsOf: dir.appendingPathComponent("Clipboard.pdf"))
  }

  // MARK: PDF → Word

  struct Run: Equatable { var text: String; var font: String?; var size: CGFloat; var bold = false; var italic = false }
  struct Line { var runs: [Run]; var rect: CGRect; var size: CGFloat; var text: String }
  struct Paragraph { var runs: [Run]; var size: CGFloat; var level: Int? = nil }
  enum PageContent { case text([Paragraph]), picture(Data, Int, Int) }

  @discardableResult
  public static func toWord(_ source: URL, at target: URL) throws -> [String] {
    let doc = try PDFEngine.document(source)
    guard let cg = doc.documentRef else { throw ConvertError.unreadable }
    var pages: [PageContent] = []
    var ocrPages: [Int] = [], picturePages: [Int] = [], mixedPages = 0
    for i in 0..<doc.pageCount {
      try Task.checkCancellation()
      guard let page = doc.page(at: i), let cgPage = cg.page(at: i + 1) else { throw ConvertError.unreadable }
      let images = hasImages(cgPage)
      let text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if text.count >= 20 || (!text.isEmpty && !images) {
        pages.append(.text(paragraphs(lines(page))))
        if images { mixedPages += 1 }
        continue
      }
      // No text layer: a scan or a picture. Read it with Vision; if there's no text, keep the page as a picture.
      let image = try PDFEngine.render(cgPage)
      let read = try recognize(image)
      if read.flatMap(\.runs).map(\.text).joined(separator: " ").split(separator: " ").count >= 3 {
        pages.append(.text(read)); ocrPages.append(i + 1)
      } else {
        pages.append(.picture(try jpeg(image), image.width, image.height)); picturePages.append(i + 1)
      }
    }
    let first = doc.page(at: 0)!.bounds(for: .cropBox)
    let rotated = (doc.page(at: 0)!.rotation % 180) != 0
    let (data, words) = try docx(pages, page: rotated ? CGSize(width: first.height, height: first.width) : first.size)
    try data.write(to: target, options: .withoutOverwriting)

    // Output check: Word's reader (AppKit) opens it and finds our words.
    guard let back = try? NSAttributedString(url: target, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
    else { throw ConvertError.checkFailed(["The Word file can't be read back."]) }
    let got = back.string.split(whereSeparator: \.isWhitespace).count
    guard Double(got) >= Double(words) * 0.9 else { throw ConvertError.checkFailed(["Only \(got) of \(words) words made it into the document."]) }
    var lines = ["Editable text; layout may differ from the PDF"]
    if !ocrPages.isEmpty { lines.append("\(pageList(ocrPages)) read with text recognition: check names and numbers") }
    if !picturePages.isEmpty { lines.append("\(pageList(picturePages)) kept as a picture (no text found)") }
    if mixedPages > 0 { lines.append("Pictures on pages with text aren't copied") }
    return lines
  }

  static func pageList(_ p: [Int]) -> String {
    p.count == 1 ? "Page \(p[0])" : p.count <= 4 ? "Pages " + p.map(String.init).joined(separator: ", ") : "\(p.count) pages"
  }

  /// The page's text lines in reading order, with their fonts and positions.
  static func lines(_ page: PDFPage) -> [Line] {
    guard let all = page.selection(for: page.bounds(for: .cropBox)) else { return [] }
    return all.selectionsByLine().compactMap { sel in
      let text = (sel.string ?? "").trimmingCharacters(in: .newlines)
      guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
      var runs: [Run] = []
      if let a = sel.attributedString {
        a.enumerateAttribute(.font, in: NSRange(location: 0, length: a.length)) { value, r, _ in
          let s = (a.string as NSString).substring(with: r).replacingOccurrences(of: "\n", with: "")
          guard !s.isEmpty else { return }
          runs.append(run(s, font: value as? NSFont))
        }
      }
      if runs.isEmpty { runs = [Run(text: text, font: nil, size: 12)] }
      let size = runs.map(\.size).max() ?? 12
      return Line(runs: runs, rect: sel.bounds(for: page), size: size, text: text)
    }
  }

  static func run(_ s: String, font: NSFont?) -> Run {
    guard let f = font else { return Run(text: s, font: nil, size: 12) }
    let traits = f.fontDescriptor.symbolicTraits, name = f.fontName.lowercased()
    return Run(text: s, font: f.familyName, size: f.pointSize,
               bold: traits.contains(.bold) || name.contains("bold") || name.contains("black") || name.contains("heavy"),
               italic: traits.contains(.italic) || name.contains("italic") || name.contains("oblique"))
  }

  /// Lines → paragraphs: a new one after a gap, a size change, or a short line that ends a sentence.
  /// Lines in a paragraph are joined with a space; "exam-" + "ple" becomes "example".
  static func paragraphs(_ lines: [Line]) -> [Paragraph] {
    let width = lines.map(\.rect.width).max() ?? 1
    var out: [Paragraph] = []
    var prev: Line?
    for line in lines {
      var newPara = true
      if let p = prev, !out.isEmpty {
        let gap = p.rect.minY - line.rect.maxY
        let sameSize = abs(p.size - line.size) <= 1.5
        let ended = p.rect.width < width * 0.75 && ".!?:".contains(p.text.last ?? " ")
        newPara = gap > 0.6 * max(p.size, line.size) || gap < -p.rect.height || !sameSize || ended
      }
      if newPara {
        out.append(Paragraph(runs: line.runs, size: line.size))
      } else {
        var runs = out[out.count - 1].runs
        if let last = runs.last?.text, last.hasSuffix("-"), line.text.first?.isLowercase == true {
          runs[runs.count - 1].text.removeLast()
        } else if let i = runs.indices.last { runs[i].text += " " }
        out[out.count - 1].runs = merged(runs + line.runs)
      }
      prev = line
    }
    return out
  }

  static func merged(_ runs: [Run]) -> [Run] {
    var out: [Run] = []
    for r in runs {
      if var last = out.last, last.font == r.font, last.size == r.size, last.bold == r.bold, last.italic == r.italic {
        last.text += r.text; out[out.count - 1] = last
      } else { out.append(r) }
    }
    return out
  }

  /// Vision text recognition (on-device), grouped into paragraphs by line gaps.
  static func recognize(_ image: CGImage) throws -> [Paragraph] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.automaticallyDetectsLanguage = true
    try VNImageRequestHandler(cgImage: image).perform([request])
    let obs = (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
    var out: [Paragraph] = []
    var prev: CGRect?
    for o in obs {
      guard let s = o.topCandidates(1).first?.string, !s.isEmpty else { continue }
      let r = o.boundingBox
      let size = max(8, (r.height * CGFloat(image.height) / PDFEngine.renderScale * 0.8).rounded())
      if let p = prev, p.minY - r.maxY < p.height * 0.8, !out.isEmpty {
        out[out.count - 1].runs[0].text += " " + s
      } else {
        out.append(Paragraph(runs: [Run(text: s, font: nil, size: size)], size: size))
      }
      prev = r
    }
    return out
  }

  static func jpeg(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { throw ConvertError.encodeFailed }
    CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    guard CGImageDestinationFinalize(dst) else { throw ConvertError.encodeFailed }
    return data as Data
  }

  /// True when the page draws a picture (an Image XObject in its resources).
  static func hasImages(_ page: CGPDFPage) -> Bool {
    guard let dict = page.dictionary else { return false }
    var res: CGPDFDictionaryRef?, xobj: CGPDFDictionaryRef?
    guard CGPDFDictionaryGetDictionary(dict, "Resources", &res), let res,
          CGPDFDictionaryGetDictionary(res, "XObject", &xobj), let xobj else { return false }
    var found = false
    CGPDFDictionaryApplyBlock(xobj, { _, value, _ in
      var stream: CGPDFStreamRef?
      var name: UnsafePointer<CChar>?
      if CGPDFObjectGetValue(value, .stream, &stream), let stream, let d = CGPDFStreamGetDictionary(stream),
         CGPDFDictionaryGetName(d, "Subtype", &name), let name, String(cString: name) == "Image" { found = true; return false }
      return true
    }, nil)
    return found
  }

  // MARK: DOCX writer (WordprocessingML; structure after Narengi's DOCXWriter, MIT)

  static func esc(_ s: String) -> String {
    var out = ""
    for ch in s.unicodeScalars {
      switch ch {
      case "&": out += "&amp;"; case "<": out += "&lt;"; case ">": out += "&gt;"; case "\"": out += "&quot;"
      case "\t", "\n", "\r": out += " "
      default: if ch.value >= 0x20 && !(0xFFFE...0xFFFF).contains(ch.value) { out.unicodeScalars.append(ch) }
      }
    }
    return out
  }

  /// The .docx package and how many words it holds.
  static func docx(_ pages: [PageContent], page: CGSize) throws -> (Data, Int) {
    // Body size = the size most characters use; clearly bigger paragraphs become headings.
    var chars: [CGFloat: Int] = [:]
    for case .text(let paras) in pages { for p in paras { for r in p.runs { chars[r.size.rounded(), default: 0] += r.text.count } } }
    let body: CGFloat = chars.max { $0.value < $1.value }?.key ?? 12
    let twW = Int(page.width * 20), twH = Int(page.height * 20), margin = 1440
    let textW = Double(twW - 2 * margin) / 1440, textH = Double(twH - 2 * margin) / 1440
    var xml = "", rels = "", words = 0, pics = 0
    for (i, content) in pages.enumerated() {
      if i > 0 { xml += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>" }
      switch content {
      case .text(let paras):
        for p in paras {
          let level: Int? = p.size >= body * 1.6 ? 0 : p.size >= body * 1.25 ? 1 : nil
          xml += "<w:p><w:pPr><w:spacing w:after=\"120\"/>" + (level.map { "<w:outlineLvl w:val=\"\($0)\"/>" } ?? "") + "</w:pPr>"
          for r in p.runs {
            words += r.text.split(whereSeparator: \.isWhitespace).count
            let font = r.font.map { f in "<w:rFonts w:ascii=\"\(esc(f))\" w:hAnsi=\"\(esc(f))\" w:cs=\"\(esc(f))\"/>" } ?? ""
            xml += "<w:r><w:rPr>\(font)\(r.bold ? "<w:b/>" : "")\(r.italic ? "<w:i/>" : "")<w:sz w:val=\"\(Int((r.size * 2).rounded()))\"/></w:rPr>"
              + "<w:t xml:space=\"preserve\">\(esc(r.text))</w:t></w:r>"
          }
          xml += "</w:p>"
        }
      case .picture(_, let w, let h):
        pics += 1
        let (wi, hi) = (Double(w) / 144, Double(h) / 144) // rendered at 144 dpi
        let k = min(textW / wi, textH / hi, 1), emu = 914_400.0
        let cx = Int(wi * k * emu), cy = Int(hi * k * emu)
        rels += "<Relationship Id=\"rIdImage\(pics)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/image\(pics).jpeg\"/>"
        xml += "<w:p><w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/><wp:docPr id=\"\(pics)\" name=\"Page \(i + 1)\"/>"
          + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic><pic:nvPicPr><pic:cNvPr id=\"\(pics)\" name=\"image\(pics).jpeg\"/><pic:cNvPicPr/></pic:nvPicPr>"
          + "<pic:blipFill><a:blip r:embed=\"rIdImage\(pics)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm>"
          + "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>"
      }
    }
    if xml.isEmpty { xml = "<w:p/>" }
    let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    var zip = ZipWriter()
    try zip.add("[Content_Types].xml", text: head + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>")
    try zip.add("_rels/.rels", text: head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rIdDoc\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>")
    try zip.add("word/_rels/document.xml.rels", text: head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(rels)</Relationships>")
    var n = 0
    for case .picture(let data, _, _) in pages { n += 1; try zip.add("word/media/image\(n).jpeg", data: data, compress: false) }
    try zip.add("word/document.xml", text: head + "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><w:body>\(xml)<w:sectPr><w:pgSz w:w=\"\(twW)\" w:h=\"\(twH)\"/><w:pgMar w:top=\"\(margin)\" w:right=\"\(margin)\" w:bottom=\"\(margin)\" w:left=\"\(margin)\" w:header=\"720\" w:footer=\"720\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>")
    return (zip.finalized(), words)
  }
}
