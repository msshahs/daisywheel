import AppKit
import Foundation

/// The kinds of paragraph our readers and writers know.
enum Block: Equatable {
  case para, heading(Int), item(ordered: Bool, level: Int), code, quote
}

/// Builds the attributed string Markdown, HTML and EPUB read into: one paragraph at a time, with the same
/// conventions AppKit uses for Word files (font sizes for headings, `NSTextList` with "\t•\t" markers for lists),
/// so every writer handles all sources the same way.
final class TextBuilder {
  static let body: CGFloat = 12
  static let numbered = NSTextList.MarkerFormat("{decimal}.")
  let out = NSMutableAttributedString()
  var bold = 0, italic = 0, code = 0
  var link: URL?
  var pictures = 0, tables = false
  private var kind = Block.para
  private var start = 0
  private var lists: [(list: NSTextList, number: Int)] = []

  static func font(_ size: CGFloat, bold: Bool = false, italic: Bool = false, mono: Bool = false) -> NSFont {
    let base = NSFont(name: mono ? "Menlo" : "Helvetica", size: size) ?? .systemFont(ofSize: size)
    var traits: NSFontDescriptor.SymbolicTraits = []
    if bold { traits.insert(.bold) }
    if italic { traits.insert(.italic) }
    return traits.isEmpty ? base : NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: size) ?? base
  }

  /// Ends the current paragraph; the next text starts a paragraph of `next`.
  func block(_ next: Block) {
    finish()
    kind = next
  }

  func text(_ s: String) {
    guard !s.isEmpty else { return }
    var a: [NSAttributedString.Key: Any] = [:]
    let size: CGFloat = switch kind {
    case .heading(1): 26
    case .heading(2): 20
    case .heading(3): 16
    case .heading: 13.5
    case .code: 10.5
    default: Self.body
    }
    let isHeading = if case .heading = kind { true } else { false }
    a[.font] = Self.font(size, bold: bold > 0 || isHeading, italic: italic > 0, mono: code > 0 || kind == .code)
    if let link { a[.link] = link; a[.foregroundColor] = NSColor.systemBlue; a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
    out.append(NSAttributedString(string: s, attributes: a))
  }

  func finish() {
    if kind != .code { // trim the paragraph's ends
      while out.length > start, isSpace(out.length - 1) { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
      while out.length > start, isSpace(start) { out.deleteCharacters(in: NSRange(location: start, length: 1)) }
      if out.length == start { return }
    } else if out.length == start {
      text(" ") // an empty line inside a code block still takes a line
    }
    let style = NSMutableParagraphStyle()
    switch kind {
    case .para: style.paragraphSpacing = 8; lists = []
    case .heading: style.paragraphSpacingBefore = 10; style.paragraphSpacing = 6; lists = []
    case .code: style.headIndent = 12; style.firstLineHeadIndent = 12; lists = []
    case .quote: style.headIndent = 24; style.firstLineHeadIndent = 24; style.paragraphSpacingBefore = 6; style.paragraphSpacing = 8; lists = []
    case .item(let ordered, let wanted):
      let level = min(wanted, lists.count) // one level deeper at most
      if lists.count > level + 1 { lists.removeLast(lists.count - level - 1) }
      if lists.count == level + 1, (lists[level].list.markerFormat == Self.numbered) != ordered { lists.removeLast() }
      if lists.count == level { lists.append((NSTextList(markerFormat: ordered ? Self.numbered : .disc, options: 0), 0)) }
      lists[level].number += 1
      let indent = CGFloat(level + 1) * 24
      style.textLists = lists.map(\.list)
      style.headIndent = indent; style.firstLineHeadIndent = indent - 24; style.paragraphSpacing = 4
      style.tabStops = [NSTextTab(textAlignment: .left, location: indent - 18), NSTextTab(textAlignment: .left, location: indent)]
      let marker = "\t" + lists[level].list.marker(forItemNumber: lists[level].number) + "\t"
      out.insert(NSAttributedString(string: marker, attributes: [.font: out.attribute(.font, at: start, effectiveRange: nil) as Any]), at: start)
    }
    let a = out.attributes(at: out.length - 1, effectiveRange: nil).filter { $0.key == .font }
    out.append(NSAttributedString(string: "\n", attributes: a))
    out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: out.length - start))
    start = out.length
  }

  /// True at the start of a paragraph or after a space (HTML collapses spaces across tags).
  var endsInSpace: Bool { out.length == start || isSpace(out.length - 1) }

  private func isSpace(_ i: Int) -> Bool {
    Unicode.Scalar(out.mutableString.character(at: i)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
  }
}

