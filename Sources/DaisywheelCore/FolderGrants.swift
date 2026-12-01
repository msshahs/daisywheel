import Foundation

/// Folders the user allowed with NSOpenPanel, kept as app-scoped security-scoped bookmarks.
/// Access is started at load and held while the app runs (Tangerine's model).
public final class FolderGrants {
  public private(set) var folders: [URL] = []
  /// Bookmarks that failed to resolve at the last load. The app must ask again, never fail silently.
  public private(set) var lost = 0

  private let defaults: UserDefaults
  private let key = "folderGrants"
  private let options: URL.BookmarkCreationOptions

  public init(defaults: UserDefaults = .standard, securityScoped: Bool = true) {
    self.defaults = defaults
    self.options = securityScoped ? [.withSecurityScope] : []
  }

  deinit { folders.forEach { $0.stopAccessingSecurityScopedResource() } }

  public func load() {
    folders.forEach { $0.stopAccessingSecurityScopedResource() }
    folders = []; lost = 0
    var kept: [Data] = []
    for data in defaults.array(forKey: key) as? [Data] ?? [] {
      var stale = false
      guard let url = try? URL(resolvingBookmarkData: data, options: resolveOptions, bookmarkDataIsStale: &stale) else {
        lost += 1; continue
      }
      _ = url.startAccessingSecurityScopedResource()
      folders.append(url)
      kept.append(stale ? ((try? url.bookmarkData(options: options)) ?? data) : data)
    }
    defaults.set(kept, forKey: key)
  }

  public func add(_ folder: URL) throws {
    let data = try folder.bookmarkData(options: options)
    defaults.set((defaults.array(forKey: key) as? [Data] ?? []) + [data], forKey: key)
    load()
  }

  /// Removes one grant (index into `folders`; `load` keeps bookmarks and folders in the same order).
  public func remove(at index: Int) {
    var list = defaults.array(forKey: key) as? [Data] ?? []
    guard list.indices.contains(index) else { return }
    folders[index].stopAccessingSecurityScopedResource()
    list.remove(at: index)
    defaults.set(list, forKey: key)
    load()
  }

  public func removeAll() {
    defaults.removeObject(forKey: key)
    load()
  }

  private var resolveOptions: URL.BookmarkResolutionOptions { options.contains(.withSecurityScope) ? [.withSecurityScope] : [] }

  /// The grant that contains `folder`, if any. Path-component match, so "/a/Docs2" is not inside "/a/Docs".
  public static func covering(_ folder: URL, in grants: [URL]) -> URL? {
    let target = folder.standardizedFileURL.pathComponents
    return grants.first { grant in
      let g = grant.standardizedFileURL.pathComponents
      return g.count <= target.count && Array(target.prefix(g.count)) == g
    }
  }
}
