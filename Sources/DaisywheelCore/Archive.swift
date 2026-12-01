import Compression
import Foundation
import zlib

/// Zip and Unzip (Actions wheel). Zipping uses Apple's own zipper (`NSFileCoordinator` `.forUploading`, the
/// same one Finder and iCloud use: deflate, zip64, sandbox-safe, no subprocess). Unzipping uses `ZipReader`
/// below (Compression framework inflate), because no Apple API unpacks a zip in-process: Apple Archive reads
/// only .aar, and `ditto`/`unzip` would be a subprocess.
public enum Archive {
  public static let maxEntries = 10_000
  public static let maxBytes: UInt64 = 10_000_000_000 // 10 GB unpacked

  /// `items` → one zip at `target`. A single folder is zipped as itself ("Photos.zip" → "Photos/…").
  /// Anything else is first cloned into a folder called `name` in `scratch` (instant on APFS), so the zip
  /// unpacks into that one folder, like Finder's "Archive.zip".
  public static func zip(_ items: [URL], name: String, at target: URL, scratch: URL) throws -> [String] {
    let fm = FileManager.default
    for item in items {
      guard (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { throw OutputError.notARegularFile }
    }
    var root = items[0]
    if !(items.count == 1 && isFolder(items[0])) {
      root = scratch.appendingPathComponent(name, isDirectory: true)
      try fm.createDirectory(at: root, withIntermediateDirectories: true)
      for item in items {
        let base = item.deletingPathExtension().lastPathComponent, ext = item.pathExtension
        for attempt in 1...999 { // two "notes.txt" from different folders: "notes 2.txt"
          let to = root.appendingPathComponent(isFolder(item) ? Output.name(base: item.lastPathComponent, ext: "", attempt: attempt)
                                                             : Output.name(base: base, ext: ext, attempt: attempt))
          if fm.fileExists(atPath: to.path) { continue }
          try fm.copyItem(at: item, to: to)
          break
        }
      }
    }
    var coordinated: NSError?, copyError: Error?
    NSFileCoordinator().coordinate(readingItemAt: root, options: .forUploading, error: &coordinated) { zipped in
      do { try fm.copyItem(at: zipped, to: target) } catch { copyError = error }
    }
    if let e = coordinated ?? copyError as NSError? { throw ConvertError.limit("macOS couldn't make the zip: \(e.localizedDescription)") }
    // Output check: it reads back and holds every file.
    let entries = try ZipReader(target).entries.filter { !$0.isDirectory && !$0.name.hasPrefix("__MACOSX/") }
    let files = items.reduce(0) { $0 + fileCount($1) }
    guard entries.count >= files else { throw ConvertError.checkFailed(["The zip holds \(entries.count) of \(files) files."]) }
    let inBytes = items.reduce(0) { $0 + size($1) }, outBytes = Compress.bytes(target)
    let count = "\(files) file\(files == 1 ? "" : "s")"
    return [Double(outBytes) < Double(inBytes) * 0.95 ? "\(count) · \(Compress.sizeLine(inBytes, outBytes))"
                                                      : "\(count) zipped (already compressed, so about the same size)"]
  }

  /// Unpacks `zip` into `folder` (which must be empty). Refuses names that escape the folder ("../", "/…"),
  /// never creates symlinks, stops at `maxEntries` / `maxBytes`, and checks every file's CRC and size.
  public static func unzip(_ zip: URL, into folder: URL) throws -> (files: Int, skipped: Int) {
    let reader = try ZipReader(zip)
    let entries = reader.entries
    guard entries.count <= maxEntries else { throw ConvertError.limit("This zip has more than \(maxEntries.formatted()) items.") }
    let total = entries.reduce(UInt64(0)) { $0 &+ $1.size }
    guard total <= maxBytes else { throw ConvertError.limit("This zip unpacks to more than 10 GB.") }
    if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
       Int64(total) > free { throw ConvertError.limit("Not enough free space to unpack this zip.") }
    // Check every name before writing anything.
    let plans = try entries.map { e in (e, try ZipReader.safeComponents(e.name)) }
    let root = folder.standardizedFileURL.path
    var files = 0, skipped = 0
    for (e, parts) in plans {
      if parts.first == "__MACOSX" { continue } // Finder's resource-fork copies
      if e.isSymlink { skipped += 1; continue }  // never create links: they could point anywhere
      if e.encrypted { throw ConvertError.limit("This zip is password-protected. Open it with Archive Utility instead.") }
      let dest = parts.reduce(folder) { $0.appendingPathComponent($1) }
      guard dest.standardizedFileURL.path.hasPrefix(root + "/") else { throw ZipReader.unsafe(e.name) }
      if e.isDirectory { try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true); continue }
      try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      try reader.extract(e, to: dest)
      files += 1
    }
    return (files, skipped)
  }

