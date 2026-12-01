import Foundation

/// Folder drops: convert or compress every supported file inside, recursively, into "<folder> (converted)"
/// beside it, mirroring the subfolders. Hidden files, packages and links are left out; more than `limit` files is refused.
public enum FolderWalk {
  public static let limit = 1_000

  public struct Scan: Equatable, Sendable {
    public var files: [URL] = []
    public var kinds: [MediaKind: Int] = [:]
    public var truncated = false // more than the limit: nothing is converted
    public var owns: [OutputID: Int] = [:] // files already in a format (JPG → JPG is skipped)
    public init() {}
    /// The kind most files are (ties: images first, the order of `MediaKind.allCases`).
    public var dominant: MediaKind? {
      MediaKind.allCases.filter { kinds[$0, default: 0] > 0 }.max { kinds[$0]! < kinds[$1]! || (kinds[$0]! == kinds[$1]! && $0.order > $1.order) }
    }
    /// How many files a petal would touch: "Save 96 as JPG".
    public func count(_ item: WheelItem) -> Int {
      let all = kinds.reduce(0) { n, kv in n + (FolderWalk.applies(item, to: kv.key) ? kv.value : 0) }
      if case .convert(let o) = item { return all - owns[o, default: 0] }
      return all
    }
  }

  /// Lists the folder's regular files, depth first, sorted by path, stopping after `limit` + 1.
  public static func scan(_ root: URL, limit: Int = limit) -> Scan {
    var s = Scan()
    let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .isDirectoryKey]
    guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return s }
    for case let url as URL in e {
      guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
      if v.isPackage == true { e.skipDescendants(); continue }
      guard v.isRegularFile == true, v.isSymbolicLink != true else { continue }
      if s.files.count == limit { s.truncated = true; break }
      s.files.append(url)
      s.kinds[MediaKind(url: url), default: 0] += 1
      if let o = Catalog.ownFormat(of: url) { s.owns[o, default: 0] += 1 }
    }
    s.files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    return s
  }

  /// The subfolders between `root` and the file: ["2024", "Trip"] for root/2024/Trip/a.jpg.
  public static func relativeFolders(_ file: URL, in root: URL) -> [String] {
    let r = root.standardizedFileURL.pathComponents, f = file.standardizedFileURL.deletingLastPathComponent().pathComponents
    guard f.count >= r.count, Array(f.prefix(r.count)) == r else { return [] }
    return Array(f.dropFirst(r.count))
  }

  public static func mirrorName(_ root: URL) -> String { root.lastPathComponent + " (converted)" }

  /// Whether a petal does anything for files of this kind.
  public static func applies(_ item: WheelItem, to kind: MediaKind) -> Bool {
    switch item {
    case .convert(let o): Catalog.op(o, for: kind) != nil // an image → PDF is one PDF per image here
    case .tool(let t): ToolID.all(for: kind).contains(t) && ![.merge, .split].contains(t)
    default: false
    }
  }

  /// Wheels for a folder drop. Before the drop the folder can only be read inside an allowed folder; then the
  /// petals follow what is inside (most common kind first). Unknown contents: photos. Too many files: Actions only.
  public static func pages(scan: Scan?, caps: Capabilities, hidden: Set<OutputID> = [], order: [MediaKind: [OutputID]] = [:]) -> [WheelPage] {
    let actions = WheelPlanner.paged(.actions, WheelPlanner.actions(archives: false, folder: true).map { .action($0) }, dimmed: [])
    if scan?.truncated == true || scan.map({ $0.files.isEmpty }) == true { return [actions] }
    let kind = scan?.dominant ?? .image
    var pages: [WheelPage] = []
    let outputs = WheelPlanner.sharedOutputs(kinds: [kind], caps: caps, hidden: hidden, order: order).filter { applies(.convert($0), to: kind) }
    if !outputs.isEmpty { pages.append(WheelPlanner.paged(.convert, outputs.map { .convert($0) }, dimmed: [])) }
    let tools = ToolID.all(for: kind).filter { applies(.tool($0), to: kind) && ($0.isCompress || [.stripLocation, .stripMetadata].contains($0)) }
    if !tools.isEmpty { pages.append(WheelPlanner.paged(.tools, tools.map { .tool($0) }, dimmed: [])) }
    return pages + [actions]
  }
}

