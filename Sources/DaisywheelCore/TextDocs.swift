import AppKit
import Foundation
import PDFKit

/// Documents ↔ each other: DOCX/DOC/RTF/HTML/Markdown/TXT/EPUB/PDF in → PDF/DOCX/TXT/HTML/Markdown/EPUB out.
/// Everything is read into one NSAttributedString (Word files through AppKit, the rest through our own small
/// readers, because AppKit's HTML import needs WebKit on the main thread) and written from it.
public enum TextDocs {
  struct Loaded { var text: NSAttributedString; var pictures = 0; var tables = false }

  /// Writes `target` (its extension is `output.ext`) and returns the "what changed" lines. Runs the output check.
  public static func convert(_ source: URL, to output: OutputID, at target: URL, pageSize: String = "auto") throws -> [String] {
    let ext = source.pathExtension.lowercased()
    let src = try load(source)
    let want = words(src.text.string)
    guard want > 0 else { throw ext == "pdf" ? ConvertError.noText : ConvertError.limit("This document has no text to convert.") }
    let title = source.deletingPathExtension().lastPathComponent
    var lines: [String] = []
    switch output {
    case .pdf:
      let paper = DocEngine.pageSize(pageSize, document: nil)
      let pages = try DocEngine.layoutPDF(src.text, paper: paper, margins: NSEdgeInsets(top: 72, left: 72, bottom: 72, right: 72), at: target)
      lines.append(DocEngine.pagesLine(pages, paper))
    case .docx:
      let data = try src.text.data(from: NSRange(location: 0, length: src.text.length),
                                   documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
      try data.write(to: target, options: .withoutOverwriting)
    case .txt: try Data(plain(paragraphs(src.text)).utf8).write(to: target, options: .withoutOverwriting)
    case .html: try Data(html(paragraphs(src.text), title: title).utf8).write(to: target, options: .withoutOverwriting)
    case .md: try Data(markdown(paragraphs(src.text)).utf8).write(to: target, options: .withoutOverwriting)
    case .epub: try epub(paragraphs(src.text), title: title).write(to: target, options: .withoutOverwriting)
    default: throw ConvertError.unsupported(output.label)
    }

    // Output check (PDF checks itself): the result reads back, through the same readers, with the words.
    var keptPictures = 0, lostLinks = false
    if output != .pdf {
      guard let back = try? load(target) else { throw ConvertError.checkFailed(["The \(output.label) file can't be read back."]) }
      let got = words(back.text.string)
      guard Double(got) >= Double(want) * 0.9 else { throw ConvertError.checkFailed(["Only \(got) of \(want) words made it into the \(output.label) file."]) }
      if output == .docx { keptPictures = back.pictures; lostLinks = hasLinks(src.text) && !hasLinks(back.text) }
    }
    if ext == "pdf" { lines.append("Text only; layout may differ from the PDF") }
    else if ["html", "htm", "epub", "docx", "doc", "rtf"].contains(ext), output != .txt { lines.append("Layout may differ (simple documents)") }
    if src.pictures > keptPictures { lines.append(output == .md ? "Pictures aren't kept in Markdown" : "Pictures aren't kept") }
    if lostLinks { lines.append("Links become plain text in Word") }
    if src.tables, !(output == .docx && DocEngine.documentType(source) != nil) { lines.append("Tables become lines of text") }
    return lines
  }

  static func hasLinks(_ t: NSAttributedString) -> Bool {
    var found = false
    t.enumerateAttribute(.link, in: NSRange(location: 0, length: t.length)) { v, _, stop in if v != nil { found = true; stop.pointee = true } }
    return found
  }

  /// Words with at least one letter or digit, so list bullets and dashes don't count.
  static func words(_ s: String) -> Int {
    s.split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }.count
  }

  // MARK: Reading

