import AppKit
import CoreText
import Foundation
import PDFKit

/// Spreadsheets: XLSX / CSV / TSV ↔ each other, and → PDF. Values only: the first sheet, cached formula
/// results, no formatting or merged cells. A sheet is a rectangle of cell texts (short rows padded with "").
public enum SheetEngine {
  static let maxCells = 10_000_000

  public static func convert(_ source: URL, to output: OutputID, at target: URL, pageSize: String = "auto") throws -> [String] {
    var lines: [String] = []
    let rows = try read(source, notes: &lines)
    guard !rows.isEmpty else { throw ConvertError.limit("This sheet is empty.") }
    switch output {
    case .csv, .tsv: try Data(delimited(rows, output == .csv ? "," : "\t").utf8).write(to: target, options: .withoutOverwriting)
    case .xlsx: try xlsx(rows).write(to: target, options: .withoutOverwriting)
    case .pdf: lines = try pdf(rows, paper: DocEngine.pageSize(pageSize, document: nil), at: target) + lines
    default: throw ConvertError.unsupported(output.label)
    }
    // Output check (PDF checks itself): the file reads back with exactly the same cells.
    if output != .pdf {
      var ignored: [String] = []
      guard (try? read(target, notes: &ignored)) == rows else { throw ConvertError.checkFailed(["The \(output.label) file doesn't read back with the same cells."]) }
    }
    return lines
  }

  static func read(_ url: URL, notes: inout [String]) throws -> [[String]] {
    let ext = url.pathExtension.lowercased()
    let rows = ext == "xlsx" ? try xlsx(url, notes: &notes) : parse(try TextDocs.string(url), ext == "tsv" ? "\t" : ",")
    let width = rows.map(\.count).max() ?? 0
    guard rows.count * width <= maxCells else { throw ConvertError.limit("This sheet has more than 10 million cells.") }
    return rows.map { $0.count == width ? $0 : $0 + Array(repeating: "", count: width - $0.count) }
  }

  // MARK: CSV / TSV (RFC 4180)

  static func parse(_ s: String, _ separator: Unicode.Scalar) -> [[String]] {
    var rows: [[String]] = [], row: [String] = [], field = String.UnicodeScalarView()
    var quoted = false, started = false
    var it = s.unicodeScalars.makeIterator(), next = it.next()
    while let c = next {
      next = it.next()
      if quoted {
        if c != "\"" { field.append(c) } else if next == "\"" { field.append(c); next = it.next() } else { quoted = false }
      } else if c == "\"" && field.isEmpty {
        quoted = true; started = true
      } else if c == separator {
        row.append(String(field)); field = .init(); started = true
      } else if c == "\n" || c == "\r" {
        if c == "\r", next == "\n" { next = it.next() }
        row.append(String(field)); rows.append(row)
        row = []; field = .init(); started = false
      } else {
        field.append(c); started = true
      }
    }
    if started { row.append(String(field)); rows.append(row) }
    return rows
  }

  static func delimited(_ rows: [[String]], _ separator: Unicode.Scalar) -> String {
    rows.map { row in
      row.map { f in
        f.unicodeScalars.contains { $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == separator }
          ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
      }.joined(separator: String(separator)) + "\r\n"
    }.joined()
  }

  // MARK: XLSX in

