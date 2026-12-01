import AppKit
import DaisywheelCore
import os

/// Watch folders (off by default): one FSEvents stream over the granted folders. Event-driven: with a
/// watch on and nothing arriving, no timer runs and the process stays asleep (energy-check measures it).
@MainActor @Observable final class WatchService {
  private(set) var rules: [WatchRule] = []
  @ObservationIgnored weak var app: AppDelegate?
  @ObservationIgnored private var folders: [UUID: URL] = [:]   // resolved, security-scoped
  @ObservationIgnored private var produced = Set<String>()     // our outputs + sources done: never processed again
  @ObservationIgnored private var watcher: FolderWatcher?
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let log = Logger(subsystem: "app.daisywheel.Daisywheel", category: "watch")

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  func load() {
    rules = (defaults.data(forKey: "watchRules")).flatMap { try? JSONDecoder().decode([WatchRule].self, from: $0) } ?? []
    restart()
  }

  private func save() {
    defaults.set(try? JSONEncoder().encode(rules), forKey: "watchRules")
    restart()
  }

  func add(_ folder: URL, preset: WatchPreset) throws {
    let data = try folder.bookmarkData(options: [.withSecurityScope])
    rules.append(WatchRule(bookmark: data, path: folder.path, preset: preset))
    save()
  }

  func remove(_ id: UUID) { rules.removeAll { $0.id == id }; save() }
  func removeAll() { rules = []; save() }
  func setEnabled(_ id: UUID, _ on: Bool) {
    guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
    rules[i].enabled = on
    save()
  }

  var activeCount: Int { rules.filter(\.enabled).count }

  /// One stream for every enabled rule's folder; none at all when no rule is on.
  private func restart() {
    watcher?.stop(); watcher = nil
    folders.values.forEach { $0.stopAccessingSecurityScopedResource() }
    folders = [:]
    for r in rules where r.enabled {
      var stale = false
      guard let url = try? URL(resolvingBookmarkData: r.bookmark, options: [.withSecurityScope], bookmarkDataIsStale: &stale) else {
        log.error("watch folder bookmark lost: \(r.path, privacy: .private)"); continue
      }
      _ = url.startAccessingSecurityScopedResource()
      folders[r.id] = url
    }
    guard !folders.isEmpty else { return }
    let w = FolderWatcher { [weak self] paths, flags in
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(paths, flags) } }
    }
    w.start(Array(Set(folders.values)))
    watcher = w
    log.notice("watching \(self.folders.count, privacy: .public) folder(s)")
  }

  private func handle(_ paths: [String], _ flags: [UInt32]) {
    for r in rules where r.enabled {
      guard let folder = folders[r.id] else { continue }
      let found = WatchFilter.candidates(paths: paths, flags: flags, folder: folder.resolvingSymlinksInPath(), preset: r.preset,
                                         produced: produced, isScreenshot: WatchFilter.isScreenshot)
      for url in found { settle(url, folder: folder, rule: r, tries: 0) }
    }
  }

  /// Waits until the file stops growing (WatchSettle), then converts it beside itself.
  private func settle(_ url: URL, folder: URL, rule: WatchRule, tries: Int, lastSize: Int? = nil) {
    let size = WatchSettle.size(url)
    switch WatchSettle.step(size: size, lastSize: lastSize, tries: tries) {
    case .giveUp: return
    case .wait:
      DispatchQueue.main.asyncAfter(deadline: .now() + WatchSettle.interval) { [weak self] in
        self?.settle(url, folder: folder, rule: rule, tries: tries + 1, lastSize: size)
      }
      return
    case .ready: break
    }
    produced.insert(url.path)
    let options = app?.prefs.options ?? .init()
    Task {
      do {
        let r = try await ConvertJob.run([url], to: rule.preset.output, options: options, grants: [folder], fallback: folder)
        r.outputs.forEach { self.produced.insert($0.resolvingSymlinksInPath().path) }
        self.app?.watched(r)
      } catch {
        self.log.error("watch convert failed: \(String(describing: error), privacy: .public)")
      }
    }
  }

  #if DEBUG
  /// Snapshots: two sample rules, never saved.
  func sampleForSnapshots() {
    rules = [WatchRule(bookmark: Data(), path: "/Users/me/Desktop", preset: .screenshotsToJPG),
             WatchRule(bookmark: Data(), path: "/Users/me/Downloads", preset: .heicToJPG)]
    rules[1].enabled = false
  }
  #endif

  /// Energy check only (`--args -energyWatch YES`): watch a folder in our own container, no grant needed.
  func watchContainerForEnergyCheck() {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("WatchTest", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let w = FolderWatcher { _, _ in }
    w.start([dir]) // not saved: the energy check leaves no rule behind
    watcher = w
    log.notice("energy check: watching \(dir.path, privacy: .public)")
  }
}
