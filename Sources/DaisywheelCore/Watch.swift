import CoreServices
import Foundation

/// Watch folders (off by default): a granted folder whose new files of one kind are converted beside themselves.
public enum WatchPreset: String, Codable, CaseIterable, Sendable {
  case screenshotsToJPG, heicToJPG, pngToJPG, imagesToHEIC

  public var title: String {
    switch self {
    case .screenshotsToJPG: "Screenshots → JPG"; case .heicToJPG: "HEIC → JPG"
    case .pngToJPG: "PNG → JPG"; case .imagesToHEIC: "JPG and PNG → HEIC"
    }
  }
  public var detail: String {
    switch self {
    case .screenshotsToJPG: "New screenshots get a JPG copy, about a tenth of the size."
    case .heicToJPG: "iPhone photos (AirDrop, downloads) get a JPG copy that opens anywhere."
    case .pngToJPG: "Every new PNG gets a JPG copy."
    case .imagesToHEIC: "New JPG and PNG pictures get a HEIC copy, about half the size."
    }
  }
  /// File extensions this preset converts. Never includes its own output's extension, so it can't feed itself.
  public var sources: Set<String> {
    switch self {
    case .screenshotsToJPG, .pngToJPG: ["png"]
    case .heicToJPG: ["heic", "heif"]
    case .imagesToHEIC: ["jpg", "jpeg", "png"]
    }
  }
  public var output: OutputID { self == .imagesToHEIC ? .heic : .jpg }
  /// Only macOS screenshots: the screenshot tool tags them (kMDItemIsScreenCapture); the name is the fallback.
  public var screenshotsOnly: Bool { self == .screenshotsToJPG }
}

public struct WatchRule: Codable, Equatable, Sendable, Identifiable {
  public var id = UUID()
  public var bookmark: Data
  public var path: String
  public var preset: WatchPreset
  public var enabled = true
  public init(bookmark: Data, path: String, preset: WatchPreset) { self.bookmark = bookmark; self.path = path; self.preset = preset }
}

/// Which FSEvents paths to convert. Pure, so loop prevention is unit-tested:
/// only new or renamed-in regular files directly inside the folder (not subfolders, so our "pages" folders and the
/// copies we publish never count), visible, of the preset's source types, not something we wrote ourselves.
public enum WatchFilter {
  public static let created = UInt32(kFSEventStreamEventFlagItemCreated), renamed = UInt32(kFSEventStreamEventFlagItemRenamed)
  public static let removed = UInt32(kFSEventStreamEventFlagItemRemoved), isFile = UInt32(kFSEventStreamEventFlagItemIsFile)

  public static func candidates(paths: [String], flags: [UInt32], folder: URL, preset: WatchPreset, produced: Set<String>,
                                isScreenshot: (String) -> Bool = { _ in true }) -> [URL] {
    let dir = folder.standardizedFileURL.path
    var seen = Set<String>(), out: [URL] = []
    for (path, f) in zip(paths, flags) {
      let url = URL(fileURLWithPath: path).standardizedFileURL
      let name = url.lastPathComponent
      guard f & isFile != 0, f & (created | renamed) != 0, f & removed == 0,
            url.deletingLastPathComponent().path == dir,
            !name.hasPrefix("."), !name.hasPrefix("~"),
            preset.sources.contains(url.pathExtension.lowercased()),
            !produced.contains(url.path),
            !preset.screenshotsOnly || isScreenshot(url.path),
            seen.insert(url.path).inserted else { continue }
      out.append(url)
    }
    return out
  }

  /// macOS marks its screenshots with kMDItemIsScreenCapture; older or renamed ones keep the localized name.
  public static func isScreenshot(_ path: String) -> Bool {
    if getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0 { return true }
    let name = URL(fileURLWithPath: path).lastPathComponent
    return ["Screenshot", "Screen Shot", "CleanShot"].contains { name.hasPrefix($0) }
  }
}

/// When a new file in a watch folder is ready: size > 0 and the same at two checks `interval` apart (downloads, AirDrop and
/// Finder copies write in steps). 1.5 s coalescing + 1 s checks took ~5 s; now ~0.3 s + 0.4 s + the conversion.
public enum WatchSettle {
  public static let latency = 0.3, interval = 0.4, maxTries = 50 // gives up on a file still growing after ~20 s
  public enum Step: Equatable, Sendable { case ready, wait, giveUp }
  public static func step(size: Int?, lastSize: Int?, tries: Int) -> Step {
    if let size, size > 0, size == lastSize { return .ready }
    return tries < maxTries ? .wait : .giveUp
  }
  /// The size on disk now (URL resource values are cached and would hide a file that is still growing).
  public static func size(_ url: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int }
}

/// One FSEvents stream over a few folders. Event-driven: no timer, no polling; events are coalesced by `latency`.
/// `kFSEventStreamCreateFlagIgnoreSelf` drops the events of our own writes, the first guard against converting our copies.
public final class FolderWatcher: @unchecked Sendable { // shortcut: the stream and handler are only touched on `queue`
  private var stream: FSEventStreamRef?
  private let queue = DispatchQueue(label: "app.daisywheel.watch", qos: .utility)
  private let handler: @Sendable ([String], [UInt32]) -> Void

  public init(handler: @escaping @Sendable ([String], [UInt32]) -> Void) { self.handler = handler }
  deinit { stop() }

  public func start(_ folders: [URL], latency: Double = WatchSettle.latency) {
    stop()
    guard !folders.isEmpty else { return }
    var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf | kFSEventStreamCreateFlagUseCFTypes)
    let cb: FSEventStreamCallback = { _, info, n, paths, flags, _ in
      guard let info else { return }
      let me = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
      let list = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
      me.handler(list, (0..<n).map { flags[$0] })
    }
    guard let s = FSEventStreamCreate(nil, cb, &ctx, folders.map(\.path) as CFArray,
                                      FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags)) else { return }
    FSEventStreamSetDispatchQueue(s, queue)
    FSEventStreamStart(s)
    stream = s
  }

  public func stop() {
    guard let s = stream else { return }
    FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
    stream = nil
  }

  public var isRunning: Bool { stream != nil }
}