  static func xlsx(_ url: URL, notes: inout [String]) throws -> [[String]] {
    let pkg = try ZipPackage(url)
    let main = try pkg.rels("").values.first { $0.type.hasSuffix("/officeDocument") }?.target ?? "xl/workbook.xml"
    guard let workbook = try pkg.data(main) else { throw ConvertError.unreadable }
    var sheets: [String] = [], date1904 = false
    try XMLWalk.run(workbook, start: { n, a in
      if n == "sheet", let id = a.first(where: { $0.key.hasSuffix(":id") })?.value { sheets.append(id) }
      if n == "workbookPr", let v = a["date1904"] { date1904 = v == "1" || v == "true" }
    })
    let rels = try pkg.rels(main)
    guard let first = sheets.first, let sheetPart = rels[first]?.target, let sheet = try pkg.data(sheetPart) else { throw ConvertError.unreadable }
    if sheets.count > 1 { notes.append("Only the first sheet was kept (\(sheets.count) sheets)") }

    var strings: [String] = []
    if let part = rels.values.first(where: { $0.type.hasSuffix("/sharedStrings") }), let d = try pkg.data(part.target) {
      var current = "", phonetic = 0
      try XMLWalk.run(d, start: { n, _ in
        if n == "si" { current = "" } else if n == "rPh" { phonetic += 1 }
      }, end: { n, t in
        if n == "t", phonetic == 0 { current += t } else if n == "rPh" { phonetic -= 1 } else if n == "si" { strings.append(current) }
      })
    }
    let dateStyles = try styles(pkg, rels)

    var rows: [[String]] = [], formulas = 0, dates = 0
    var row = -1, col = -1, type = "", style = 0, value = "", inline = "", maxCol = 0
    try XMLWalk.run(sheet, start: { n, a in
      switch n {
      case "row": row = a["r"].flatMap { Int($0) }.map { $0 - 1 } ?? row + 1; col = -1
      case "c":
        col = a["r"].flatMap(column) ?? col + 1
        type = a["t"] ?? ""; style = a["s"].flatMap { Int($0) } ?? 0; value = ""; inline = ""
      case "f": formulas += 1
      default: break
      }
    }, end: { n, t in
      switch n {
      case "v": value = t
      case "t": inline += t
      case "c":
        var text: String
        switch type {
        case "s": text = Int(value).flatMap { strings.indices.contains($0) ? strings[$0] : nil } ?? ""
        case "b": text = value == "1" ? "TRUE" : "FALSE"
        case "inlineStr": text = inline
        case "str", "e": text = value
        default:
          text = value
          if dateStyles.contains(style), let serial = Double(value) { text = dateText(serial, date1904); dates += 1 }
        }
        guard !text.isEmpty, row >= 0, row < 1_048_576, col >= 0, col < 16_384 else { return }
        maxCol = max(maxCol, col + 1)
        guard (row + 1) * maxCol <= maxCells else { return }
        if rows.count <= row { rows += Array(repeating: [], count: row + 1 - rows.count) }
        if rows[row].count <= col { rows[row] += Array(repeating: "", count: col + 1 - rows[row].count) }
        rows[row][col] = text
      default: break
      }
    })
    guard (rows.count) * maxCol <= maxCells else { throw ConvertError.limit("This sheet has more than 10 million cells.") }
    if formulas > 0 { notes.append("Formulas were replaced by their values") }
    if dates > 0 { notes.append("Dates written as text (YYYY-MM-DD)") }
    return rows
  }

  /// "AB12" → 27 (zero-based column).
  static func column(_ ref: String) -> Int? {
    let letters = ref.prefix(while: \.isLetter).uppercased()
    guard !letters.isEmpty, letters.count <= 3 else { return nil }
    return letters.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
  }

  static func columnName(_ i: Int) -> String {
    var n = i + 1, s = ""
    while n > 0 { s = String(UnicodeScalar(UInt8(65 + (n - 1) % 26))) + s; n = (n - 1) / 26 }
    return s
  }

  /// Indexes of the cell styles that show a number as a date or time (built-in formats 14–22 and 45–47, or a custom
  /// format with date or time letters outside quotes and brackets).
  static func styles(_ pkg: ZipPackage, _ rels: [String: (target: String, type: String)]) throws -> Set<Int> {
    guard let part = rels.values.first(where: { $0.type.hasSuffix("/styles") }), let d = try pkg.data(part.target) else { return [] }
    var inXfs = false, xfs: [Int] = [], custom: [Int: String] = [:]
    try XMLWalk.run(d, start: { n, a in
      if n == "cellXfs" { inXfs = true }
      if n == "xf", inXfs { xfs.append(a["numFmtId"].flatMap { Int($0) } ?? 0) }
      if n == "numFmt", let id = a["numFmtId"].flatMap({ Int($0) }) { custom[id] = a["formatCode"] ?? "" }
    }, end: { n, _ in if n == "cellXfs" { inXfs = false } })
    func isDate(_ id: Int) -> Bool {
      if (14...22).contains(id) || (45...47).contains(id) { return true }
      guard let code = custom[id] else { return false }
      var plain = "", quoted = false, bracket = false, escaped = false
      for c in code.lowercased() {
        if escaped { escaped = false; continue }
        switch c {
        case "\\": escaped = true
        case "\"": quoted.toggle()
        case "[": bracket = true
        case "]": bracket = false
        default: if !quoted && !bracket { plain.append(c) }
        }
      }
      return plain.contains { "ymdhs".contains($0) }
    }
    return Set(xfs.indices.filter { isDate(xfs[$0]) })
  }

