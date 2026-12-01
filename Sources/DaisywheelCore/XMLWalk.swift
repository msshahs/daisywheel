import Foundation

/// A streaming XML reader for the parts of Office and EPUB files: `start(name, attributes)` and `end(name, text)`,
/// with names stripped of their prefix ("a:t" → "t") and `text` the element's own characters. Streams, so a
/// 100 MB worksheet never becomes a tree in memory. External entities are never loaded (XMLParser's default).
final class XMLWalk: NSObject, XMLParserDelegate {
  private let start: (String, [String: String]) -> Void
  private let end: (String, String) -> Void
  private var texts: [String] = []

  private init(start: @escaping (String, [String: String]) -> Void, end: @escaping (String, String) -> Void) {
    self.start = start; self.end = end
  }

  static func run(_ data: Data, start: @escaping (String, [String: String]) -> Void = { _, _ in },
                  end: @escaping (String, String) -> Void = { _, _ in }) throws {
    let walk = XMLWalk(start: start, end: end)
    let parser = XMLParser(data: data)
    parser.delegate = walk
    guard parser.parse() else { throw ConvertError.unreadable }
  }

  /// Text for XML: the specials escaped, CR kept as a character reference (parsers turn a bare one into LF),
  /// and characters XML can't hold dropped.
  static func escape(_ s: String) -> String {
    var out = ""
    for ch in s.unicodeScalars {
      switch ch {
      case "&": out += "&amp;"; case "<": out += "&lt;"; case ">": out += "&gt;"; case "\"": out += "&quot;"
      case "\r": out += "&#13;"
      case "\t", "\n": out.unicodeScalars.append(ch)
      default: if ch.value >= 0x20 && ch.value != 0xFFFE && ch.value != 0xFFFF { out.unicodeScalars.append(ch) }
      }
    }
    return out
  }

  static func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

  func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
    texts.append("")
    start(Self.local(name), attributes)
  }

  func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
    end(Self.local(name), texts.popLast() ?? "")
  }

  func parser(_ p: XMLParser, foundCharacters s: String) {
    if !texts.isEmpty { texts[texts.count - 1] += s }
  }
}