// MARK: Markdown

enum Markdown {
  /// CommonMark's everyday subset: ATX and setext headings, paragraphs, hard breaks, fenced code, block quotes,
  /// bullet and numbered lists (nested by indent), and inline bold, italic, code, links and pictures (dropped).
  static func read(_ source: String, into b: TextBuilder) {
    var para: [String] = [], kind = Block.para, fence: String?
    func flush() {
      if !para.isEmpty {
        var joined = ""
        for (i, line) in para.enumerated() {
          let last = i == para.count - 1
          let hard = !last && (line.hasSuffix("  ") || line.hasSuffix("\\"))
          var l = line.trimmingCharacters(in: .whitespaces)
          if hard && l.hasSuffix("\\") { l.removeLast() }
          joined += l + (last ? "" : hard ? "\u{2028}" : " ")
        }
        b.block(kind); inline(joined[...], b)
        para = []
      }
      kind = .para
      b.block(.para)
    }
    for raw in source.components(separatedBy: .newlines) {
      let t = raw.trimmingCharacters(in: .whitespaces)
      if let f = fence {
        if t.hasPrefix(f) { fence = nil; b.block(.para) } else { b.block(.code); b.text(raw) }
        continue
      }
      if t.hasPrefix("```") || t.hasPrefix("~~~") { flush(); fence = String(t.prefix(3)); continue }
      if t.isEmpty { flush(); continue }
      let hashes = t.prefix { $0 == "#" }.count
      if (1...6).contains(hashes), t.count == hashes || t.dropFirst(hashes).first == " " {
        flush()
        var text = t.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        b.block(.heading(hashes)); inline(text.trimmingCharacters(in: .whitespaces)[...], b); b.block(.para)
        continue
      }
      if t.count >= 3, Set(t.filter { $0 != " " }).count == 1, let c = t.first, "-*_=".contains(c) {
        if kind == .para, !para.isEmpty, c == "=" || c == "-" { // setext heading: the paragraph above is its text
          let text = para.joined(separator: " ")
          para = []
          b.block(.heading(c == "=" ? 1 : 2)); inline(text[...], b); b.block(.para)
        } else if c != "=" { flush() } else { para.append(raw) }
        continue
      }
      if t.hasPrefix(">") {
        if kind != .quote { flush(); kind = .quote }
        para.append(String(t.dropFirst().drop { $0 == " " }))
        continue
      }
      if let item = listItem(raw) {
        flush()
        kind = .item(ordered: item.ordered, level: item.level)
        para = [item.text]
        continue
      }
      para.append(raw)
    }
    flush()
    b.finish()
  }

  static func listItem(_ line: String) -> (ordered: Bool, level: Int, text: String)? {
    let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    let rest = line.drop { $0 == " " || $0 == "\t" }
    let level = min(indent / 2, 5)
    if let c = rest.first, "-*+".contains(c), rest.dropFirst().first == " " {
      return (false, level, String(rest.dropFirst(2)))
    }
    let digits = rest.prefix(while: \.isNumber)
    if (1...9).contains(digits.count), let d = rest.dropFirst(digits.count).first, d == "." || d == ")", rest.dropFirst(digits.count + 1).first == " " {
      return (true, level, String(rest.dropFirst(digits.count + 2)))
    }
    return nil
  }

