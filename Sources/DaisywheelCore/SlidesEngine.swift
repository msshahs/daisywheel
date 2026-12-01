import AppKit
import CoreText
import Foundation
import ImageIO
import PDFKit

/// PPTX → PDF, simple slides only: one page per slide at the deck's size, with its text boxes and pictures where
/// the slide (or its layout) puts them. Themes, backgrounds, tables, charts, SmartArt and animations aren't drawn.
public enum SlidesEngine {
  struct Run { var text = "", size: CGFloat?, bold = false, italic = false }
  struct Para { var runs: [Run] = [], align = "l" }
  struct Shape {
    var origin: CGPoint?, size: CGSize?
    var placeholder: (type: String, idx: String?)?
    var anchor: String?
    var paras: [Para] = []
    var picture: String? // relationship id
    var frame: CGRect? { origin.flatMap { o in size.map { CGRect(origin: o, size: $0) } } }
    var isTitle: Bool { ["title", "ctrTitle"].contains(placeholder?.type) }
    mutating func lastPara(_ change: (inout Para) -> Void) { if !paras.isEmpty { change(&paras[paras.count - 1]) } }
  }
  struct Group { var off = CGPoint.zero, ext = CGSize.zero, chOff = CGPoint.zero, chExt = CGSize.zero }

  public static func toPDF(_ source: URL, at target: URL) throws -> [String] {
    let pkg = try ZipPackage(source)
    let main = try pkg.rels("").values.first { $0.type.hasSuffix("/officeDocument") }?.target ?? "ppt/presentation.xml"
    guard let presentation = try pkg.data(main) else { throw ConvertError.unreadable }
    var size = CGSize(width: 720, height: 540), ids: [String] = []
    try XMLWalk.run(presentation, start: { n, a in
      if n == "sldSz", let cx = a["cx"].flatMap(Double.init), let cy = a["cy"].flatMap(Double.init), cx > 0, cy > 0 {
        size = CGSize(width: min(cx / 12_700, 14_400), height: min(cy / 12_700, 14_400))
      }
      if n == "sldId", let id = a.first(where: { $0.key.hasSuffix(":id") })?.value { ids.append(id) }
    })
    let rels = try pkg.rels(main)
    let slides = ids.compactMap { rels[$0]?.target }
    guard !slides.isEmpty else { throw ConvertError.limit("This presentation has no slides.") }
    guard slides.count <= SafetyLimits.maxPages else { throw ConvertError.limit("This presentation has more than 1,000 slides.") }

    var box = CGRect(origin: .zero, size: size)
    guard let ctx = CGContext(target as CFURL, mediaBox: &box, [kCGPDFContextCreator: "Daisywheel"] as CFDictionary) else { throw ConvertError.encodeFailed }
    var cache: [String: [Shape]] = [:], want = 0, skipped = 0
    /// The layout (then master) shapes a slide's placeholders take their place from.
    func inherited(_ part: String) throws -> [[Shape]] {
      guard let layout = try pkg.rels(part).values.first(where: { $0.type.hasSuffix("/slideLayout") })?.target else { return [] }
      let master = try pkg.rels(layout).values.first { $0.type.hasSuffix("/slideMaster") }?.target
      return try [layout, master].compactMap { $0 }.map { p in
        if let s = cache[p] { return s }
        let s = try pkg.data(p).map(shapes) ?? []
        cache[p] = s
        return s
      }
    }
    for part in slides {
      try Task.checkCancellation()
      guard let xml = try pkg.data(part) else { throw ConvertError.unreadable }
      let slideRels = try pkg.rels(part), parents = try inherited(part)
      ctx.beginPDFPage(nil)
      ctx.textMatrix = .identity
      for var s in try shapes(xml) {
        if let ph = s.placeholder, let from = parents.lazy.compactMap({ $0.first { match(ph, $0.placeholder) } }).first {
          if s.frame == nil { (s.origin, s.size) = (from.origin, from.size) }
          s.anchor = s.anchor ?? from.anchor
        }
        let f = s.frame ?? (s.isTitle ? CGRect(x: size.width * 0.05, y: size.height * 0.05, width: size.width * 0.9, height: size.height * 0.2)
                                     : CGRect(x: size.width * 0.05, y: size.height * 0.28, width: size.width * 0.9, height: size.height * 0.65))
        let rect = CGRect(x: f.minX, y: size.height - f.maxY, width: f.width, height: f.height) // PDF space: y up
        if let id = s.picture {
          if let image = try slideRels[id].flatMap({ try pkg.data($0.target) }).flatMap(picture) { ctx.draw(image, in: rect) } else { skipped += 1 }
        } else if !s.paras.isEmpty {
          want += TextDocs.words(s.paras.flatMap(\.runs).map(\.text).joined(separator: " "))
          draw(s, in: rect, ctx)
        }
      }
      ctx.endPDFPage()
    }
    ctx.closePDF()

    // Output check: one page per slide, and the slides' words made it.
    guard let out = PDFDocument(url: target), out.pageCount == slides.count else { throw ConvertError.checkFailed(["The PDF can't be read back."]) }
    let got = TextDocs.words(out.string ?? "")
    guard Double(got) >= Double(want) * 0.9 else { throw ConvertError.checkFailed(["Only \(got) of \(want) words made it into the PDF."]) }
    var lines = ["\(slides.count) slide\(slides.count == 1 ? "" : "s") · simple layout: text and pictures only (themes, tables, charts, SmartArt and animations aren't drawn)"]
    if skipped > 0 { lines.append("\(skipped) picture\(skipped == 1 ? "" : "s") couldn't be drawn (formats like EMF)") }
    return lines
  }

