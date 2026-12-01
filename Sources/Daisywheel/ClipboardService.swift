import AppKit
import Carbon.HIToolbox
import DaisywheelCore
import UniformTypeIdentifiers

/// "Paste as PNG / JPG / PDF / text". The clipboard is read only when the person picks one of these
/// (menu bar or the hotkey menu); its *types* (never its contents) decide which choices are offered. The global hotkey
/// uses Carbon's RegisterEventHotKey: no Accessibility or Input Monitoring permission, and no key is ever watched.
@MainActor final class ClipboardService {
  weak var app: AppDelegate?
  private var hotKey: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var previous: NSRunningApplication?
  nonisolated(unsafe) static weak var shared: ClipboardService? // the Carbon callback can't capture

  /// What's registered now (nil: none). `apply` is called on every settings change, so it only re-registers on a change.
  private(set) var current: KeyCombo?
  private(set) var failed = false

  init() { Self.shared = self }

  /// Registers the Paste As shortcut; false if macOS refused it (another app holds the same keys).
  @discardableResult func apply(_ combo: KeyCombo?) -> Bool {
    guard combo != current else { return !failed }
    suspend()
    current = combo
    failed = false
    guard let combo else { return true }
    if handler == nil {
      var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { ClipboardService.shared?.showMenu() } }
        return noErr
      }, 1, &spec, nil, &handler)
    }
    let status = RegisterEventHotKey(UInt32(combo.keyCode), combo.modifiers, EventHotKeyID(signature: OSType(0x4457_5056), id: 1),
                                     GetApplicationEventTarget(), 0, &hotKey)
    failed = status != noErr
    if failed { hotKey = nil }
    return !failed
  }

  /// No hotkey while the recorder listens (so the current keys can be pressed again); `apply` brings it back.
  func suspend() {
    if let h = hotKey { UnregisterEventHotKey(h); hotKey = nil }
    current = nil
  }

  static var saved: KeyCombo? { KeyCombo.load(UserDefaults.standard.string(forKey: "clipboardHotkey")) }

  /// What is there, from the types alone (no paste prompt). Copied files count as their own kind.
  var content: ClipboardConvert.Content {
    let types = (NSPasteboard.general.types ?? []).map(\.rawValue)
    // Copied files: Finder adds their icons as a picture. Offer the wheel for the files instead.
    if types.contains(UTType.fileURL.identifier) { return .nothing }
    return ClipboardConvert.content(types: types)
  }

  /// The hotkey's menu, at the pointer: the choices for what is on the clipboard.
  func showMenu() {
    previous = NSWorkspace.shared.frontmostApplication
    let menu = NSMenu()
    fill(menu)
    NSApp.activate()
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    // Give the keyboard back to the app the person was in, so ⌘V pastes there.
    if let p = previous, p != NSRunningApplication.current { p.activate() }
  }

  /// Menu items for the menu bar's "Paste as" submenu and the hotkey menu.
  func fill(_ menu: NSMenu) {
    menu.removeAllItems()
    let c = content
    let targets = ClipboardConvert.targets(for: c)
    let header = NSMenuItem(title: targets.isEmpty ? "Copy a picture, PDF or text first" : "Turn the clipboard into:", action: nil, keyEquivalent: "")
    header.isEnabled = false
    menu.addItem(header)
    for t in ClipTarget.allCases {
      let item = NSMenuItem(title: t == .text ? "Text" + (c == .image ? " (read from the picture)" : "") : t.label, action: #selector(MenuAction.run), keyEquivalent: "")
      let action = MenuAction { [weak self] in self?.paste(as: t) }
      item.target = action; item.representedObject = action
      item.isEnabled = targets.contains(t)
      item.isHidden = !targets.contains(t)
      menu.addItem(item)
    }
    if copiedFiles {
      menu.addItem(.separator())
      let item = NSMenuItem(title: "Open the Wheel for the Copied Files…", action: #selector(MenuAction.run), keyEquivalent: "")
      let action = MenuAction { [weak self] in self?.wheelForCopiedFiles() }
      item.target = action; item.representedObject = action
      menu.addItem(item)
    }
  }

  /// Finder's ⌘C puts file URLs on the clipboard: a keyboard-only way to open the wheel on a selection.
  private var copiedFiles: Bool { NSPasteboard.general.types?.contains(.fileURL) == true }

  private func wheelForCopiedFiles() {
    guard readable() else { return }
    let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    guard !urls.isEmpty else { return denied() }
    app?.openWheel(for: urls, at: NSEvent.mouseLocation)
  }

  /// macOS 15.4+ may ask before an app reads what another app copied. "Always deny" can't be asked: say where to change it.
  private func readable() -> Bool {
    if NSPasteboard.general.accessBehavior == .alwaysDeny { denied(); return false }
    return true
  }

  private func denied() {
    app?.notify(Pill(phase: .failed, title: "Daisywheel can't read the clipboard",
                     lines: ["Allow it in System Settings › Privacy & Security › Paste from Other Apps, then try again."]), seconds: 8)
  }

  func paste(as target: ClipTarget) {
    guard readable() else { return }
    let pb = NSPasteboard.general
    guard let pbItem = pb.pasteboardItems?.first else { return denied() }
    // Read only the representation we need (one picture type, PDF, or the text types), best first.
    let types = pbItem.types.map(\.rawValue)
    var items: [ClipItem] = []
    let wanted: [UTType] = ClipboardConvert.imageTypes + [.pdf] + ClipboardConvert.textTypes
    for w in wanted {
      guard let t = types.first(where: { UTType($0)?.conforms(to: w) == true }), !items.contains(where: { $0.type == t }),
            let d = pbItem.data(forType: NSPasteboard.PasteboardType(t)) else { continue }
      items.append(ClipItem(type: t, data: d))
      if ClipboardConvert.imageTypes.contains(w) || w == .pdf { break } // one picture is enough
    }
    if items.isEmpty, !types.isEmpty, pbItem.data(forType: NSPasteboard.PasteboardType(types[0])) == nil { return denied() } // the prompt was declined
    let quality = app?.prefs.quality ?? 0.9
    let point = NSEvent.mouseLocation
    Task.detached(priority: .userInitiated) { [items] in
      let result = Result { try ClipboardConvert.convert(items, to: target, quality: quality) }
      await MainActor.run {
        switch result {
        case .success(let out):
          let general = NSPasteboard.general
          general.clearContents()
          general.setData(out.data, forType: NSPasteboard.PasteboardType(out.type))
          if target == .text { general.setString(String(decoding: out.data, as: UTF8.self), forType: .string) }
          let size = ByteCountFormatter.string(fromByteCount: Int64(out.data.count), countStyle: .file)
          self.app?.notify(Pill(phase: .done, title: target == .text ? "The clipboard is now text" : "The clipboard is now \(target.label)",
                                lines: ["Paste it with ⌘V" + (target == .text ? "" : " · \(size)")]), at: point, seconds: 3)
        case .failure(let e):
          self.app?.notify(Pill(phase: .failed, title: "Couldn't convert the clipboard", lines: [e.localizedDescription]), at: point, seconds: 6)
        }
      }
    }
  }

  /// ⌥ on a drop: the results go to the clipboard (the file plus its data, so chat apps paste a picture).
  /// The copies live in our own container until the next clipboard result replaces them.
  static var folder: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Clipboard", isDirectory: true)
  }

  static func freshFolder() -> URL {
    let f = folder
    try? FileManager.default.removeItem(at: f)
    try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
    return f
  }

  static func put(_ files: [URL]) {
    let pb = NSPasteboard.general
    pb.clearContents()
    let items = files.map { url -> NSPasteboardItem in
      let item = NSPasteboardItem()
      item.setString(url.absoluteString, forType: .fileURL)
      if let t = UTType(filenameExtension: url.pathExtension), let d = try? Data(contentsOf: url), d.count < 200_000_000,
         t.conforms(to: .image) || t.conforms(to: .pdf) || t.conforms(to: .plainText) {
        item.setData(d, forType: NSPasteboard.PasteboardType(t.identifier))
        if t.conforms(to: .plainText) { item.setString(String(decoding: d, as: UTF8.self), forType: .string) }
      }
      return item
    }
    pb.writeObjects(items)
  }
}
