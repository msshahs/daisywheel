import AppKit
import DaisywheelCore
import ServiceManagement

extension WheelItem {
  /// Convert and Tools petals make files; actions don't.
  var isFileJob: Bool { if case .convert = self { true } else if case .tool = self { true } else { false } }
}

extension AppDelegate {
  // MARK: Actions › Move to…, Copy to…, Rename, Terminal

  func performMore(_ a: ActionID, _ urls: [URL]) {
    panel.close(animated: false)
    switch a {
    case .moveTo, .copyTo:
      let move = a == .moveTo
      if move, let stuck = urls.first(where: { !canWrite($0.deletingLastPathComponent()) }) {
        return present(cantChange(stuck, verb: "move files out of"), for: 8)
      }
      guard let dest = chooseFolder(prompt: move ? "Move Here" : "Copy Here",
                                    message: "Choose where to \(move ? "move" : "copy") \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items").")
      else { return }
      do {
        if move {
          let pairs = try FileActions.move(urls, into: dest)
          last = [JobResult(sources: urls, outputs: pairs.map(\.to), beside: true, changes: [])]
          lastUndo = {
            var back = 0
            for p in pairs where (try? FileManager.default.moveItem(at: p.to, to: p.from)) != nil { back += 1 }
            return back == pairs.count ? Pill(phase: .done, title: "Moved back", lines: ["Everything is where it was"])
              : Pill(phase: .partial, title: "\(back) of \(pairs.count) moved back", lines: ["A file with the same name is in the way."])
          }
          present(Pill(phase: .done, title: "Moved \(pairs.count == 1 ? pairs[0].to.lastPathComponent : "\(pairs.count) items")",
                       lines: ["To \(dest.lastPathComponent)"], canUndo: true, canShow: true), for: 6)
        } else {
          let copies = try FileActions.copy(urls, into: dest)
          last = [JobResult(sources: urls, outputs: copies, beside: true, changes: [])]
          lastUndo = nil
          present(Pill(phase: .done, title: "Copied \(copies.count == 1 ? copies[0].lastPathComponent : "\(copies.count) items")",
                       lines: ["To \(dest.lastPathComponent)"], canUndo: true, canShow: true), for: 6)
        }
      } catch {
        present(Pill(phase: .failed, title: move ? "Couldn't move" : "Couldn't copy", lines: [error.localizedDescription]), for: 8)
      }
    case .rename:
      if let stuck = urls.first(where: { !canWrite($0.deletingLastPathComponent()) }) { return present(cantChange(stuck, verb: "rename files in"), for: 8) }
      askRename(urls)
    case .terminal:
      // Sandbox-safe: Terminal is asked to open the folder (as Finder's "New Terminal at Folder" does); we run nothing.
      let folder = FileActions.terminalFolder(for: urls[0])
      let id = UserDefaults.standard.string(forKey: "terminalApp") ?? "com.apple.Terminal"
      guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
              ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
      NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
        guard let error else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated {
          self.present(Pill(phase: .failed, title: "Couldn't open Terminal here", lines: [error.localizedDescription]), for: 6)
        } }
      }
    default: break
    }
  }

  /// The rename card at the pill's spot. The last pattern with a token is remembered for next time.
  private func askRename(_ urls: [URL]) {
    renamePanel?.close()
    let last = UserDefaults.standard.string(forKey: "renameTemplate") ?? NameTemplate.standard
    let sheet = RenameSheet(count: urls.count, first: NameTemplate.values(for: urls[0], index: 1), last: last) { [weak self] text in
      self?.renamePanel?.close(); self?.renamePanel = nil
      guard let self, let text else { return }
      if NameTemplate.isPattern(text) { UserDefaults.standard.set(text, forKey: "renameTemplate") }
      self.rename(urls, template: text)
    }
    let p = RenamePanel(center: panel.center, sheet: sheet)
    renamePanel = p
    NSApp.activate()
    p.makeKeyAndOrderFront(nil)
  }

  func rename(_ urls: [URL], template: String) {
    var pairs: [(old: URL, new: URL)] = [], failed: [String] = []
    for (i, u) in urls.enumerated() {
      let base = NameTemplate.render(template, NameTemplate.values(for: u, index: i + 1))
      do { pairs.append((u, try FileActions.rename(u, to: base))) } catch { failed.append("\(u.lastPathComponent): \(error.localizedDescription)") }
    }
    last = [JobResult(sources: urls, outputs: pairs.map(\.new), beside: true, changes: [])]
    lastUndo = {
      for p in pairs { _ = try? FileActions.rename(p.new, to: p.old.deletingPathExtension().lastPathComponent) }
      return Pill(phase: .done, title: "Names put back")
    }
    let first = pairs.first.map { "\($0.old.lastPathComponent) → \($0.new.lastPathComponent)" }
    present(Pill(phase: failed.isEmpty ? .done : (pairs.isEmpty ? .failed : .partial),
                 title: pairs.count == 1 ? "Renamed" : "Renamed \(pairs.count) files", lines: [first].compactMap { $0 } + failed.prefix(2),
                 canUndo: !pairs.isEmpty, canShow: !pairs.isEmpty), for: 6)
  }

  /// Folders we may change: the allowed folders (and the tour's practice folder).
  func canWrite(_ folder: URL) -> Bool { FolderGrants.covering(folder, in: writable) != nil }

  private func cantChange(_ url: URL, verb: String) -> Pill {
    Pill(phase: .failed, title: "Daisywheel can't \(verb) \(url.deletingLastPathComponent().lastPathComponent) yet",
         lines: ["Allow the folder (or your Home folder) in Settings › Folders, then try again."])
  }

  private func chooseFolder(prompt: String, message: String) -> URL? {
    let open = NSOpenPanel()
    open.canChooseDirectories = true; open.canChooseFiles = false; open.allowsMultipleSelection = false; open.canCreateDirectories = true
    open.prompt = prompt; open.message = message
    open.directoryURL = Output.realHome
    NSApp.activate()
    return open.runModal() == .OK ? open.url : nil
  }

  @objc func toggleShelf() { shelf.toggle() }

  /// A watch folder converted a new file: Undo and Show work as after a drop; a small pill under the menu bar.
  func watched(_ r: JobResult) {
    guard !r.outputs.isEmpty else { return }
    last = [r]; lastUndo = nil
    flashDone()
    if panel.model.mode == .hidden {
      notify(Pill(phase: .done, title: "Saved \(r.outputs[0].lastPathComponent)", lines: ["Watch folder · \(r.outputs[0].deletingLastPathComponent().lastPathComponent)"],
                  canUndo: true, canShow: true), seconds: 4)
    }
  }

  // MARK: Finder Quick Action ("Open With" from the extension) and Services

  func application(_ application: NSApplication, open urls: [URL]) {
    let files = urls.filter(\.isFileURL)
    guard !files.isEmpty else { return }
    openWheel(for: files, at: NSEvent.mouseLocation)
  }

  /// A Service ran on files: the job runs at once, the pill shows at the pointer.
  func runService(_ item: WheelItem?, _ urls: [URL]) {
    guard !urls.isEmpty else { return }
    guard let item else { return openWheel(for: urls, at: NSEvent.mouseLocation) }
    panel.park(at: NSEvent.mouseLocation)
    serviceRun(item, urls)
  }

  // MARK: Uninstall (Settings › About)

  /// Removes what Daisywheel added to this Mac, then quits. The app itself is shown in Finder to drag to the Trash
  /// (a sandboxed app can't delete itself). macOS keeps the empty container folder; it is harmless.
  func uninstall(removeData: Bool) {
    try? SMAppService.mainApp.unregister()
    clipboard.apply(nil)
    watch.removeAll()
    shelf.clear(); shelf.close()
    clearGrants()
    if removeData {
      let fm = FileManager.default
      for dir in [fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0], fm.urls(for: .cachesDirectory, in: .userDomainMask)[0], fm.temporaryDirectory] {
        for item in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: item) }
      }
    }
    if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) } // last: nothing writes after it
    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    NSApp.terminate(nil)
  }
}