  static func isFolder(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
  }

  static func fileCount(_ url: URL) -> Int {
    guard isFolder(url) else { return 1 }
    let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey])
    return (e?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.count
  }

  static func size(_ url: URL) -> Int64 {
    guard isFolder(url) else { return Compress.bytes(url) }
    let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
    return (e?.allObjects as? [URL] ?? []).reduce(0) { $0 + Compress.bytes($1) }
  }
}

/// A zip reader: central directory (zip64 too), stored and deflated entries, streamed to disk.
public struct ZipReader {
  public struct Entry: Sendable {
    public var name: String
    var method: UInt16, flags: UInt16, crc: UInt32
    var packed: UInt64, size: UInt64, offset: UInt64
    var mode: UInt32, dosDate: UInt16, dosTime: UInt16
    public var isDirectory: Bool { name.hasSuffix("/") || mode & UInt32(S_IFMT) == UInt32(S_IFDIR) }
    public var isSymlink: Bool { mode & UInt32(S_IFMT) == UInt32(S_IFLNK) }
    var encrypted: Bool { flags & 1 != 0 }
  }

  let data: Data
  public let entries: [Entry]

  static let damaged = ConvertError.limit("This zip is damaged or isn't a zip.")
  static func unsafe(_ name: String) -> ConvertError {
    .limit("This zip has an unsafe name (\(name.prefix(60))) that would write outside its folder, so nothing was unpacked.")
  }

