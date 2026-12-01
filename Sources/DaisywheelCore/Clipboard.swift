import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// "Paste as PNG / JPG / PDF / text": turns what is on the clipboard into another kind of data. Pure data in, data
/// out (the app reads and writes the pasteboard, only when the user asks). One representation per type identifier.
public enum ClipTarget: String, CaseIterable, Sendable {
  case png, jpg, pdf, text
  public var label: String { self == .text ? "Text" : rawValue.uppercased() }
  public var type: UTType { switch self { case .png: .png; case .jpg: .jpeg; case .pdf: .pdf; case .text: .utf8PlainText } }
}

public struct ClipItem: Equatable, Sendable {
  public var type: String // a UTType identifier
  public var data: Data
  public init(type: String, data: Data) { self.type = type; self.data = data }
}

public enum ClipboardConvert {
  /// Picture types we read, best first (the original over the flattened TIFF that many apps add).
  public static let imageTypes: [UTType] = [.png, .heic, .jpeg, .webP, .gif, .tiff, .bmp] + [UTType("public.avif")].compactMap { $0 }
  public static let textTypes: [UTType] = [.rtf, .html, .utf8PlainText, .plainText]

  /// What the clipboard holds, from its type identifiers only (reading types never shows the paste prompt).
  public enum Content: Equatable, Sendable { case image, pdf, text, nothing }
  public static func content(types: [String]) -> Content {
    let t = types.compactMap(UTType.init)
    if t.contains(where: { u in imageTypes.contains { u.conforms(to: $0) } }) { return .image }
    if t.contains(where: { $0.conforms(to: .pdf) }) { return .pdf }
    if t.contains(where: { u in textTypes.contains { u.conforms(to: $0) } }) { return .text }
    return .nothing
  }

  /// The targets that make sense for what is there (an image can't become an image of itself, text has no PNG).
  public static func targets(for c: Content) -> [ClipTarget] {
    switch c {
    case .image: [.png, .jpg, .pdf, .text]
    case .pdf: [.png, .jpg, .text]
    case .text: [.pdf, .text]
    case .nothing: []
    }
  }

  public static func convert(_ items: [ClipItem], to target: ClipTarget, quality: Double = 0.9) throws -> ClipItem {
    func first(_ types: [UTType]) -> ClipItem? {
      for t in types { if let i = items.first(where: { UTType($0.type)?.conforms(to: t) == true }) { return i } }
      return nil
    }
    if let img = first(imageTypes) {
      guard let src = CGImageSourceCreateWithData(img.data as CFData, nil), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
      else { throw ConvertError.unreadable }
      let orientation = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int ?? 1
      switch target {
      case .png, .jpg: return ClipItem(type: target.type.identifier, data: try encode(cg, target, quality: quality, orientation: orientation))
      case .pdf: return ClipItem(type: UTType.pdf.identifier, data: try pdf(cg))
      case .text: return ClipItem(type: UTType.utf8PlainText.identifier, data: Data(try ocr(cg).utf8))
      }
    }
    if let p = first([.pdf]) {
      guard let doc = PDFDocument(data: p.data), let page = doc.page(at: 0)?.pageRef else { throw ConvertError.unreadable }
      switch target {
      case .png, .jpg: return ClipItem(type: target.type.identifier, data: try encode(try PDFEngine.render(page), target, quality: quality))
      case .text:
        var text = (doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = try ocr(try PDFEngine.render(page)) } // a scan: read the first page
        return ClipItem(type: UTType.utf8PlainText.identifier, data: Data(text.utf8))
      case .pdf: return p
      }
    }
    if let t = first(textTypes) {
      let rich = UTType(t.type).map { $0.conforms(to: .rtf) || $0.conforms(to: .html) } ?? false
      let s: NSAttributedString = rich ? (try? NSAttributedString(data: t.data, options: [:], documentAttributes: nil)) ?? NSAttributedString()
        : NSAttributedString(string: String(decoding: t.data, as: UTF8.self))
      switch target {
      case .text: return ClipItem(type: UTType.utf8PlainText.identifier, data: Data(s.string.utf8))
      case .pdf: return ClipItem(type: UTType.pdf.identifier, data: try DocEngine.pdf(from: s))
      case .png, .jpg: throw ConvertError.limit("Text can't become a picture. Copy an image or a PDF first.")
      }
    }
    throw ConvertError.limit("There's no picture, PDF or text on the clipboard.")
  }

  static func encode(_ img: CGImage, _ target: ClipTarget, quality: Double, orientation: Int = 1) throws -> Data {
    let data = NSMutableData()
    var image = img
    if target == .jpg, img.alphaInfo != .none, img.alphaInfo != .noneSkipLast, img.alphaInfo != .noneSkipFirst { image = try ImageEngine.flattened(img) }
    guard let dst = CGImageDestinationCreateWithData(data, target.type.identifier as CFString, 1, nil) else { throw ConvertError.encodeFailed }
    var props: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
    if target == .jpg { props[kCGImageDestinationLossyCompressionQuality] = quality }
    CGImageDestinationAddImage(dst, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dst) else { throw ConvertError.encodeFailed }
    return data as Data
  }

  /// One page the size of the picture at 72 dpi.
  static func pdf(_ img: CGImage) throws -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: img.width, height: img.height)
    guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw ConvertError.encodeFailed }
    ctx.beginPDFPage(nil); ctx.draw(img, in: box); ctx.endPDFPage(); ctx.closePDF()
    return data as Data
  }

  static func ocr(_ img: CGImage) throws -> String {
    let text = try DocEngine.recognize(img).map { $0.runs.map(\.text).joined() }.joined(separator: "\n\n")
    guard !text.isEmpty else { throw ConvertError.limit("No text found in the picture.") }
    return text
  }
}

/// Shortcuts parameters typed by people: "JPEG", ".jpg", "Word"; "5", "5 MB", "500 KB", "2,5 MB".
public enum IntentParsing {
  public static func output(_ raw: String) -> OutputID? {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    let aliases: [String: OutputID] = ["jpeg": .jpg, "jpe": .jpg, "tif": .tiff, "word": .docx, "doc": .docx, "aac": .m4a,
                                       "apple lossless": .alac, "h.264": .mp4, "h264": .mp4, "h.265": .hevc, "h265": .hevc,
                                       "text": .txt, "plain text": .txt, "aif": .aiff, "quicktime": .mov]
    return aliases[s] ?? OutputID(rawValue: s)
  }

  /// Bytes in decimal units (1 MB = 1,000,000, like Finder and mail). A bare number means MB. 10 KB … 10 GB.
  public static func bytes(_ raw: String) -> Int64? {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: ",", with: ".")
    guard let m = s.wholeMatch(of: /([0-9]+(?:\.[0-9]+)?)\s*(kb|k|mb|m|gb|g|b)?/), let n = Double(m.1) else { return nil }
    let unit: Double = switch m.2 { case "kb", "k": 1e3; case "gb", "g": 1e9; case "b": 1; default: 1e6 }
    let b = n * unit
    return b >= 10_000 && b <= 10e9 ? Int64(b) : nil
  }
}
