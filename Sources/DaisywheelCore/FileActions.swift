import Foundation
import ImageIO

/// Actions › Move to…, Copy to…, Rename, Terminal. Never overwrite: a taken name becomes "name 2", "name 3"….
public enum FileActions {
  /// Copies each item into `folder` (APFS clones when it can). Returns the new copies, in order.
  public static func copy(_ items: [URL], into folder: URL) throws -> [URL] {
    try items.map { try place($0, into: folder) { try FileManager.default.copyItem(at: $0, to: $1) } }
  }

  /// Moves each item into `folder`. Returns (from, to) pairs so Undo can move them back.
  public static func move(_ items: [URL], into folder: URL) throws -> [(from: URL, to: URL)] {
    var done: [(URL, URL)] = []
    for item in items {
      if item.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { continue } // already there
      done.append((item, try place(item, into: folder) { try FileManager.default.moveItem(at: $0, to: $1) }))
    }
    return done
  }

  /// Renames in place to `base` (+ the same extension) without replacing anything.
  public static func rename(_ url: URL, to base: String) throws -> URL {
    let ext = url.hasDirectoryPath ? "" : url.pathExtension
    let folder = url.deletingLastPathComponent()
    if base == (ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent) { return url }
    for attempt in 1...999 {
      let target = folder.appendingPathComponent(Output.name(base: base, ext: ext, attempt: attempt))
      if renamex_np(url.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
      guard errno == EEXIST else { throw OutputError.notWritable(String(cString: strerror(errno))) }
    }
    throw OutputError.tooManyNames
  }

  /// The folder Terminal should open: the item itself if it is a folder, else the folder it is in.
  public static func terminalFolder(for url: URL) -> URL {
    (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? url : url.deletingLastPathComponent()
  }

  private static func place(_ item: URL, into folder: URL, _ op: (URL, URL) throws -> Void) throws -> URL {
    let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    let ext = isDir ? "" : item.pathExtension
    let base = isDir ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent
    for attempt in 1...999 {
      let target = folder.appendingPathComponent(Output.name(base: base, ext: ext, attempt: attempt))
      do { try op(item, target); return target }
      catch let e as CocoaError where e.code == .fileWriteFileExists { continue }
    }
    throw OutputError.tooManyNames
  }
}

/// Rename templates: "{name}-{w}x{h}" → "beach-4032x3024". Tokens: {name} {ext} {w} {h} {date} (yyyy-MM-dd,
/// the file's creation date) {n} (1, 2, 3… in drop order). Tokens a file doesn't have (a size for a song) vanish
/// with the separator next to them. Slashes and colons become dashes.
public enum NameTemplate {
  public static let standard = "{name}-{w}x{h}"
  public static let tokens = ["{name}", "{ext}", "{w}", "{h}", "{date}", "{n}"]

  public struct Values: Sendable, Equatable {
    public var name: String, ext: String
    public var width: Int?, height: Int?
    public var date: Date?
    public var index: Int
    public init(name: String, ext: String, width: Int? = nil, height: Int? = nil, date: Date? = nil, index: Int = 1) {
      self.name = name; self.ext = ext; self.width = width; self.height = height; self.date = date; self.index = index
    }
  }

  public static func render(_ template: String, _ v: Values) -> String {
    var s = template
    if v.width == nil || v.height == nil { s = s.replacingOccurrences(of: "{w}x{h}", with: "") }
    let date = v.date.map { d -> String in
      let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }
    for (token, value) in [("{name}", v.name), ("{ext}", v.ext), ("{w}", v.width.map(String.init)), ("{h}", v.height.map(String.init)),
                           ("{date}", date), ("{n}", String(v.index))] {
      s = s.replacingOccurrences(of: token, with: value ?? "")
    }
    s = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    // Tidy what vanished tokens left: doubled separators and separators at either end.
    while let r = s.range(of: #"([-_ ])[-_ ]+"#, options: .regularExpression) { s.replaceSubrange(r, with: String(s[r].prefix(1))) }
    s = s.trimmingCharacters(in: CharacterSet(charactersIn: "-_ "))
    return s.isEmpty ? v.name : s
  }

  // The rename sheet: Rename asks for the new name instead of using a template hidden in Settings.

  /// What the field starts with: one file → its own name (selected, ready to type over); several → the last pattern.
  public static func initial(names: [String], last: String?) -> String {
    names.count == 1 ? names[0] : (last.flatMap { isPattern($0) ? $0 : nil } ?? "{name} {n}")
  }

  /// Only text with a token is remembered as "the last pattern" (a typed name is for that one file).
  public static func isPattern(_ s: String) -> Bool { tokens.contains { s.contains($0) } }

  /// The live preview: "beach-4032x3024.jpg", or for a batch "beach 1.jpg + 2 more". A literal name for several files
  /// gets " {n}" so they don't all fight for one name.
  public static func effective(_ text: String, count: Int) -> String {
    count > 1 && !text.contains("{n}") && !text.contains("{name}") ? text + " {n}" : text
  }

  public static func preview(_ text: String, first: Values, count: Int) -> String {
    let name = render(effective(text, count: count), first) + (first.ext.isEmpty ? "" : "." + first.ext)
    return count > 1 ? "\(name) + \(count - 1) more" : name
  }

  /// The values for one file: pixel size for photos (as shown, rotation applied), creation date.
  public static func values(for url: URL, index: Int) -> Values {
    var v = Values(name: url.deletingPathExtension().lastPathComponent, ext: url.pathExtension, index: index)
    v.date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
       let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
       let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
      let turned = (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
      (v.width, v.height) = turned ? (h, w) : (w, h)
    }
    return v
  }
}