  public init(_ url: URL) throws {
    guard let d = try? Data(contentsOf: url, options: .alwaysMapped), d.count >= 22 else { throw Self.damaged }
    data = d
    // End of central directory: the last "PK\5\6" within the final 64 KB + 22 bytes.
    var eocd = -1
    for i in stride(from: d.count - 22, through: max(0, d.count - 22 - 65_535), by: -1) where Self.u32(d, i) == 0x0605_4b50 { eocd = i; break }
    guard eocd >= 0, let n16 = Self.u16(d, eocd + 10), let cd32 = Self.u32(d, eocd + 16) else { throw Self.damaged }
    var count = UInt64(n16), cd = UInt64(cd32)
    if n16 == 0xFFFF || cd32 == 0xFFFF_FFFF { // zip64
      guard Self.u32(d, eocd - 20) == 0x0706_4b50, let at = Self.u64(d, eocd - 12), Self.u32(d, Int(at)) == 0x0606_4b50,
            let n = Self.u64(d, Int(at) + 32), let off = Self.u64(d, Int(at) + 48) else { throw Self.damaged }
      count = n; cd = off
    }
    guard count <= UInt64(Archive.maxEntries) * 2 else { throw ConvertError.limit("This zip has more than \(Archive.maxEntries.formatted()) items.") }
    var list: [Entry] = []
    var p = Int(clamping: cd)
    for _ in 0..<count {
      guard Self.u32(d, p) == 0x0201_4b50, let flags = Self.u16(d, p + 8), let method = Self.u16(d, p + 10),
            let time = Self.u16(d, p + 12), let date = Self.u16(d, p + 14), let crc = Self.u32(d, p + 16),
            let packed = Self.u32(d, p + 20), let size = Self.u32(d, p + 24), let nl = Self.u16(d, p + 28),
            let xl = Self.u16(d, p + 30), let cl = Self.u16(d, p + 32), let attrs = Self.u32(d, p + 38),
            let off = Self.u32(d, p + 42), p + 46 + Int(nl) + Int(xl) <= d.count else { throw Self.damaged }
      let nameData = d.subdata(in: (p + 46)..<(p + 46 + Int(nl)))
      let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
      var e = Entry(name: name, method: method, flags: flags, crc: crc, packed: UInt64(packed), size: UInt64(size),
                    offset: UInt64(off), mode: attrs >> 16, dosDate: date, dosTime: time)
      // Zip64 extra field: 64-bit values, in this order, for each field that is 0xFFFFFFFF.
      var x = p + 46 + Int(nl)
      while x + 4 <= p + 46 + Int(nl) + Int(xl), let id = Self.u16(d, x), let len = Self.u16(d, x + 2) {
        if id == 1 {
          var q = x + 4
          if size == 0xFFFF_FFFF, let v = Self.u64(d, q) { e.size = v; q += 8 }
          if packed == 0xFFFF_FFFF, let v = Self.u64(d, q) { e.packed = v; q += 8 }
          if off == 0xFFFF_FFFF, let v = Self.u64(d, q) { e.offset = v }
        }
        x += 4 + Int(len)
      }
      list.append(e)
      p += 46 + Int(nl) + Int(xl) + Int(cl)
    }
    entries = list
  }

  /// Path parts of an entry name, or an error if it is absolute or climbs out ("..").
  public static func safeComponents(_ name: String) throws -> [String] {
    let n = name.replacingOccurrences(of: "\\", with: "/")
    guard !n.hasPrefix("/"), !n.contains("\0") else { throw unsafe(name) }
    let parts = n.split(separator: "/").map(String.init).filter { $0 != "." }
    guard !parts.isEmpty, parts.count <= 64, !parts.contains(".."), parts.allSatisfy({ $0.utf8.count <= 255 }) else { throw unsafe(name) }
    return parts
  }