  /// Inline spans. An opening `*` or `**` only counts when its closing one follows, so a lone star stays a star.
  static func inline(_ s: Substring, _ b: TextBuilder) {
    var buffer = "", i = s.startIndex
    var bold: String?, italic: Character?
    func flush() { b.text(buffer); buffer = "" }
    while i < s.endIndex {
      let c = s[i], rest = s[s.index(after: i)...]
      if c == "\\", let n = rest.first, n.isPunctuation || n.isSymbol {
        buffer.append(n); i = rest.index(after: rest.startIndex); continue
      }
      if c == "`", let close = rest.firstIndex(of: "`") {
        flush(); b.code += 1; b.text(String(rest[..<close])); b.code -= 1
        i = s.index(after: close); continue
      }
      if c == "!" || c == "[", let link = link(at: c == "!" ? rest : s[i...]) {
        flush()
        if c == "!" { b.pictures += 1 } else {
          let before = b.link
          b.link = URL(string: link.url) ?? before
          inline(link.text, b)
          b.link = before
        }
        i = link.end; continue
      }
      if c == "<", let close = rest.firstIndex(of: ">"), let url = URL(string: String(rest[..<close])), url.scheme != nil, !rest[..<close].contains(" ") {
        flush(); let before = b.link; b.link = url; b.text(String(rest[..<close])); b.link = before
        i = s.index(after: close); continue
      }
      if c == "*" || c == "_" {
        let double = rest.first == c, marker = String(repeating: c, count: double ? 2 : 1)
        let after = s.index(i, offsetBy: marker.count)
        let prev = i > s.startIndex ? s[s.index(before: i)] : " ", next = after < s.endIndex ? s[after] : " "
        let wordInside = c == "_" && (prev.isLetter || prev.isNumber) && (next.isLetter || next.isNumber) // snake_case stays
        if !wordInside {
          if double, bold == marker { flush(); b.bold -= 1; bold = nil; i = after; continue }
          if double, bold == nil, !next.isWhitespace, s[after...].contains(marker) { flush(); b.bold += 1; bold = marker; i = after; continue }
          if !double {
            if italic == c { flush(); b.italic -= 1; italic = nil; i = s.index(after: i); continue }
            if italic == nil, !next.isWhitespace, s[s.index(after: i)...].contains(c) { flush(); b.italic += 1; italic = c; i = s.index(after: i); continue }
          }
        }
      }
      buffer.append(c); i = s.index(after: i)
    }
    flush()
    if bold != nil { b.bold -= 1 }
    if italic != nil { b.italic -= 1 }
  }

  /// "[text](url "title")" starting at `s`: the text, the url, and where it ends.
  static func link(at s: Substring) -> (text: Substring, url: String, end: Substring.Index)? {
    guard s.first == "[" else { return nil }
    var depth = 0, close: Substring.Index?
    for i in s.indices {
      if s[i] == "[" { depth += 1 } else if s[i] == "]" { depth -= 1; if depth == 0 { close = i; break } }
    }
    guard let close, s.index(after: close) < s.endIndex, s[s.index(after: close)] == "(",
          let end = s[close...].firstIndex(of: ")") else { return nil }
    var url = s[s.index(close, offsetBy: 2)..<end].trimmingCharacters(in: .whitespaces)
    if let space = url.firstIndex(of: " ") { url = String(url[..<space]) } // drop a "title"
    if url.hasPrefix("<"), url.hasSuffix(">") { url = String(url.dropFirst().dropLast()) }
    return (s[s.index(after: s.startIndex)..<close], url, s.index(after: end))
  }
}

// MARK: HTML

enum HTMLReader {
  static let blocks: Set<String> = ["p", "div", "section", "article", "header", "footer", "main", "aside", "nav", "figure", "figcaption",
                                    "dl", "dt", "dd", "table", "tr", "address", "center", "body", "hr", "caption"]
  static let dropped: Set<String> = ["script", "style", "title", "noscript", "template", "svg", "math"]

