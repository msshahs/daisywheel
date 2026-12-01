import AppKit
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import DaisywheelCore

/// Synthetic documents, sheets and decks, built in each test.
enum DocFixture {
  static let markdown = """
    # Daisywheel Guide

    Intro with **bold words**, *italic words*, `inline code`, a [link](https://example.com/docs) and snake_case names.
    Second line of the same paragraph.

    ![a picture](picture.png)

    ## Steps

    - First bullet
    - Second bullet
      - Nested bullet
    1. Numbered one
    2. Numbered two

    > Quoted wisdom here.

    ```
    let answer = 42
    ```

    # Second Chapter

    Closing paragraph text.
    """

  static let html = """
    <!DOCTYPE html><html><head><title>Ignored title</title><style>p { color: red }</style>
    <script>alert("nope")</script></head><body>
    <h1>Fish &amp; Chips</h1>
    <p>A <b>bold</b> and <em>italic</em> start<br>with a break &#233;t&eacute; &mdash; <a href="https://example.com/?a=1&amp;b=2">a link</a>
    <p>Unclosed paragraph
    <ul><li>Apples<li>Pears</ul>
    <table><tr><td>Cell one</td><td>Cell two</td></tr></table>
    <img src="x.png" alt="x">
    </body></html>
    """

  /// A PDF with a big heading line and body lines (real text drawn with Core Text).
  static func pdf(_ url: URL) throws {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    ctx.beginPage(mediaBox: &box)
    let lines: [(String, CGFloat)] = [("Annual Report", 28), ("Revenue grew in every region this year.", 12),
                                      ("Costs stayed flat across the board.", 12)]
    var y: CGFloat = 700
    for (text, size) in lines {
      ctx.textPosition = CGPoint(x: 72, y: y)
      CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, size, nil)])), ctx)
      y -= size * 2.2
    }
    ctx.endPage()
    ctx.closePDF()
  }

  /// A Word file made by AppKit's own writer: a heading, a bold run and a link.
  static func docx(_ url: URL) throws {
    let s = NSMutableAttributedString(string: "Project Plan\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 24)])
    s.append(NSAttributedString(string: "We ship the ", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
    s.append(NSAttributedString(string: "first version", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)]))
    s.append(NSAttributedString(string: " soon, see ", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
    s.append(NSAttributedString(string: "the site", attributes: [.font: NSFont.systemFont(ofSize: 12), .link: URL(string: "https://example.org")!]))
    s.append(NSAttributedString(string: ".\n", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
    let data = try s.data(from: NSRange(location: 0, length: s.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
    try data.write(to: url)
  }

  /// A minimal hand-built EPUB 2-style package: mimetype, container, OPF in a subfolder, two XHTML chapters.
  static func epub(_ url: URL) throws {
    var z = ZipWriter()
    try z.add("mimetype", data: Data("application/epub+zip".utf8), compress: false)
    try z.add("META-INF/container.xml", text: """
      <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="book/package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
      """)
    try z.add("book/package.opf", text: """
      <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Tiny</dc:title></metadata>
      <manifest><item id="b" href="text/two.xhtml" media-type="application/xhtml+xml"/><item id="a" href="text/one%20page.xhtml" media-type="application/xhtml+xml"/></manifest>
      <spine><itemref idref="a"/><itemref idref="b"/></spine></package>
      """)
    try z.add("book/text/one page.xhtml", text: "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body><h1>Chapter One</h1><p>The lighthouse keeper woke early.</p></body></html>")
    try z.add("book/text/two.xhtml", text: "<html><body><h1>Chapter Two</h1><p>Storm clouds gathered over the harbour.</p></body></html>")
    try z.finalized().write(to: url)
  }

  static func png() throws -> Data {
    let data = NSMutableData()
    let dst = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dst, Fixture.image(40, 30), nil)
    #expect(CGImageDestinationFinalize(dst))
    return data as Data
  }

  static let rels = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
  static func relationships(_ items: [(id: String, type: String, target: String)]) -> String {
    "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
      + items.map { "<Relationship Id=\"\($0.id)\" Type=\"\(rels)/\($0.type)\" Target=\"\($0.target)\"/>" }.joined() + "</Relationships>"
  }

  /// Two sheets; the first has shared strings (one rich), numbers, a date-styled cell, a boolean, a formula and a gap row.
  static func xlsx(_ url: URL) throws {
    let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    var z = ZipWriter()
    try z.add("[Content_Types].xml", text: "<?xml version=\"1.0\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>")
    try z.add("_rels/.rels", text: relationships([("rId1", "officeDocument", "xl/workbook.xml")]))
    try z.add("xl/workbook.xml", text: "<?xml version=\"1.0\"?><workbook xmlns=\"\(main)\" xmlns:r=\"\(rels)\"><sheets>"
      + "<sheet name=\"Data\" sheetId=\"1\" r:id=\"rId1\"/><sheet name=\"Other\" sheetId=\"2\" r:id=\"rId2\"/></sheets></workbook>")
    try z.add("xl/_rels/workbook.xml.rels", text: relationships([("rId1", "worksheet", "worksheets/sheet1.xml"), ("rId2", "worksheet", "worksheets/sheet2.xml"),
                                                                ("rId3", "sharedStrings", "sharedStrings.xml"), ("rId4", "styles", "styles.xml")]))
    try z.add("xl/sharedStrings.xml", text: "<?xml version=\"1.0\"?><sst xmlns=\"\(main)\"><si><t>Name</t></si><si><t>Score</t></si>"
      + "<si><r><t>Ada </t></r><r><rPr><b/></rPr><t>Lovelace</t></r></si></sst>")
    try z.add("xl/styles.xml", text: "<?xml version=\"1.0\"?><styleSheet xmlns=\"\(main)\"><cellXfs count=\"2\"><xf numFmtId=\"0\"/><xf numFmtId=\"14\"/></cellXfs></styleSheet>")
    try z.add("xl/worksheets/sheet1.xml", text: "<?xml version=\"1.0\"?><worksheet xmlns=\"\(main)\"><sheetData>"
      + "<row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>1</v></c><c r=\"C1\" t=\"inlineStr\"><is><t>When</t></is></c></row>"
      + "<row r=\"2\"><c r=\"A2\" t=\"s\"><v>2</v></c><c r=\"B2\"><v>42.5</v></c><c r=\"C2\" s=\"1\"><v>45000</v></c></row>"
      + "<row r=\"3\"><c r=\"A3\" t=\"b\"><v>1</v></c><c r=\"B3\"><f>B2*2</f><v>85</v></c></row>"
      + "<row r=\"5\"><c r=\"A5\" t=\"inlineStr\"><is><t>end</t></is></c></row></sheetData></worksheet>")
    try z.add("xl/worksheets/sheet2.xml", text: "<?xml version=\"1.0\"?><worksheet xmlns=\"\(main)\"><sheetData/></worksheet>")
    try z.finalized().write(to: url)
  }

  /// Two slides (listed in presentation.xml): a title text box, then a picture with a caption.
  static func pptx(_ url: URL) throws {
    let p = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"\(rels)\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\""
    func box(_ text: String, y: Int, size: Int) -> String {
      "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Text\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"457200\" y=\"\(y)\"/><a:ext cx=\"8229600\" cy=\"1143000\"/></a:xfrm></p:spPr>"
        + "<p:txBody><a:bodyPr/><a:p><a:pPr algn=\"ctr\"/><a:r><a:rPr lang=\"en-US\" sz=\"\(size)\" b=\"1\"/><a:t>\(text)</a:t></a:r></a:p></p:txBody></p:sp>"
    }
    var z = ZipWriter()
    try z.add("[Content_Types].xml", text: "<?xml version=\"1.0\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"png\" ContentType=\"image/png\"/></Types>")
    try z.add("_rels/.rels", text: relationships([("rId1", "officeDocument", "ppt/presentation.xml")]))
    try z.add("ppt/presentation.xml", text: "<?xml version=\"1.0\"?><p:presentation \(p)><p:sldIdLst><p:sldId id=\"256\" r:id=\"rId7\"/><p:sldId id=\"257\" r:id=\"rId3\"/></p:sldIdLst>"
      + "<p:sldSz cx=\"9144000\" cy=\"5143500\"/></p:presentation>")
    try z.add("ppt/_rels/presentation.xml.rels", text: relationships([("rId3", "slide", "slides/slide1.xml"), ("rId7", "slide", "slides/slide2.xml")]))
    try z.add("ppt/slides/slide2.xml", text: "<?xml version=\"1.0\"?><p:sld \(p)><p:cSld><p:spTree>\(box("Quarterly results overview", y: 457200, size: 4000))</p:spTree></p:cSld></p:sld>")
    try z.add("ppt/slides/slide1.xml", text: "<?xml version=\"1.0\"?><p:sld \(p)><p:cSld><p:spTree>"
      + "<p:pic><p:nvPicPr><p:cNvPr id=\"3\" name=\"Picture\"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed=\"rId2\"/></p:blipFill>"
      + "<p:spPr><a:xfrm><a:off x=\"914400\" y=\"1371600\"/><a:ext cx=\"3048000\" cy=\"2286000\"/></a:xfrm></p:spPr></p:pic>"
      + box("Picture caption here", y: 4000000, size: 1800) + "</p:spTree></p:cSld></p:sld>")
    try z.add("ppt/slides/_rels/slide1.xml.rels", text: relationships([("rId2", "image", "../media/image1.png")]))
    try z.add("ppt/media/image1.png", data: try png(), compress: false)
    try z.finalized().write(to: url)
  }
}

struct DocsTests {
  func convert(_ src: URL, _ o: OutputID) throws -> (URL, [String]) {
    let out = src.deletingLastPathComponent().appendingPathComponent("out-\(src.pathExtension)-\(UUID().uuidString.prefix(6)).\(o.ext)")
    let kind = MediaKind(url: src)
    let lines = kind == .sheet ? try SheetEngine.convert(src, to: o, at: out) : kind == .slides ? try SlidesEngine.toPDF(src, at: out)
      : try TextDocs.convert(src, to: o, at: out)
    return (out, lines)
  }
  func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
  func pdfText(_ url: URL) throws -> String { try #require(PDFDocument(url: url)).string ?? "" }

  @Test func newKindsFromExtensions() {
    func k(_ name: String) -> MediaKind { MediaKind(url: URL(fileURLWithPath: "/x/" + name)) }
    for n in ["x.xlsx", "x.csv", "x.tsv"] { #expect(k(n) == .sheet, "\(n)") }
    #expect(k("x.pptx") == .slides)
    for n in ["x.md", "x.html", "x.txt", "x.epub", "x.docx"] { #expect(k(n) == .document, "\(n)") }
    #expect(k("x.zip") == .archive)
  }

  @Test func markdownToEveryFormat() throws {
    let dir = try tempFolder()
    let md = dir.appendingPathComponent("guide.md")
    try write(DocFixture.markdown, to: md)

    let (html, htmlLines) = try convert(md, .html)
    let h = try text(html)
    for part in ["<h1>Daisywheel Guide</h1>", "<strong>bold words</strong>", "<em>italic words</em>", "<code>inline code</code>",
                 "<a href=\"https://example.com/docs\">link</a>", "snake_case", "<h2>Steps</h2>", "<ul>\n<li>First bullet</li>",
                 "<li>Second bullet<ul>\n<li>Nested bullet</li></ul>", "<ol>\n<li>Numbered one</li>", "<blockquote>\n<p>Quoted wisdom here.</p>",
                 "<pre><code>let answer = 42</code></pre>"] {
      #expect(h.contains(part), "\(part)")
    }
    #expect(htmlLines.contains("Pictures aren't kept"))
    #expect(HTMLReader.entities.count == 111 && HTMLReader.entities["yuml"] == "ÿ" && HTMLReader.entities["nbsp"] == "\u{00A0}")

    let (txt, _) = try convert(md, .txt)
    let t = try text(txt)
    #expect(t.contains("Daisywheel Guide") && t.contains("• First bullet") && t.contains("  • Nested bullet") && t.contains("2. Numbered two"))

    let (pdf, pdfLines) = try convert(md, .pdf)
    #expect(try pdfText(pdf).contains("Closing paragraph text"))
    #expect(pdfLines.first?.contains("page") == true)

    let (docx, docxLines) = try convert(md, .docx)
    #expect(docxLines.contains("Links become plain text in Word"))
    let back = try NSAttributedString(url: docx, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
    #expect(back.string.contains("Nested bullet") && back.string.contains("let answer = 42"))

    let (epub, _) = try convert(md, .epub)
    let zip = try ZipReader(epub)
    #expect(zip.entries.first?.name == "mimetype" && zip.entries.first?.method == 0)
    let names = zip.entries.map(\.name)
    #expect(names.contains("OEBPS/chapter-1.xhtml") && names.contains("OEBPS/chapter-2.xhtml") && names.contains("OEBPS/nav.xhtml"))
    let pkg = try ZipPackage(epub)
    for name in names where name.hasSuffix(".xhtml") || name.hasSuffix(".opf") || name.hasSuffix(".xml") {
      #expect(XMLParser(data: try #require(try pkg.data(name))).parse(), "\(name) is well-formed")
    }
    #expect(try TextDocs.load(epub).text.string.contains("Closing paragraph text"))
  }

  @Test func htmlIntoMarkdownAndPDF() throws {
    let dir = try tempFolder()
    let html = dir.appendingPathComponent("page.html")
    try write(DocFixture.html, to: html)
    let (md, lines) = try convert(html, .md)
    let m = try text(md)
    for part in ["# Fish & Chips", "**bold**", "*italic*", "été — [a link](https://example.com/?a=1&b=2)", "Unclosed paragraph", "- Apples", "- Pears", "Cell one"] {
      #expect(m.contains(part), "\(part)")
    }
    #expect(!m.contains("alert") && !m.contains("Ignored title") && !m.contains("color: red"))
    #expect(lines.contains("Pictures aren't kept in Markdown") && lines.contains("Tables become lines of text"))
    // Our Markdown reads back into the same headings and lists.
    let again = try TextDocs.paragraphs(TextDocs.load(md).text)
    #expect(again.first?.kind == .heading(1) && again.contains { $0.kind == .item(ordered: false, level: 0) && $0.text == "Pears" })

    let (pdf, _) = try convert(html, .pdf)
    #expect(try pdfText(pdf).contains("Fish & Chips"))
  }

  @Test func epubsReadIntoTextWordAndPDF() throws {
    let dir = try tempFolder()
    let ours = dir.appendingPathComponent("ours.md")
    try write(DocFixture.markdown, to: ours)
    let (made, _) = try convert(ours, .epub)
    let hand = dir.appendingPathComponent("tiny.epub")
    try DocFixture.epub(hand)
    for (epub, word) in [(made, "Closing"), (hand, "harbour")] {
      let (txt, _) = try convert(epub, .txt)
      #expect(try text(txt).contains(word))
      let (docx, _) = try convert(epub, .docx)
      #expect(try NSAttributedString(url: docx, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil).string.contains(word))
      let (pdf, _) = try convert(epub, .pdf)
      #expect(try pdfText(pdf).contains(word))
    }
    let (txt, _) = try convert(hand, .txt)
    let t = try text(txt)
    #expect(try #require(t.range(of: "lighthouse")).lowerBound < (try #require(t.range(of: "harbour"))).lowerBound) // spine order
  }

  @Test func wordIntoMarkdownHTMLAndEPUB() throws {
    let dir = try tempFolder()
    let docx = dir.appendingPathComponent("plan.docx")
    try DocFixture.docx(docx)
    let (md, _) = try convert(docx, .md)
    let m = try text(md)
    #expect(m.contains("# Project Plan") && m.contains("**first version**") && m.contains("the site")) // AppKit's Word writer drops links
    let (html, _) = try convert(docx, .html)
    #expect(try text(html).contains("<h1>Project Plan</h1>"))
    let (epub, _) = try convert(docx, .epub)
    #expect(try TextDocs.load(epub).text.string.contains("first version"))
  }

  @Test func pdfTextIntoMarkdownHTMLAndEPUB() throws {
    let dir = try tempFolder()
    let pdf = dir.appendingPathComponent("report.pdf")
    try DocFixture.pdf(pdf)
    let (md, lines) = try convert(pdf, .md)
    let m = try text(md)
    #expect(m.contains("# Annual Report") && m.contains("Revenue grew in every region"))
    #expect(lines.contains("Text only; layout may differ from the PDF"))
    let (html, _) = try convert(pdf, .html)
    #expect(try text(html).contains("<h1>Annual Report</h1>"))
    let (epub, _) = try convert(pdf, .epub)
    #expect(try TextDocs.load(epub).text.string.contains("Costs stayed flat"))

    let blank = dir.appendingPathComponent("blank.pdf")
    try Fixture.pdf(blank, pages: 1, text: false)
    #expect(throws: ConvertError.noText) { try convert(blank, .md) }
  }

  @Test func csvRoundTripsThroughXLSXAndTSV() throws {
    let dir = try tempFolder()
    let csv = dir.appendingPathComponent("people.csv")
    try write("\u{FEFF}id,name,note\r\n1,\"Smith, John\",\"He said \"\"hi\"\"\"\r\n2,\"Multi\nline\",x\r\n007,Ünïcödé ✓,3.5\r\n", to: csv)
    var notes: [String] = []
    let rows = try SheetEngine.read(csv, notes: &notes)
    #expect(rows == [["id", "name", "note"], ["1", "Smith, John", "He said \"hi\""], ["2", "Multi\nline", "x"], ["007", "Ünïcödé ✓", "3.5"]])

    let (xlsx, _) = try convert(csv, .xlsx)
    let sheet = String(decoding: try #require(try ZipPackage(xlsx).data("xl/worksheets/sheet1.xml")), as: UTF8.self)
    #expect(sheet.contains("<c r=\"C4\"><v>3.5</v></c>") && sheet.contains("<c r=\"A4\" t=\"inlineStr\"><is><t xml:space=\"preserve\">007</t>"))
    #expect(try SheetEngine.read(xlsx, notes: &notes) == rows)
    let (tsv, _) = try convert(xlsx, .tsv)
    #expect(try SheetEngine.read(tsv, notes: &notes) == rows)
    let (back, _) = try convert(tsv, .csv)
    #expect(try SheetEngine.read(back, notes: &notes) == rows)
    #expect(try text(back).hasPrefix("id,name,note\r\n1,\"Smith, John\",\"He said \"\"hi\"\"\"\r\n"))
  }

  @Test func xlsxIntoCSVAndPDF() throws {
    let dir = try tempFolder()
    let xlsx = dir.appendingPathComponent("scores.xlsx")
    try DocFixture.xlsx(xlsx)
    let (csv, lines) = try convert(xlsx, .csv)
    #expect(try text(csv) == "Name,Score,When\r\nAda Lovelace,42.5,2023-03-15\r\nTRUE,85,\r\n,,\r\nend,,\r\n")
    #expect(lines == ["Only the first sheet was kept (2 sheets)", "Formulas were replaced by their values", "Dates written as text (YYYY-MM-DD)"])

    let (pdf, pdfLines) = try convert(xlsx, .pdf)
    let s = try pdfText(pdf)
    #expect(s.contains("Lovelace") && s.contains("42.5") && s.contains("2023-03-15"))
    #expect(pdfLines.first?.hasPrefix("1 page") == true)
  }

  @Test func wideSheetGoesLandscapeAndPaginates() throws {
    let dir = try tempFolder()
    let csv = dir.appendingPathComponent("wide.csv")
    let header = (1...30).map { "Column\($0)" }.joined(separator: ",")
    try write(([header] + (1...150).map { r in (1...30).map { "r\(r)c\($0)" }.joined(separator: ",") }).joined(separator: "\n"), to: csv)
    let (pdf, lines) = try convert(csv, .pdf)
    let doc = try #require(PDFDocument(url: pdf))
    let page = try #require(doc.page(at: 0)).bounds(for: .mediaBox)
    #expect(page.width > page.height && doc.pageCount > 1)
    #expect(lines.contains { $0.contains("landscape") } && lines.contains { $0.hasPrefix("Shrunk") || $0.hasPrefix("Too wide") })
  }

  @Test func pptxIntoPDF() throws {
    let dir = try tempFolder()
    let pptx = dir.appendingPathComponent("deck.pptx")
    try DocFixture.pptx(pptx)
    let (pdf, lines) = try convert(pptx, .pdf)
    let doc = try #require(PDFDocument(url: pdf))
    #expect(doc.pageCount == 2)
    #expect(doc.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 720, height: 405))
    #expect(doc.page(at: 0)?.string?.contains("Quarterly results overview") == true) // presentation.xml order, not file names
    #expect(doc.page(at: 1)?.string?.contains("Picture caption here") == true)
    #expect(DocEngine.hasImages(try #require(doc.documentRef?.page(at: 2))))
    #expect(lines.first?.hasPrefix("2 slides · simple layout") == true && lines.count == 1)
  }

  @Test func convertJobRunsTheNewEngines() async throws {
    let dir = try tempFolder(), out = try tempFolder()
    let md = dir.appendingPathComponent("notes.md"), csv = dir.appendingPathComponent("t.csv"), deck = dir.appendingPathComponent("deck.pptx")
    try write(DocFixture.markdown, to: md); try write("a,b\n1,2\n", to: csv); try DocFixture.pptx(deck)
    for (src, o) in [(md, OutputID.pdf), (md, .epub), (csv, .xlsx), (deck, .pdf)] {
      let r = try await ConvertJob.run([src], to: o, grants: [dir], fallback: out)
      #expect(r.outputs.count == 1 && r.outputs[0].pathExtension == o.ext && FileManager.default.fileExists(atPath: r.outputs[0].path))
    }
  }
}