  /// Streams one entry to a new file (`O_EXCL | O_NOFOLLOW`: never replaces or follows anything).
  func extract(_ e: Entry, to url: URL) throws {
    let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, e.mode & 0o111 != 0 ? 0o755 : 0o644)
    guard fd >= 0 else { throw errno == EEXIST ? ConvertError.limit("This zip contains the same name twice (\(e.name.prefix(60))).") : OutputError.notWritable(String(cString: strerror(errno))) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try unpack(e) { try handle.write(contentsOf: $0) }
    try handle.close()
    if let date = Self.date(e.dosDate, e.dosTime) { try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
  }

  /// One entry into memory (parts of EPUB, XLSX and PPTX files).
  func read(_ e: Entry) throws -> Data {
    var out = Data()
    try unpack(e) { out.append($0) }
    return out
  }

  /// Unpacks one entry in chunks, checking its CRC and that it unpacks to exactly the size it claims (zip-bomb guard).
  private func unpack(_ e: Entry, into sink: @escaping (Data) throws -> Void) throws {
    guard let nl = Self.u16(data, Int(e.offset) + 26), let xl = Self.u16(data, Int(e.offset) + 28),
          Self.u32(data, Int(e.offset)) == 0x0403_4b50 else { throw Self.damaged }
    let start = Int(e.offset) + 30 + Int(nl) + Int(xl)
    guard start >= 0, UInt64(start) + e.packed <= UInt64(data.count) else { throw Self.damaged }
    guard e.method == 0 || e.method == 8 else { throw ConvertError.limit("This zip uses a packing method macOS can't read here (\(e.method)).") }
    var written: UInt64 = 0, crc = crc32(0, nil, 0)
    let checked: (Data) throws -> Void = { chunk in
      written += UInt64(chunk.count)
      guard written <= e.size else { throw Self.damaged } // more than it claims: stop
      crc = chunk.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
      try sink(chunk)
    }
    let packed = data[start..<(start + Int(e.packed))]
    let step = 1 << 16
    if e.method == 0 {
      for i in stride(from: packed.startIndex, to: packed.endIndex, by: step) { try checked(packed[i..<min(i + step, packed.endIndex)]) }
    } else {
      let filter = try OutputFilter(.decompress, using: .zlib, bufferCapacity: step) { if let d = $0 { try checked(d) } }
      for i in stride(from: packed.startIndex, to: packed.endIndex, by: step) { try filter.write(packed[i..<min(i + step, packed.endIndex)]) }
      try filter.finalize()
    }
    guard written == e.size, crc == e.crc else { throw ConvertError.checkFailed(["\(e.name.prefix(60)) is damaged inside the zip."]) }
  }

  static func date(_ d: UInt16, _ t: UInt16) -> Date? {
    var c = DateComponents()
    c.year = 1980 + Int(d >> 9); c.month = Int(d >> 5 & 0xF); c.day = Int(d & 0x1F)
    c.hour = Int(t >> 11); c.minute = Int(t >> 5 & 0x3F); c.second = Int(t & 0x1F) * 2
    return Calendar(identifier: .gregorian).date(from: c)
  }

  static func u16(_ d: Data, _ i: Int) -> UInt16? {
    guard i >= 0, i + 2 <= d.count else { return nil }
    return d.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt16.self)) }
  }
  static func u32(_ d: Data, _ i: Int) -> UInt32? {
    guard i >= 0, i + 4 <= d.count else { return nil }
    return d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
  }
  static func u64(_ d: Data, _ i: Int) -> UInt64? {
    guard i >= 0, i + 8 <= d.count else { return nil }
    return d.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
  }
}

/// A zip-based document (EPUB, XLSX, PPTX) read part by part into memory, never onto disk.
/// Refuses more than 10,000 parts, more than 200 MB unpacked, and password-protected parts.
struct ZipPackage {
  static let maxBytes: UInt64 = 200_000_000
  let zip: ZipReader
  private let parts: [String: ZipReader.Entry]

  init(_ url: URL) throws {
    do { zip = try ZipReader(url) } catch { throw ConvertError.unreadable }
    guard zip.entries.count <= Archive.maxEntries else { throw ConvertError.limit("This file has more than \(Archive.maxEntries.formatted()) parts.") }
    guard zip.entries.reduce(UInt64(0), { $0 &+ $1.size }) <= Self.maxBytes else { throw ConvertError.limit("This file unpacks to more than 200 MB.") }
    guard !zip.entries.contains(where: \.encrypted) else { throw ConvertError.limit("This file is password-protected.") }
    parts = Dictionary(zip.entries.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
  }

  /// The part's bytes, or nil if the package has no such part.
  func data(_ name: String) throws -> Data? {
    try parts[name].map(zip.read)
  }

  /// Office relationships of `part` ("ppt/slides/slide1.xml" → "ppt/slides/_rels/slide1.xml.rels"): id → (resolved part, type).
  func rels(_ part: String) throws -> [String: (target: String, type: String)] {
    let dir = (part as NSString).deletingLastPathComponent, file = (part as NSString).lastPathComponent
    guard let data = try data((dir.isEmpty ? "" : dir + "/") + "_rels/" + file + ".rels") else { return [:] }
    var out: [String: (String, String)] = [:]
    try XMLWalk.run(data, start: { name, a in
      guard name == "Relationship", let id = a["Id"], let t = a["Target"], a["TargetMode"] != "External" else { return }
      out[id] = (Self.resolve(t, from: part), a["Type"] ?? "")
    })
    return out
  }

  /// A relative link inside the package ("../media/a.png" from "ppt/slides/slide1.xml") → its part name ("ppt/media/a.png").
  static func resolve(_ href: String, from part: String) -> String {
    let clean = (href.components(separatedBy: "#")[0].removingPercentEncoding ?? href)
    var path = clean.hasPrefix("/") ? [] : part.split(separator: "/").dropLast().map(String.init)
    for c in clean.split(separator: "/") {
      if c == ".." { _ = path.popLast() } else if c != "." { path.append(String(c)) }
    }
    return path.joined(separator: "/")
  }
}

/// A small in-memory zip writer for the packages we build (DOCX, XLSX, EPUB). Stored or deflated entries, UTF-8 names,
/// no zip64. Adapted from Narengi's `ZipWriter` (MIT, © 2026 Iman Montajabi; see THIRD_PARTY.md).
struct ZipWriter {
  private struct Entry { let name: Data; let method: UInt16; let crc: UInt32; let packed: UInt32; let size: UInt32; let offset: UInt32; let mode: UInt32 }
  private var body = Data()
  private var entries: [Entry] = []
  private let time: UInt16, date: UInt16