extension MediaKind {
  var order: Int { MediaKind.allCases.firstIndex(of: self)! }
}

public extension ConvertJob {
  /// One folder → "<folder> (converted)" beside it (or in `fallback`), every applicable file converted into the
  /// matching subfolder. Files that don't apply are skipped and counted; one failure never stops the rest.
  /// The mirror is built in staging and published in one rename, so a half-done folder never appears.
  static func folder(_ root: URL, item: WheelItem, options: ConvertOptions = .init(), grants: [URL], fallback: URL = Output.downloads,
                     limit: Int = FolderWalk.limit, concurrency: Int = 2,
                     progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> JobResult {
    let scan = FolderWalk.scan(root, limit: limit)
    if scan.truncated { throw ConvertError.limit("This folder has more than \(limit.formatted()) files. Pick a smaller folder.") }
    let todo = scan.files.filter { f in
      guard FolderWalk.applies(item, to: MediaKind(url: f)) else { return false }
      if case .convert(let o) = item, Catalog.ownFormat(of: f) == o { return false } // already that format
      return true
    }
    guard !todo.isEmpty else { throw ConvertError.limit("Nothing in this folder can be made into \(item.label).") }
    let dest = Output.destination(forSourceFolder: root.deletingLastPathComponent(), grants: grants, fallback: fallback)
    let staging = Output.stagingFolder(for: dest.folder)
    defer { try? FileManager.default.removeItem(at: staging) }
    let mirror = staging.appendingPathComponent(FolderWalk.mirrorName(root), isDirectory: true)
    let fm = FileManager.default
    var dirs: [URL] = []
    for f in todo {
      var dir = mirror
      for part in FolderWalk.relativeFolders(f, in: root) { dir.appendPathComponent(part, isDirectory: true) }
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      dirs.append(dir)
    }
    let folders = dirs
    final class Done: @unchecked Sendable { // progress counts finished files (each file's own progress isn't shown)
      private var n = 0; private let lock = NSLock()
      func bump() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
    }
    let done = Done(), total = Double(todo.count)
    let results = await Batch.run(count: todo.count, limit: concurrency, job: { i, _ in
      let r: JobResult
      switch item {
      case .convert(let o): r = try await ConvertJob.run([todo[i]], to: o, options: options, grants: [], into: folders[i])
      case .tool(let t): r = try await ConvertJob.run([todo[i]], tool: t, options: options, grants: [], into: folders[i])
      default: throw ConvertError.unsupported(item.label)
      }
      progress(Double(done.bump()) / total)
      return r
    }, events: { _ in })
    var saved = 0, small = 0
    var failed: [String] = []
    for (f, r) in Swift.zip(todo, results) {
      switch r {
      case .success(let j): if j.outputs.isEmpty { small += 1 } else { saved += 1 }
      case .failure(let e): failed.append("\(f.lastPathComponent): \(e.localizedDescription)")
      }
    }
    guard saved > 0 else { throw ConvertError.limit(failed.isEmpty ? "Every file is already small: nothing to save." : "No file could be converted. " + failed.prefix(2).joined(separator: "; ")) }
    try Output.copyAttributes(from: root, to: mirror)
    let url = try Output.publish(mirror, into: dest.folder, base: FolderWalk.mirrorName(root), ext: "")
    var lines = ["\(saved) of \(scan.files.count) file\(scan.files.count == 1 ? "" : "s") saved in a folder"]
    let skipped = scan.files.count - todo.count
    if skipped > 0 { lines.append("\(skipped) skipped (already \(item.label), or \(item.label) doesn't apply)") }
    if small > 0 { lines.append("\(small) already small: left out") }
    if !failed.isEmpty { lines.append("\(failed.count) failed: " + failed.prefix(2).joined(separator: "; ")) }
    return JobResult(sources: [root], outputs: [url], beside: dest.beside, changes: lines)
  }
}
