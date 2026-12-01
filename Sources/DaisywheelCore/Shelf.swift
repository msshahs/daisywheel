import Foundation

/// The Shelf's files, kept as app-scoped security-scoped bookmarks,
/// so the shelf survives a relaunch. Holds references only: originals never move.
public final class ShelfStore {
  public private(set) var items: [URL] = []
  /// Items whose file is gone (deleted, or on a volume that isn't mounted) at the last load. Dropped from the list.
  public private(set) var lost = 0

  private let defaults: UserDefaults
  private let key = "shelfItems"
  private let scoped: Bool

  public init(defaults: UserDefaults = .standard, securityScoped: Bool = true) {
    self.defaults = defaults
    self.scoped = securityScoped
  }

  deinit { stopAll() }

  public func load() {
    stopAll()
    items = []; lost = 0
    var kept: [Data] = []
    for data in defaults.array(forKey: key) as? [Data] ?? [] {
      var stale = false
      guard let url = try? URL(resolvingBookmarkData: data, options: scoped ? [.withSecurityScope, .withoutUI] : [.withoutUI],
                               bookmarkDataIsStale: &stale),
            FileManager.default.fileExists(atPath: url.path) else { lost += 1; continue }
      if scoped { _ = url.startAccessingSecurityScopedResource() }
      items.append(url)
      kept.append(stale ? ((try? bookmark(url)) ?? data) : data)
    }
    defaults.set(kept, forKey: key)
  }

  /// Adds files and folders not already on the shelf, in order. Returns how many were added.
  /// A file we may only read (a read-only drop) still gets a read-only bookmark.
  @discardableResult
  public func add(_ urls: [URL]) -> Int {
    var list = defaults.array(forKey: key) as? [Data] ?? []
    var known = Set(items.map(Self.id))
    var added = 0
    for url in urls where known.insert(Self.id(url)).inserted {
      guard let data = try? bookmark(url) else { continue }
      list.append(data); added += 1
    }
    defaults.set(list, forKey: key)
    load()
    return added
  }

  public func remove(_ urls: [URL]) {
    let gone = Set(urls.map(Self.id))
    let list = defaults.array(forKey: key) as? [Data] ?? []
    // `load` keeps bookmarks and items in the same order and drops lost ones, so indices line up.
    let keep = zip(list, items).filter { !gone.contains(Self.id($0.1)) }.map(\.0)
    defaults.set(keep, forKey: key)
    load()
  }

  public func clear() {
    defaults.removeObject(forKey: key)
    load()
  }

  /// Whether the shelf panel was open at quit (it reopens at launch if it still has items).
  public var wasOpen: Bool {
    get { defaults.bool(forKey: "shelfOpen") }
    set { defaults.set(newValue, forKey: "shelfOpen") }
  }

  private func bookmark(_ url: URL) throws -> Data {
    guard scoped else { return try url.bookmarkData() }
    do { return try url.bookmarkData(options: [.withSecurityScope]) }
    catch { return try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) }
  }

  private func stopAll() { if scoped { items.forEach { $0.stopAccessingSecurityScopedResource() } } }
  static func id(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
}

/// "Shake while dragging" opens the shelf at the pointer. Fed by the drag poll (60 Hz, only during a file drag):
/// a shake is 4 or more sideways direction changes, each at least `minTravel` points, within `window` seconds.
public struct ShakeDetector: Sendable {
  public var minTravel: Double = 28
  public var window: Double = 0.6
  public var needed = 4
  private var extreme: Double?       // furthest x of the current stroke (or the start point)
  private var direction = 0.0        // -1 left, 1 right, 0 not moving yet
  private var turns: [Double] = []   // times of the direction changes

  public init() {}

  public mutating func reset() { extreme = nil; direction = 0; turns = [] }

  /// Returns true once per shake (then starts over).
  public mutating func feed(x: Double, at t: Double) -> Bool {
    guard let e = extreme else { extreme = x; return false }
    if direction == 0 {
      if abs(x - e) >= minTravel { direction = x > e ? 1 : -1; extreme = x }
    } else if (x - e) * direction > 0 {
      extreme = x // the stroke goes on
    } else if (e - x) * direction >= minTravel {
      turns.append(t); direction = -direction; extreme = x
    }
    turns.removeAll { t - $0 > window }
    if turns.count >= needed { reset(); return true }
    return false
  }
}