/// Finder › right-click › Services (and Quick Actions on recent macOS): a few top jobs plus "Open in Daisywheel",
/// which opens the wheel for the selection (keyboard: arrows, 1–8, Return). Declared under NSServices in Info.plist.
/// Files arrive with sandbox access on the service pasteboard.
@MainActor final class ServicesProvider: NSObject {
  weak var app: AppDelegate?
  init(app: AppDelegate) { self.app = app }

  private func urls(_ pb: NSPasteboard) -> [URL] {
    pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
  }
  private func run(_ pb: NSPasteboard, _ item: WheelItem?, _ error: AutoreleasingUnsafeMutablePointer<NSString?>) {
    let files = urls(pb)
    guard !files.isEmpty else { error.pointee = "Daisywheel needs files." as NSString; return }
    DispatchQueue.main.async { MainActor.assumeIsolated { self.app?.runService(item, files) } } // return to the caller first
  }

  @objc func openWheel(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) { run(pb, nil, error) }
  @objc func convertJPG(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) { run(pb, .convert(.jpg), error) }
  @objc func convertPDF(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) { run(pb, .convert(.pdf), error) }
  @objc func compress(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) { run(pb, .tool(.smaller), error) }
  @objc func fitFive(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) { run(pb, .tool(.fit5), error) }
  @objc func zip(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) { run(pb, .action(.zip), error) }
  @objc func addToShelf(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
    let files = urls(pb)
    guard !files.isEmpty else { error.pointee = "Daisywheel needs files." as NSString; return }
    DispatchQueue.main.async { MainActor.assumeIsolated { self.app?.shelf.add(files, show: NSEvent.mouseLocation) } }
  }
}

/// Job progress as an Apple Live Activity. ActivityKit's Activity API is macOS 27.3+, and
/// this machine's SDK (27.2) marks it unavailable on macOS, so this is the seam the batch runner already calls.
/// With a 27.3 SDK: an ActivityAttributes type, `Activity.request` in begin (the app is frontmost after a drop),
/// throttled `update`, `end` with a 15-minute dismissal, plus a small WidgetKit extension that draws it.
enum LiveProgress {
  @MainActor static func begin(title: String, total: Int) {}
  @MainActor static func update(done: Int, total: Int, fraction: Double) {}
  @MainActor static func end(ok: Bool) {}
}
