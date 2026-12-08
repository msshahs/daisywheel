import Foundation

public enum OutputError: Error, Equatable, LocalizedError {
  case notARegularFile
  case notWritable(String)
  case tooManyNames

  // 1.0.1: without these the pill showed "The operation couldn't be completed. (OutputError error 0.)".
  public var errorDescription: String? {
    switch self {
    case .notARegularFile: "This isn't a file Daisywheel can read (a link, a package or a folder)."
    case .notWritable(let why): "Couldn't save the copy here (\(why))."
    case .tooManyNames: "There are already 999 copies with this name here. Rename or move some first."
    }
  }
}

/// Safe output: stage on the destination volume, publish without ever overwriting, keep the source's attributes.
public enum Output {
  /// The real home folder. Inside the sandbox `homeDirectoryForCurrentUser` is the container.
  public static var realHome: URL {
    guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return FileManager.default.homeDirectoryForCurrentUser }
    return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
  }

  public static var downloads: URL { realHome.appendingPathComponent("Downloads", isDirectory: true) }

  /// Beside the source when a grant covers its folder, otherwise the fallback (Downloads).
  public static func destination(forSourceFolder folder: URL, grants: [URL], fallback: URL) -> (folder: URL, beside: Bool) {
    // A folder we may use but can't write (read-only, locked volume) falls back like one we may not use.
    let readOnly = FileManager.default.fileExists(atPath: folder.path) && !FileManager.default.isWritableFile(atPath: folder.path)
    return FolderGrants.covering(folder, in: grants) != nil && !readOnly ? (folder, true) : (fallback, false)
  }

  /// "photo.jpg", "photo 2.jpg", … with the whole name kept within 255 UTF-8 bytes. Empty `ext` = a folder.
  public static func name(base: String, ext: String, attempt: Int) -> String {
    let suffix = (attempt > 1 ? " \(attempt)" : "") + (ext.isEmpty ? "" : "." + ext)
    var base = base
    while base.utf8.count + suffix.utf8.count > 255 { base.removeLast() }
    return base + suffix
  }

  /// A staging folder on the destination's volume, so publishing is a rename, not a copy.
  public static func stagingFolder(for destination: URL) -> URL {
    if let url = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                              appropriateFor: destination, create: true) { return url }
    // shortcut: falls back to the temp folder (publish then copies via EXDEV); test on exFAT/SMB.
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// Moves `staged` into `folder` as base.ext, stepping "base 2.ext"… Never overwrites (RENAME_EXCL).
  public static func publish(_ staged: URL, into folder: URL, base: String, ext: String) throws -> URL {
    for attempt in 1...999 {
      let candidate = folder.appendingPathComponent(name(base: base, ext: ext, attempt: attempt))
      if renamex_np(staged.path, candidate.path, UInt32(RENAME_EXCL)) == 0 { return candidate }
      switch errno {
      case EEXIST: continue
      case EXDEV: // other volume: copy (copyItem refuses to overwrite too), then drop the staged file
        do {
          try FileManager.default.copyItem(at: staged, to: candidate)
          try? FileManager.default.removeItem(at: staged)
          return candidate
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
          continue
        } catch {
          try? FileManager.default.removeItem(at: candidate)
          throw OutputError.notWritable(error.localizedDescription)
        }
      case let code: throw OutputError.notWritable(String(cString: strerror(code)))
      }
    }
    throw OutputError.tooManyNames
  }

  /// Copies extended attributes (Finder tags, quarantine, where-froms) and then the creation/modification dates.
  public static func copyAttributes(from source: URL, to target: URL) throws {
    if copyfile(source.path, target.path, nil, copyfile_flags_t(COPYFILE_XATTR)) != 0 {
      throw OutputError.notWritable(String(cString: strerror(errno)))
    }
    let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
    var dates: [FileAttributeKey: Any] = [:]
    dates[.creationDate] = attrs[.creationDate]
    dates[.modificationDate] = attrs[.modificationDate]
    try FileManager.default.setAttributes(dates, ofItemAtPath: target.path)
  }

  /// Removes staging folders a crash or force-quit left behind. Run at launch, before any job.
  /// Only our own temp area: `.itemReplacementDirectory` folders on the boot volume and promise folders live there.
  @discardableResult
  public static func sweepStaging(in temp: URL = FileManager.default.temporaryDirectory, olderThan age: TimeInterval = 600, now: Date = Date()) -> Int {
    let fm = FileManager.default
    var removed = 0
    let roots = [temp, temp.appendingPathComponent("TemporaryItems", isDirectory: true)]
    for root in roots {
      for item in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
        let name = item.lastPathComponent
        let ours = name.hasPrefix("NSIRD_") || name.hasPrefix("(A Document Being Saved") || UUID(uuidString: name) != nil
        guard ours, let date = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              now.timeIntervalSince(date) > age else { continue }
        if (try? fm.removeItem(at: item)) != nil { removed += 1 }
      }
    }
    return removed
  }

  /// A dropped item we will read: a regular file, not a symlink, not a package.
  public static func checkSource(_ url: URL) throws {
    let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isPackageKey])
    guard v.isRegularFile == true, v.isSymbolicLink != true, v.isPackage != true else { throw OutputError.notARegularFile }
  }
}