  /// Same placeholder: by index when both have one, else by kind (a centred title is a title).
  static func match(_ a: (type: String, idx: String?), _ b: (type: String, idx: String?)?) -> Bool {
    guard let b else { return false }
    if let i = a.idx, let j = b.idx { return i == j }
    func kind(_ t: String) -> String { t == "ctrTitle" ? "title" : t == "obj" ? "body" : t }
    return kind(a.type) == kind(b.type)
  }

  /// The text boxes and pictures of a slide, layout or master, in drawing order, positions in points (group shapes applied).
  static func shapes(_ xml: Data) throws -> [Shape] {
    var out: [Shape] = [], current: Shape?, run = Run(), groups: [Group] = []
    try XMLWalk.run(xml, start: { n, a in
      func pt(_ k: String) -> CGFloat? { a[k].flatMap(Double.init).map { CGFloat($0) / 12_700 } }
      switch n {
      case "sp", "pic": current = Shape()
      case "grpSp": groups.append(Group())
      case "ph": current?.placeholder = (a["type"] ?? "body", a["idx"])
      case "off", "chOff":
        guard let x = pt("x"), let y = pt("y") else { return }
        if current != nil { if n == "off", current?.origin == nil { current?.origin = CGPoint(x: x, y: y) } }
        else if !groups.isEmpty { if n == "off" { groups[groups.count - 1].off = CGPoint(x: x, y: y) } else { groups[groups.count - 1].chOff = CGPoint(x: x, y: y) } }
      case "ext", "chExt":
        guard let w = pt("cx"), let h = pt("cy") else { return } // extension lists' "ext" elements have no size
        if current != nil { if n == "ext", current?.size == nil { current?.size = CGSize(width: w, height: h) } }
        else if !groups.isEmpty { if n == "ext" { groups[groups.count - 1].ext = CGSize(width: w, height: h) } else { groups[groups.count - 1].chExt = CGSize(width: w, height: h) } }
      case "bodyPr": if let v = a["anchor"] { current?.anchor = v }
      case "p": current?.paras.append(Para())
      case "pPr": if let v = a["algn"] { current?.lastPara { $0.align = v } }
      case "r", "fld": run = Run()
      case "rPr":
        run.size = a["sz"].flatMap(Double.init).map { CGFloat($0) / 100 }
        run.bold = a["b"] == "1" || a["b"] == "true"; run.italic = a["i"] == "1" || a["i"] == "true"
      case "br": current?.lastPara { [run] in $0.runs.append(Run(text: "\u{2028}", size: run.size)) }
      case "blip": current?.picture = a.first { $0.key.hasSuffix(":embed") }?.value
      default: break
      }
    }, end: { n, t in
      switch n {
      case "t":
        var r = run; r.text = t
        current?.lastPara { $0.runs.append(r) }
      case "sp", "pic":
        guard var s = current else { return }
        current = nil
        for g in groups.reversed() where g.chExt.width > 0 && g.chExt.height > 0 {
          let kx = g.ext.width / g.chExt.width, ky = g.ext.height / g.chExt.height
          if let o = s.origin { s.origin = CGPoint(x: g.off.x + (o.x - g.chOff.x) * kx, y: g.off.y + (o.y - g.chOff.y) * ky) }
          if let z = s.size { s.size = CGSize(width: z.width * kx, height: z.height * ky) }
        }
        if s.paras.allSatisfy({ $0.runs.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty } }) { s.paras = [] }
        if s.picture != nil || !s.paras.isEmpty || s.placeholder != nil { out.append(s) }
      case "grpSp": _ = groups.popLast()
      default: break
      }
    })
    return out
  }

  /// The text of one box, shrunk (down to 40 %) until it fits, like PowerPoint's autofit; never clipped.
  static func draw(_ s: Shape, in rect: CGRect, _ ctx: CGContext) {
    let inner = rect.insetBy(dx: 7.2, dy: 3.6) // PowerPoint's default text insets
    guard inner.width > 1 else { return }
    func text(_ k: CGFloat) -> NSAttributedString {
      let out = NSMutableAttributedString()
      for (i, p) in s.paras.enumerated() {
        var align: CTTextAlignment = p.align == "ctr" ? .center : p.align == "r" ? .right : p.align == "just" ? .justified : .left
        let style = withUnsafeBytes(of: &align) { CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: $0.baseAddress!)], 1) }
        let base = p.runs.first?.size ?? (s.isTitle ? 36 : 18)
        let key = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)
        for r in p.runs {
          out.append(NSAttributedString(string: r.text, attributes: [.font: TextBuilder.font((r.size ?? base) * k, bold: r.bold, italic: r.italic), key: style]))
        }
        if i < s.paras.count - 1 { out.append(NSAttributedString(string: "\n", attributes: [.font: TextBuilder.font(base * k), key: style])) }
      }
      return out
    }
    func height(_ t: NSAttributedString) -> CGFloat {
      ceil(CTFramesetterSuggestFrameSizeWithConstraints(CTFramesetterCreateWithAttributedString(t), CFRange(), nil, CGSize(width: inner.width, height: .greatestFiniteMagnitude), nil).height) + 2
    }
    var k: CGFloat = 1, t = text(1), need = height(t)
    while need > inner.height, k > 0.4 { k *= 0.85; t = text(k); need = height(t) }
    let y = s.anchor == "ctr" ? inner.midY - need / 2 : s.anchor == "b" ? inner.minY : inner.maxY - need
    let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(t), CFRange(), CGPath(rect: CGRect(x: inner.minX, y: y, width: inner.width, height: need), transform: nil), nil)
    CTFrameDraw(frame, ctx)
  }

  /// A picture decoded at most 2,500 px on its long side (enough for a page, bounded in memory); nil for formats ImageIO can't read.
  static func picture(_ data: Data) -> CGImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceThumbnailMaxPixelSize: 2500]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
  }
}