  static func load(_ url: URL) throws -> Loaded {
    let b = TextBuilder()
    switch url.pathExtension.lowercased() {
    case "md", "markdown": Markdown.read(try string(url), into: b)
    case "html", "htm", "xhtml": HTMLReader.read(try string(url), into: b)
    case "epub": try epub(url, into: b)
    case "pdf": return try pdf(url)
    case "docx", "doc", "rtf":
      let text: NSAttributedString
      do { text = try NSAttributedString(url: url, options: [.documentType: DocEngine.documentType(url)!], documentAttributes: nil) }
      catch { throw ConvertError.unreadable }
      var tables = false
      text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { v, _, stop in
        if let p = v as? NSParagraphStyle, !p.textBlocks.isEmpty { tables = true; stop.pointee = true }
      }
      return Loaded(text: text, pictures: text.string.filter { $0 == "\u{FFFC}" }.count, tables: tables)
    default:
      return Loaded(text: NSAttributedString(string: try string(url), attributes: [.font: TextBuilder.font(TextBuilder.body)]))
    }
    return Loaded(text: b.out, pictures: b.pictures, tables: b.tables)
  }

  /// A text file as a string: UTF-8 (BOM dropped) or UTF-16 with a BOM, else Windows Latin 1.
  static func string(_ url: URL) throws -> String {
    guard Compress.bytes(url) <= Int64(ZipPackage.maxBytes) else { throw ConvertError.limit("This file is larger than 200 MB.") }
    return text(try Data(contentsOf: url))
  }