  init(date d: Date = Date()) {
    let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: d)
    time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
    date = UInt16((max(1980, c.year ?? 1980) - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
  }

  /// `mode`: Unix mode bits for the external attributes (tests use it to build symlink entries).
  mutating func add(_ name: String, data: Data, compress: Bool = true, mode: UInt32 = 0o100644) throws {
    guard data.count < Int(UInt32.max) / 2, entries.count < 65_000 else { throw ConvertError.encodeFailed }
    let crc = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
    var method: UInt16 = 0, payload = data
    if compress, !data.isEmpty, let deflated = Self.deflate(data), deflated.count < data.count { method = 8; payload = deflated }
    let e = Entry(name: Data(name.utf8), method: method, crc: UInt32(crc), packed: UInt32(payload.count), size: UInt32(data.count),
                  offset: UInt32(body.count), mode: mode)
    body.le(UInt32(0x0403_4b50)); body.le(UInt16(20)); body.le(UInt16(0x0800)); body.le(method); body.le(time); body.le(date)
    body.le(e.crc); body.le(e.packed); body.le(e.size); body.le(UInt16(e.name.count)); body.le(UInt16(0))
    body.append(e.name); body.append(payload)
    entries.append(e)
  }

  mutating func add(_ name: String, text: String) throws { try add(name, data: Data(text.utf8)) }

  func finalized() -> Data {
    var out = body
    let start = UInt32(out.count)
    for e in entries {
      out.le(UInt32(0x0201_4b50)); out.le(UInt16(0x0314)); out.le(UInt16(20)); out.le(UInt16(0x0800)); out.le(e.method)
      out.le(time); out.le(date); out.le(e.crc); out.le(e.packed); out.le(e.size); out.le(UInt16(e.name.count))
      out.le(UInt16(0)); out.le(UInt16(0)); out.le(UInt16(0)); out.le(UInt16(0)); out.le(e.mode << 16); out.le(e.offset)
      out.append(e.name)
    }
    let size = UInt32(out.count) - start
    out.le(UInt32(0x0605_4b50)); out.le(UInt16(0)); out.le(UInt16(0)); out.le(UInt16(entries.count)); out.le(UInt16(entries.count))
    out.le(size); out.le(start); out.le(UInt16(0))
    return out
  }

  /// Raw DEFLATE (what zip entries hold); Apple's COMPRESSION_ZLIB writes exactly that.
  static func deflate(_ data: Data) -> Data? {
    let cap = data.count + data.count / 10 + 1024
    var out = Data(count: cap)
    let n = out.withUnsafeMutableBytes { dst in
      data.withUnsafeBytes { src in
        compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, cap, src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
      }
    }
    return n > 0 ? out.prefix(n) : nil
  }
}

private extension Data {
  mutating func le<T: FixedWidthInteger>(_ v: T) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