  /// A tolerant tag walker for HTML and XHTML: never fails on unclosed or unknown tags, decodes entities, drops
  /// scripts, styles and the head. Pictures are counted (not kept); tables become lines of tab-separated cells.
  static func read(_ html: String, into b: TextBuilder) {
    var lists: [Bool] = [], quote = 0, pre = 0, preStart = false
    func base() -> Block {
      pre > 0 ? .code : !lists.isEmpty ? .item(ordered: lists.last!, level: lists.count - 1) : quote > 0 ? .quote : .para
    }
    var i = html.startIndex
    let end = html.endIndex
    while i < end {
      guard html[i] == "<", let n = html[html.index(after: i)...].first, n.isLetter || n == "/" || n == "!" || n == "?" else {
        let next = html[html.index(after: i)...].firstIndex(of: "<") ?? end
        var text = decode(String(html[i..<next]))
        if pre > 0 {
          if preStart, text.hasPrefix("\n") { text.removeFirst() }
          preStart = false
          for (k, line) in text.components(separatedBy: "\n").enumerated() {
            if k > 0 { b.block(.code) }
            b.text(line)
          }
        } else {
          let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
          let lead = text.first?.isWhitespace == true && !b.endsInSpace, trail = text.last?.isWhitespace == true && !words.isEmpty
          b.text((lead ? " " : "") + words + (trail ? " " : ""))
        }
        i = next
        continue
      }
      if html[i...].hasPrefix("<!--") {
        i = html[i...].range(of: "-->")?.upperBound ?? end
        continue
      }
      guard let close = html[i...].firstIndex(of: ">") else { break }
      let tag = html[html.index(after: i)..<close]
      i = html.index(after: close)
      let closing = tag.hasPrefix("/")
      let name = tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
      if dropped.contains(name), !closing, !tag.hasSuffix("/") {
        i = html[i...].range(of: "</" + name, options: .caseInsensitive).flatMap { r in html[r.upperBound...].firstIndex(of: ">") }
          .map { html.index(after: $0) } ?? end
        continue
      }
      switch name {
      case "h1", "h2", "h3", "h4", "h5", "h6": b.block(closing ? base() : .heading(Int(name.dropFirst())!))
      case "br": if pre > 0 { b.block(.code) } else { b.text("\u{2028}") }
      case "b", "strong": b.bold = max(0, b.bold + (closing ? -1 : 1))
      case "i", "em", "cite", "var", "dfn": b.italic = max(0, b.italic + (closing ? -1 : 1))
      case "code", "kbd", "samp", "tt": b.code = max(0, b.code + (closing ? -1 : 1))
      case "a": b.link = closing ? nil : attribute("href", in: tag).flatMap { URL(string: decode($0)) }
      case "img": b.pictures += 1
      case "ul", "ol":
        if closing { _ = lists.popLast() } else { lists.append(name == "ol") }
        b.block(base())
      case "li": b.block(base())
      case "pre":
        pre = max(0, pre + (closing ? -1 : 1)); preStart = !closing
        b.block(base())
      case "blockquote":
        quote = max(0, quote + (closing ? -1 : 1))
        b.block(base())
      case "td", "th": if !closing { b.text("\t") }
      default:
        if name == "table" { b.tables = true }
        if blocks.contains(name) { b.block(base()) }
      }
    }
    b.finish()
  }

  static func attribute(_ name: String, in tag: Substring) -> String? {
    guard let regex = try? Regex("(?i)\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))"),
          let m = try? regex.firstMatch(in: tag) else { return nil }
    return (1...3).lazy.compactMap { m.output[$0].substring.map(String.init) }.first
  }

  /// The Latin-1 names (U+00A0…U+00FF, in order) and the common typographic ones.
  static let entities: [String: String] = {
    let latin1 = """
      nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot \
      cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml \
      Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig \
      agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute \
      ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
      """.split(separator: " ")
    var map = Dictionary(uniqueKeysWithValues: latin1.enumerated().map { (String($1), String(Unicode.Scalar(UInt8(0xA0 + $0)))) })
    map.merge(["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘",
               "rsquo": "’", "ldquo": "“", "rdquo": "”", "trade": "™", "bull": "•", "euro": "€"]) { a, _ in a }
    return map
  }()

  /// "&amp;", "&#233;", "&#xE9;" and the common named entities; anything else is left as written.
  static func decode(_ s: String) -> String {
    guard s.contains("&") else { return s }
    var out = "", i = s.startIndex
    while let amp = s[i...].firstIndex(of: "&") {
      out += s[i..<amp]
      let rest = s[s.index(after: amp)...]
      if let semi = rest.prefix(12).firstIndex(of: ";") {
        let name = String(rest[..<semi])
        let scalar = name.hasPrefix("#x") || name.hasPrefix("#X") ? UInt32(name.dropFirst(2), radix: 16)
          : name.hasPrefix("#") ? UInt32(name.dropFirst()) : nil
        if let v = scalar.flatMap(Unicode.Scalar.init) { out.unicodeScalars.append(v); i = rest.index(after: semi); continue }
        if let e = entities[name] { out += e; i = rest.index(after: semi); continue }
      }
      out += "&"; i = rest.startIndex
    }
    return out + s[i...]
  }
}