  static func text(_ d: Data) -> String {
    if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]), let s = String(data: d, encoding: .utf16) { return s }
    let body = d.starts(with: [0xEF, 0xBB, 0xBF]) ? d.dropFirst(3) : d
    return String(data: body, encoding: .utf8) ?? String(data: body, encoding: .windowsCP1252) ?? String(decoding: body, as: UTF8.self)
  }

  /// EPUB: container.xml → the package (OPF) → its spine, chapter by chapter.
  static func epub(_ url: URL, into b: TextBuilder) throws {
    let pkg = try ZipPackage(url)
    var opfPath: String?, manifest: [String: String] = [:], spine: [String] = []
    guard let container = try pkg.data("META-INF/container.xml") else { throw ConvertError.unreadable }
    try XMLWalk.run(container, start: { n, a in if n == "rootfile", opfPath == nil { opfPath = a["full-path"] } })
    guard let opfPath, let opf = try pkg.data(opfPath) else { throw ConvertError.unreadable }
    try XMLWalk.run(opf, start: { n, a in
      if n == "item", let id = a["id"], let href = a["href"] { manifest[id] = href }
      if n == "itemref", let id = a["idref"] { spine.append(id) }
    })
    guard !spine.isEmpty else { throw ConvertError.unreadable }
    for id in spine {
      try Task.checkCancellation()
      guard let href = manifest[id], let data = try pkg.data(ZipPackage.resolve(href, from: opfPath)) else { continue }
      HTMLReader.read(text(data), into: b)
      b.block(.para)
    }
  }

  /// PDF: the text layer, rebuilt into paragraphs with their sizes (bigger ones become headings when written).
  static func pdf(_ url: URL) throws -> Loaded {
    let doc = try PDFEngine.document(url)
    let out = NSMutableAttributedString()
    var pictures = 0
    for i in 0..<doc.pageCount {
      try Task.checkCancellation()
      guard let page = doc.page(at: i) else { throw ConvertError.unreadable }
      if let cg = doc.documentRef?.page(at: i + 1), DocEngine.hasImages(cg) { pictures += 1 }
      for p in DocEngine.paragraphs(DocEngine.lines(page)) {
        for r in p.runs { out.append(NSAttributedString(string: r.text, attributes: [.font: TextBuilder.font(r.size, bold: r.bold, italic: r.italic)])) }
        out.append(NSAttributedString(string: "\n", attributes: [.font: TextBuilder.font(p.size)]))
      }
    }
    guard words(out.string) > 0 else { throw ConvertError.noText }
    return Loaded(text: out, pictures: pictures)
  }

  // MARK: Paragraphs, as every writer sees them

  struct Span: Equatable { var text: String; var bold = false, italic = false, code = false; var link: String? }
  struct Para {
    var kind: Block; var spans: [Span]; var number = 0
    var text: String { spans.map(\.text).joined() }
  }

  static func isMono(_ f: NSFont) -> Bool { f.isFixedPitch || f.fontDescriptor.symbolicTraits.contains(.monoSpace) }

  /// Kinds come from the attributes: lists from `NSTextList`, code from fixed-pitch fonts, quotes from indents,
  /// and headings from size: the body size is the one most characters use, and clearly bigger short paragraphs are headings.
  static func paragraphs(_ text: NSAttributedString) -> [Para] {
    let ns = text.string as NSString, all = NSRange(location: 0, length: ns.length)
    var sizes: [CGFloat: Int] = [:]
    text.enumerateAttribute(.font, in: all) { v, r, _ in
      if let f = v as? NSFont, !isMono(f) { sizes[f.pointSize.rounded(), default: 0] += r.length }
    }
    let body = sizes.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key ?? TextBuilder.body
    var out: [Para] = [], numbers: [(ordered: Bool, n: Int)] = []
    ns.enumerateSubstrings(in: all, options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
      guard range.length > 0 else { return }
      var r = range
      let style = text.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as? NSParagraphStyle
      var kind = Block.para
      if let lists = style?.textLists, let list = lists.last {
        kind = .item(ordered: list.marker(forItemNumber: 1).contains { $0.isLetter || $0.isNumber }, level: lists.count - 1)
        let s = ns.substring(with: r) as NSString // drop the "\t•\t" marker
        if s.hasPrefix("\t") { let tab = s.range(of: "\t", range: NSRange(location: 1, length: s.length - 1)); if tab.location != NSNotFound { r.location += tab.location + 1; r.length -= tab.location + 1 } }
      }
      var spans: [Span] = [], mono = true, smallest = CGFloat.infinity, allBold = true
      text.enumerateAttributes(in: r) { a, sub, _ in
        let t = ns.substring(with: sub).replacingOccurrences(of: "\u{FFFC}", with: "")
        guard !t.isEmpty else { return }
        let font = a[.font] as? NSFont
        let run = DocEngine.run(t, font: font)
        let code = font.map(isMono) ?? false
        if !t.allSatisfy(\.isWhitespace) {
          mono = mono && code; smallest = min(smallest, run.size); allBold = allBold && run.bold
        }
        let link = (a[.link] as? URL)?.absoluteString ?? a[.link] as? String
        let span = Span(text: t, bold: run.bold, italic: run.italic, code: code, link: link)
        if var last = spans.last, last.bold == span.bold, last.italic == span.italic, last.code == span.code, last.link == span.link {
          last.text += t; spans[spans.count - 1] = last
        } else { spans.append(span) }
      }
      let plain = spans.map(\.text).joined()
      if case .item = kind {} else if mono, !spans.isEmpty { kind = .code }
      else {
        guard !plain.allSatisfy(\.isWhitespace) else { return }
        let ratio = smallest / body
        if plain.count <= 300, ratio >= 1.05 {
          let level = ratio >= 1.75 ? 1 : ratio >= 1.4 ? 2 : ratio >= 1.2 ? 3 : allBold ? 4 : 0
          if level > 0 { kind = .heading(level); spans = spans.map { var s = $0; s.bold = false; return s } }
        }
        if kind == .para, let style, style.headIndent > 0, style.firstLineHeadIndent > 0 { kind = .quote }
      }
      var number = 0
      if case .item(let ordered, let level) = kind {
        numbers = Array(numbers.prefix(level + 1))
        if numbers.count == level + 1, numbers[level].ordered != ordered { numbers.removeLast() }
        numbers += Array(repeating: (ordered, 0), count: max(0, level + 1 - numbers.count))
        numbers[level].n += 1; number = numbers[level].n
      } else { numbers = [] }
      out.append(Para(kind: kind, spans: spans, number: number))
    }
    return out
  }

  static func isItem(_ k: Block?) -> Bool { if case .item = k { true } else { false } }

  /// Blocks are separated by a blank line, except list items and code lines that follow their own kind.
  static func blankLine(before k: Block, after prev: Block?) -> Bool {
    guard let prev else { return false }
    return !(isItem(k) && isItem(prev)) && !(k == .code && prev == .code)
  }

  // MARK: Writers

  static func plain(_ paras: [Para]) -> String {
    var out: [String] = []
    for (i, p) in paras.enumerated() {
      if blankLine(before: p.kind, after: i > 0 ? paras[i - 1].kind : nil) { out.append("") }
      let text = p.text.replacingOccurrences(of: "\u{2028}", with: "\n")
      if case .item(let ordered, let level) = p.kind {
        out.append(String(repeating: "  ", count: level) + (ordered ? "\(p.number). " : "• ") + text)
      } else { out.append(text) }
    }
    return out.joined(separator: "\n") + "\n"
  }

  static func markdown(_ paras: [Para]) -> String {
    var out: [String] = []
    for (i, p) in paras.enumerated() {
      let prev = i > 0 ? paras[i - 1].kind : nil
      if blankLine(before: p.kind, after: prev) { out.append("") }
      switch p.kind {
      case .code:
        if prev != .code { out.append("```") }
        out.append(p.text.replacingOccurrences(of: "\u{2028}", with: "\n"))
        if i + 1 == paras.count || paras[i + 1].kind != .code { out.append("```") }
      case .heading(let n): out.append(String(repeating: "#", count: n) + " " + mdInline(p.spans).replacingOccurrences(of: "\\\n", with: " "))
      case .item(let ordered, let level): out.append(String(repeating: "    ", count: level) + (ordered ? "\(p.number). " : "- ") + mdInline(p.spans))
      case .quote: out.append("> " + mdInline(p.spans))
      case .para:
        var s = mdInline(p.spans)
        let digits = s.prefix(while: \.isNumber)
        if let c = s.first, "#>-+=".contains(c) { s = "\\" + s }
        else if !digits.isEmpty, let d = s.dropFirst(digits.count).first, d == "." || d == ")" { s.insert("\\", at: s.index(s.startIndex, offsetBy: digits.count)) }
        out.append(s)
      }
    }
    return out.joined(separator: "\n") + "\n"
  }

  static func mdInline(_ spans: [Span]) -> String {
    spans.map { s in
      if s.code {
        let fence = s.text.contains("`") ? "``" : "`"
        return fence + (fence.count == 2 ? " \(s.text) " : s.text) + fence
      }
      var t = ""
      for c in s.text { if "\\*_`[]<".contains(c) { t.append("\\") }; t.append(c) }
      t = t.replacingOccurrences(of: "\u{2028}", with: "\\\n")
      let core = t.trimmingCharacters(in: .whitespaces)
      if !core.isEmpty, s.bold || s.italic {
        let mark = s.bold && s.italic ? "***" : s.bold ? "**" : "*"
        let lead = t.prefix { $0 == " " }, trail = String(t.reversed().prefix { $0 == " " })
        t = lead + mark + core + mark + trail
      }
      if let link = s.link { t = "[\(t)](\(link.contains(where: { " ()".contains($0) }) ? "<\(link)>" : link))" }
      return t
    }.joined()
  }

  static let css = "body{font:16px/1.5 -apple-system,Helvetica,Arial,sans-serif;max-width:42em;margin:2em auto;padding:0 1em}"
    + "pre{background:#f4f4f4;padding:.8em;overflow:auto}code{font-family:Menlo,monospace}"
    + "blockquote{border-left:3px solid #ccc;margin-left:0;padding-left:1em;color:#444}"

  /// HTML, or XHTML for EPUB chapters. Lists nest inside their parent item, so the XHTML stays valid.
  static func html(_ paras: [Para], title: String, xhtml: Bool = false) -> String {
    var body = "", lists: [Bool] = [], inQuote = false, inCode = false
    func closeLists(to n: Int) { while lists.count > n { body += "</li></" + (lists.removeLast() ? "ol" : "ul") + ">\n" } }
    for p in paras {
      if p.kind != .code, inCode { body += "</code></pre>\n"; inCode = false }
      if p.kind != .quote, inQuote { body += "</blockquote>\n"; inQuote = false }
      if !isItem(p.kind) { closeLists(to: 0) }
      let inline = htmlInline(p.spans)
      switch p.kind {
      case .heading(let n): body += "<h\(n)>\(inline)</h\(n)>\n"
      case .para: body += "<p>\(inline)</p>\n"
      case .quote:
        if !inQuote { body += "<blockquote>\n"; inQuote = true }
        body += "<p>\(inline)</p>\n"
      case .code:
        body += inCode ? "\n" : "<pre><code>"
        body += XMLWalk.escape(p.text)
        inCode = true
      case .item(let ordered, let wanted):
        let level = min(wanted, lists.count)
        closeLists(to: level + 1)
        if lists.count == level + 1 { if lists[level] == ordered { body += "</li>\n" } else { closeLists(to: level) } }
        if lists.count == level { body += (ordered ? "<ol>" : "<ul>") + "\n"; lists.append(ordered) }
        body += "<li>" + inline
      }
    }
    if inCode { body += "</code></pre>\n" }
    if inQuote { body += "</blockquote>\n" }
    closeLists(to: 0)
    let head = xhtml ? "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" lang=\"en\" xml:lang=\"en\">"
      : "<!DOCTYPE html>\n<html lang=\"en\">"
    return head + "\n<head>\n<meta charset=\"utf-8\"/>\n" + (xhtml ? "" : "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"/>\n")
      + "<title>\(XMLWalk.escape(title))</title>\n<style>\(css)</style>\n</head>\n<body>\n" + body + "</body>\n</html>\n"
  }

  static func htmlInline(_ spans: [Span]) -> String {
    spans.map { s in
      var t = XMLWalk.escape(s.text).replacingOccurrences(of: "\u{2028}", with: "<br/>")
      if s.code { t = "<code>\(t)</code>" }
      if s.italic { t = "<em>\(t)</em>" }
      if s.bold { t = "<strong>\(t)</strong>" }
      if let link = s.link { t = "<a href=\"\(XMLWalk.escape(link))\">\(t)</a>" }
      return t
    }.joined()
  }

  /// EPUB 3: `mimetype` first and stored, the container, the package (OPF), a contents page, and one chapter per
  /// top-level heading (or one chapter when there are none).
  static func epub(_ paras: [Para], title: String) throws -> Data {
    let top = paras.compactMap { if case .heading(let n) = $0.kind { n } else { nil } }.min()
    var chapters: [[Para]] = [[]]
    for p in paras {
      if let top, p.kind == .heading(top), !chapters[chapters.count - 1].isEmpty { chapters.append([]) }
      chapters[chapters.count - 1].append(p)
    }
    let names = chapters.enumerated().map { i, c in
      let h = c.first.flatMap { if case .heading = $0.kind { $0.text.replacingOccurrences(of: "\u{2028}", with: " ") } else { nil } }
      return h.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? (i == 0 ? title : "Part \(i + 1)")
    }
    let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    var zip = ZipWriter()
    try zip.add("mimetype", data: Data("application/epub+zip".utf8), compress: false)
    try zip.add("META-INF/container.xml", text: xml + "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles>"
      + "<rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>\n")
    var items = "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n", spine = "", toc = ""
    for (i, c) in chapters.enumerated() {
      try zip.add("OEBPS/chapter-\(i + 1).xhtml", text: html(c, title: names[i], xhtml: true))
      items += "<item id=\"c\(i + 1)\" href=\"chapter-\(i + 1).xhtml\" media-type=\"application/xhtml+xml\"/>\n"
      spine += "<itemref idref=\"c\(i + 1)\"/>\n"
      toc += "<li><a href=\"chapter-\(i + 1).xhtml\">\(XMLWalk.escape(names[i]))</a></li>\n"
    }
    try zip.add("OEBPS/nav.xhtml", text: xml + "<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" lang=\"en\" xml:lang=\"en\">\n"
      + "<head><meta charset=\"utf-8\"/><title>\(XMLWalk.escape(title))</title></head>\n<body>\n<nav epub:type=\"toc\" id=\"toc\"><h1>Contents</h1>\n<ol>\n\(toc)</ol></nav>\n</body>\n</html>\n")
    let modified = ISO8601DateFormatter().string(from: Date())
    try zip.add("OEBPS/content.opf", text: xml + "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\" xml:lang=\"en\">\n"
      + "<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\n<dc:identifier id=\"uid\">urn:uuid:\(UUID().uuidString.lowercased())</dc:identifier>\n"
      + "<dc:title>\(XMLWalk.escape(title))</dc:title>\n<dc:language>en</dc:language>\n<meta property=\"dcterms:modified\">\(modified)</meta>\n</metadata>\n"
      + "<manifest>\n\(items)</manifest>\n<spine>\n\(spine)</spine>\n</package>\n")
    return zip.finalized()
  }
}