  /// Excel's day number → "2026-11-29", "2026-11-29 14:30" or "14:30:05".
  static func dateText(_ serial: Double, _ date1904: Bool) -> String {
    let epoch: Double = date1904 ? -2_082_844_800 : -2_209_161_600 // 1904-01-01 or 1899-12-30, in Unix seconds
    let date = Date(timeIntervalSince1970: epoch + (serial * 86_400).rounded())
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let day = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    let time = String(format: "%02d:%02d", c.hour!, c.minute!) + (c.second! > 0 ? String(format: ":%02d", c.second!) : "")
    if serial < 1 { return time }
    return serial == serial.rounded(.down) ? day : day + " " + time
  }

  // MARK: XLSX out

  /// A plain number Excel reads back exactly as written; "007" and long ID numbers stay text.
  static func isNumber(_ s: String) -> Bool {
    guard let m = s.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][-+]?[0-9]{1,3})?/) else { return false }
    let mantissa = (m.output.1 + (m.output.2 ?? "")).filter(\.isNumber)
    return mantissa.count <= 15 && Double(s)?.isFinite == true
  }

  /// A minimal workbook: one sheet, numbers as numbers, text as inline strings, and the smallest styles part.
  static func xlsx(_ rows: [[String]]) throws -> Data {
    guard rows.count <= 1_048_576, (rows.first?.count ?? 0) <= 16_384 else {
      throw ConvertError.limit("This sheet is bigger than Excel allows (1,048,576 rows by 16,384 columns).")
    }
    var cells = ""
    for (r, row) in rows.enumerated() {
      cells += "<row r=\"\(r + 1)\">"
      for (c, v) in row.enumerated() where !v.isEmpty {
        guard v.utf16.count <= 32_767 else { throw ConvertError.limit("A cell holds more than 32,767 characters, which Excel doesn't allow.") }
        let ref = columnName(c) + String(r + 1)
        cells += isNumber(v) ? "<c r=\"\(ref)\"><v>\(v)</v></c>"
          : "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(XMLWalk.escape(v))</t></is></c>"
      }
      cells += "</row>"
    }
    let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    let ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main", rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    let ct = "application/vnd.openxmlformats-officedocument.spreadsheetml."
    var zip = ZipWriter()
    try zip.add("[Content_Types].xml", text: head + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
      + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>"
      + "<Override PartName=\"/xl/workbook.xml\" ContentType=\"\(ct)sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"\(ct)worksheet+xml\"/>"
      + "<Override PartName=\"/xl/styles.xml\" ContentType=\"\(ct)styles+xml\"/></Types>")
    try zip.add("_rels/.rels", text: head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
      + "<Relationship Id=\"rId1\" Type=\"\(rel)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>")
    try zip.add("xl/workbook.xml", text: head + "<workbook xmlns=\"\(ns)\" xmlns:r=\"\(rel)\"><sheets><sheet name=\"Sheet1\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>")
    try zip.add("xl/_rels/workbook.xml.rels", text: head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
      + "<Relationship Id=\"rId1\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet1.xml\"/><Relationship Id=\"rId2\" Type=\"\(rel)/styles\" Target=\"styles.xml\"/></Relationships>")
    try zip.add("xl/styles.xml", text: head + "<styleSheet xmlns=\"\(ns)\"><fonts count=\"1\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
      + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>"
      + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
      + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
      + "<cellXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/></cellXfs>"
      + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles></styleSheet>")
    try zip.add("xl/worksheets/sheet1.xml", text: head + "<worksheet xmlns=\"\(ns)\"><sheetData>\(cells)</sheetData></worksheet>")
    return zip.finalized()
  }

  // MARK: PDF out

  /// A table with grid lines and a bold, shaded first row repeated on every page. Columns are as wide as their
  /// content (up to 220 pt, longer text wraps). Wide sheets go landscape, then shrink to half size, then continue
  /// on further pages, column band by column band.
  static func pdf(_ rows: [[String]], paper portrait: CGSize, at target: URL) throws -> [String] {
    let font = TextBuilder.font(9), bold = TextBuilder.font(9, bold: true)
    let pad: CGFloat = 4, margin: CGFloat = 36, maxWidth: CGFloat = 220
    func text(_ s: String, _ r: Int) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: r == 0 ? bold : font]) }
    func setter(_ s: String, _ r: Int) -> CTFramesetter { CTFramesetterCreateWithAttributedString(text(s, r)) }

    let columns = rows[0].count
    var widths = [CGFloat](repeating: 24, count: columns)
    for (r, row) in rows.prefix(1000).enumerated() {
      for (c, v) in row.enumerated() where !v.isEmpty {
        let longest = v.components(separatedBy: .newlines).map { CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text($0, r)), nil, nil, nil) }.max() ?? 0
        widths[c] = min(maxWidth, max(widths[c], CGFloat(longest) + 2 * pad + 1))
      }
    }
    let total = widths.reduce(0, +)
    let landscape = total > portrait.width - 2 * margin
    let paper = landscape ? CGSize(width: portrait.height, height: portrait.width) : portrait
    let usable = CGSize(width: paper.width - 2 * margin, height: paper.height - 2 * margin)
    let scale = max(0.5, min(1, usable.width / total))
    var bands: [Range<Int>] = [], start = 0, x: CGFloat = 0
    for c in 0..<columns {
      if x + widths[c] > usable.width / scale, c > start { bands.append(start..<c); start = c; x = 0 }
      x += widths[c]
    }
    bands.append(start..<columns)

    let lineHeight = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)) + 2 * pad
    let pageHeight = usable.height / scale
    let heights = rows.enumerated().map { r, row in
      row.enumerated().reduce(lineHeight) { h, cell in
        guard !cell.element.isEmpty else { return h }
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter(cell.element, r), CFRange(), nil, CGSize(width: widths[cell.offset] - 2 * pad, height: .greatestFiniteMagnitude), nil)
        return min(pageHeight / 2, max(h, ceil(fit.height) + 2 * pad))
      }
    }

    var box = CGRect(origin: .zero, size: paper)
    guard let ctx = CGContext(target as CFURL, mediaBox: &box, [kCGPDFContextCreator: "Daisywheel"] as CFDictionary) else { throw ConvertError.encodeFailed }
    var pages = 0
    func draw(_ r: Int, _ band: Range<Int>, top: CGFloat) {
      var x: CGFloat = 0
      for c in band {
        let rect = CGRect(x: x, y: -(top + heights[r]), width: widths[c], height: heights[r])
        if r == 0 { ctx.setFillColor(gray: 0.92, alpha: 1); ctx.fill(rect); ctx.setFillColor(gray: 0, alpha: 1) }
        ctx.setStrokeColor(gray: 0.6, alpha: 1); ctx.setLineWidth(0.5); ctx.stroke(rect)
        if !rows[r][c].isEmpty {
          let frame = CTFramesetterCreateFrame(setter(rows[r][c], r), CFRange(), CGPath(rect: rect.insetBy(dx: pad, dy: pad), transform: nil), nil)
          CTFrameDraw(frame, ctx)
        }
        x += widths[c]
      }
    }
    func newPage() throws {
      if pages > 0 { ctx.restoreGState(); ctx.endPDFPage() }
      pages += 1
      guard pages <= SafetyLimits.maxPages else { throw ConvertError.limit("This sheet needs more than 1,000 pages as a PDF.") }
      ctx.beginPDFPage(nil)
      ctx.saveGState()
      ctx.translateBy(x: margin, y: paper.height - margin); ctx.scaleBy(x: scale, y: scale)
      ctx.textMatrix = .identity
    }
    for band in bands {
      try newPage()
      draw(0, band, top: 0)
      var y = heights[0]
      for r in rows.indices.dropFirst() {
        try Task.checkCancellation()
        if y + heights[r] > pageHeight { try newPage(); draw(0, band, top: 0); y = heights[0] }
        draw(r, band, top: y)
        y += heights[r]
      }
    }
    ctx.restoreGState(); ctx.endPDFPage()
    ctx.closePDF()

    // Output check: every page there, and the cells' words made it.
    guard let out = PDFDocument(url: target), out.pageCount == pages else { throw ConvertError.checkFailed(["The PDF can't be read back."]) }
    let want = rows.joined().reduce(0) { $0 + TextDocs.words($1) }, got = TextDocs.words(out.string ?? "")
    guard Double(got) >= Double(want) * 0.9 else { throw ConvertError.checkFailed(["Only \(got) of \(want) words made it into the PDF."]) }
    var lines = [DocEngine.pagesLine(pages, portrait) + (landscape ? " landscape" : "")]
    if scale < 1 { lines.append("Shrunk to \(Int((scale * 100).rounded())) % to fit the page width") }
    if bands.count > 1 { lines.append("Too wide for one page: columns continue on later pages") }
    return lines
  }
}
