import AppKit
import AVFoundation
import DaisywheelCore
import os
import ServiceManagement
import SwiftUI

/// Shared, observable state for Settings and onboarding.
@MainActor @Observable final class AppState {
  var caps = Capabilities(outputs: [.jpg, .png, .heic, .tiff, .pdf]) // replaced by the launch probe within ~0.2 s
  var folders: [URL] = []
  var lostGrants = 0
  var conflicts: [String] = []
  var loginStatus: SMAppService.Status = .notRegistered
  var loginError: String?
  let tour = TourModel()
  var pageRequest: SettingsPage?      // a page to open in Settings (menu bar › Discover…, Discover's Try it)
  var settingsVisible = false         // Discover's demos play only while Settings is on screen and frontmost
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
  let panel = WheelPanel()
  let monitor = DragMonitor()
  let grants = FolderGrants()
  let prefs = Preferences()
  let state = AppState()
  let shelf = ShelfController()
  let watch = WatchService()
  let clipboard = ClipboardService()
  private var services: ServicesProvider?
  private var status: NSStatusItem!
  private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
  private let grantLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
  var last: [JobResult] = []
  /// Undo for actions that change files in place (Move to…, Rename): puts them back. nil = trash `last`'s outputs.
  var lastUndo: (@MainActor () -> Pill)?
  private var lastPromised = false
  /// Where the next results go besides disk: the clipboard (⌥ on the drop) and/or the Shelf (converted from it).
  var toClipboard = false
  private var toShelf = false
  private var busy: (done: Int, total: Int)?
  private var batches: [UUID: Task<Void, Never>] = [:] // running drops: Stop cancels them all
  private var estimateTask: Task<Void, Never>?
  private var pillHide: DispatchWorkItem?
  var renamePanel: NSPanel?
  var editorPanel: NSPanel?
  private var settingsWindow: NSWindow?
  private var onboardingWindow: NSWindow?
  private var tourObservers: [NSObjectProtocol] = []
  private var settingsObservers: [NSObjectProtocol] = []
  private let log = Logger(subsystem: "app.daisywheel.Daisywheel", category: "app")

  func applicationDidFinishLaunching(_ note: Notification) {
    #if DEBUG || MEMPROBE
    if CommandLine.arguments.contains("--memoryProbe") { Task { await memoryProbe() }; return } // no menu bar icon, no monitors
    #endif
    #if DEBUG
    if CommandLine.arguments.contains("--shelfCheck") { Task { await shelfCheck() }; return }
    if CommandLine.arguments.contains("--batchCheck") { Task { await batchCheck() }; return }
    #endif
    NSApp.mainMenu = Self.mainMenu()
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    status.button?.image = MenuGlyph.image()
    status.button?.setAccessibilityLabel("Daisywheel")
    let menu = NSMenu()
    menu.delegate = self
    statusLine.isEnabled = false
    grantLine.isEnabled = false
    menu.addItem(statusLine)
    menu.addItem(grantLine)
    menu.addItem(.separator())
    menu.addItem(withTitle: "Stop Converting", action: #selector(stopAll), keyEquivalent: ".")
    menu.addItem(withTitle: "Undo Last Conversion", action: #selector(undoLast), keyEquivalent: "z")
    menu.addItem(.separator())
    menu.addItem(withTitle: "Show Shelf", action: #selector(toggleShelf), keyEquivalent: "")
    let paste = NSMenuItem(title: "Paste As", action: nil, keyEquivalent: "")
    paste.submenu = NSMenu(title: "Paste As")
    paste.submenu?.delegate = self
    menu.addItem(paste)
    menu.addItem(.separator())
    menu.addItem(withTitle: "Getting Started…", action: #selector(showOnboarding), keyEquivalent: "")
    menu.addItem(withTitle: "Discover…", action: #selector(showDiscover), keyEquivalent: "")
    menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
    menu.addItem(.separator())
    menu.addItem(withTitle: "Quit Daisywheel", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    status.menu = menu

    grants.load()
    syncFolders()
    if grants.lost > 0 { log.error("\(self.grants.lost, privacy: .public) folder permission(s) could not be restored") }
    Task.detached(priority: .utility) {
      let swept = Output.sweepStaging()
      let caps = Capabilities.probe()
      await MainActor.run {
        self.state.caps = caps
        self.log.notice("swept \(swept, privacy: .public) stale staging folder(s); formats: \(caps.outputs.map(\.rawValue).sorted().joined(separator: " "), privacy: .public)")
      }
    }

    panel.onDrop = { [weak self] item, pb in self?.drop(item, pb) }
    panel.onPick = { [weak self] item in self?.picked(item) }
    shelf.app = self
    shelf.load()
    watch.app = self
    watch.load()
    clipboard.app = self
    IntentHost.writable = { [weak self] in self?.writable ?? [] }
    IntentHost.options = { [weak self] in self?.prefs.options ?? .init() }
    services = ServicesProvider(app: self)
    NSApp.servicesProvider = services
    NSUpdateDynamicServices()
    monitor.onShake = { [weak self] in self?.shelf.show(near: NSEvent.mouseLocation) }
    // Energy check only (argument domain, never saved): the shelf open and a watch on, idle.
    // The shelf is placed far off screen so nothing appears on the display; it is open and laid out all the same.
    if UserDefaults.standard.bool(forKey: "energyShelf") { shelf.show(near: nil, remember: false); shelf.panel?.setFrameOrigin(NSPoint(x: -30_000, y: -30_000)) }
    if UserDefaults.standard.bool(forKey: "energyWatch") { watch.watchContainerForEnergyCheck() }
    monitor.onShow = { [weak self] in self?.openWheel() }
    monitor.onHide = { [weak self] grace in self?.estimateTask?.cancel(); self?.panel.hide(afterGrace: grace) }
    monitor.onFlip = { [weak self] step in self?.panel.flip(step) }
    monitor.isPointerAway = { [weak self] in self?.panel.isAway(NSEvent.mouseLocation) ?? false }
    applyPrefs()
    NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.applyPrefs() }
    }
    monitor.start()
    if !prefs.onboarded { showOnboarding() }
  }

  #if DEBUG
  /// Debug self-check (`swift run Daisywheel --shelfCheck`): a drag out of the Shelf offers only a copy of the file,
  /// and Convert All opens the wheel for the shelf's files and saves the result beside them (and on the shelf).
  /// Everything happens off screen in a scratch folder that is deleted afterwards.
  private func shelfCheck() async {
    var ok = true
    func check(_ name: String, _ pass: Bool) { print((pass ? "PASS " : "FAIL ") + name); ok = ok && pass }
    let fm = FileManager.default
    let dir = Practice.folder.appendingPathComponent("ShelfCheck-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let png = dir.appendingPathComponent("shelf.png"), jpg = dir.appendingPathComponent("shelf.jpg")
    if let ctx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
      ctx.setFillColor(CGColor(red: 1, green: 0.7, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
      if let img = ctx.makeImage(), let dst = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
      }
    }
    // Only the wiring this needs (no menu bar icon, monitors or hotkey: the check runs beside the real app).
    state.caps = Capabilities.probe()
    panel.onPick = { [weak self] item in self?.picked(item) }
    shelf.app = self
    shelf.clear()
    shelf.add([png]); shelf.show(near: nil, remember: false); shelf.panel?.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
    check("the Shelf holds the file", shelf.model.items == [png])
    // Drag-out: a tile writes the file's URL and allows only Copy, so Finder copies it (as below) and the original stays.
    let pb = NSPasteboard(name: NSPasteboard.Name("app.daisywheel.shelfcheck")); pb.clearContents(); pb.writeObjects([png as NSURL])
    check("a drag out of the Shelf allows only Copy", TileMouseView.dragOperation == .copy)
    let dest = dir.appendingPathComponent("Dropped", isDirectory: true)
    try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
    for u in (pb.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? [] { try? fm.copyItem(at: u, to: dest.appendingPathComponent(u.lastPathComponent)) }
    check("drag-out makes a copy and leaves the original", fm.fileExists(atPath: png.path) && fm.fileExists(atPath: dest.appendingPathComponent("shelf.png").path))
    // Convert All: the click wheel for the shelf's files, then a petal.
    shelf.convert()
    panel.setFrameOrigin(NSPoint(x: -30_000, y: -30_000)) // same turn: never drawn on screen
    check("Convert All opens the click wheel", panel.model.mode == .wheel && panel.model.interactive && panel.model.fileCount == 1)
    panel.onPick(.convert(.jpg))
    for _ in 0..<100 where !(fm.fileExists(atPath: jpg.path) && shelf.model.items.contains(jpg)) { try? await Task.sleep(for: .milliseconds(100)) }
    check("Convert All saved shelf.jpg beside the original", fm.fileExists(atPath: jpg.path) && fm.fileExists(atPath: png.path))
    check("the result is on the Shelf too", shelf.model.items.contains(jpg))
    shelf.clear(); shelf.close(); panel.close(animated: false)
    try? fm.removeItem(at: dir)
    print(ok ? "SHELF CHECK PASS" : "SHELF CHECK FAIL")
    exit(ok ? 0 : 1)
  }

  /// Debug self-check (`MallocLargeCache=0 swift run Daisywheel --batchCheck`, as the app runs): 20 large photos through
  /// the real drop path (handle → run → JobGate), then a second batch stopped after its first file. The pill stays
  /// off screen; the photos are synthetic, in a scratch folder deleted afterwards.
  private func batchCheck() async {
    var ok = true
    func check(_ name: String, _ pass: Bool) { print((pass ? "PASS " : "FAIL ") + name); ok = ok && pass }
    func peakMB() -> Int64 {
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
      _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
      return Int64(info.ledger_phys_footprint_peak) >> 20
    }
    let fm = FileManager.default
    let dir = Practice.folder.appendingPathComponent("BatchCheck-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let w = 6000, h = 4000 // 24 MP with grain: a ~17 MB JPEG that "Under 5 MB" has to work on
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var seed: UInt64 = 42
    for i in stride(from: 0, to: w * h * 4, by: 4) {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      let n = Int(seed >> 59), x = (i / 4) % w, y = (i / 4) / w
      px[i] = UInt8(clamping: x * 255 / w + n * 6 - 45); px[i + 1] = UInt8(clamping: y * 255 / h + n * 6 - 45); px[i + 2] = UInt8(clamping: 120 + n * 6 - 45)
    }
    let first = dir.appendingPathComponent("photo 1.jpg")
    if let d = CGImageDestinationCreateWithURL(first as CFURL, "public.jpeg" as CFString, 1, nil) {
      CGImageDestinationAddImage(d, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary); CGImageDestinationFinalize(d)
    }
    let urls = [first] + (2...20).map { i in let u = dir.appendingPathComponent("photo \(i).jpg"); try? fm.copyItem(at: first, to: u); return u }
    state.caps = Capabilities.probe()
    grants.load()
    let before = peakMB()
    panel.setFrameOrigin(NSPoint(x: -30_000, y: -30_000)) // the pill opens where the panel is: never on screen
    let start = Date()
    serviceRun(.tool(.fit5), urls)
    while !batches.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
    let made = (try? fm.contentsOfDirectory(atPath: dir.path).filter { $0.contains("(compressed)") }.count) ?? 0
    print(String(format: "20 photos: %.1f s, app peak %lld MB (before %lld MB), budget %lld MB, %d at once", Date().timeIntervalSince(start),
                 peakMB(), before, JobGate.shared.budget >> 20, JobGate.shared.slots))
    check("20 photos compressed through the drop path (\(made) saved)", made == 20 && panel.model.pill.title == "Saved 20 files")
    check("app peak stayed under the memory budget", peakMB() < JobGate.shared.budget >> 20)
    serviceRun(.tool(.fit2), urls)
    check("the working pill offers Stop", panel.model.pill.canStop)
    while (busy?.done ?? 0) < 1 && !batches.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
    stopAll()
    while !batches.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
    check("Stop ends the batch early: \(panel.model.pill.title)", panel.model.pill.title.hasPrefix("Stopped:") && !panel.model.pill.canStop)
    let load = await JobGate.shared.load
    check("nothing left running or waiting", load.running == 0 && load.waiting == 0 && load.used == 0)
    check("no partial files", (try? fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }.isEmpty) ?? false)
    panel.close(animated: false)
    try? fm.removeItem(at: dir)
    print(ok ? "BATCH CHECK PASS" : "BATCH CHECK FAIL")
    exit(ok ? 0 : 1)
  }
  #endif

  #if DEBUG || MEMPROBE
  /// Debug only: opens every Settings page and every tour page in windows placed far off screen (nothing appears,
  /// no input), and prints the memory footprint and its peak after each. `swift run Daisywheel --memoryProbe`, or
  /// optimized: `swift build -c release -Xswiftc -DMEMPROBE --scratch-path .build/memprobe` (never shipped).
  private func memoryProbe() async {
    final class OffscreenWindow: NSWindow { override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r } }
    func report(_ label: String) {
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
      _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
      print(String(format: "%-28@ footprint %6.1f MB   peak %6.1f MB", label, Double(info.phys_footprint) / 1e6, Double(info.ledger_phys_footprint_peak) / 1e6))
    }
    func host<V: View>(_ v: V) -> NSWindow {
      let w = OffscreenWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
      w.contentViewController = NSHostingController(rootView: v)
      w.isReleasedWhenClosed = false
      w.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
      w.orderFrontRegardless()
      return w
    }
    try? await Task.sleep(for: .seconds(2))
    report("launch")
    // PROBE=settings:shelf,tour:shelf measures only those (one page per run isolates its own cost).
    let only = ProcessInfo.processInfo.environment["PROBE"].map { Set($0.split(separator: ",").map(String.init)) }
    func wanted(_ s: String) -> Bool { only == nil || only!.contains(s) }
    // One Settings window whose page changes, as in the app (the page view is replaced, the window stays).
    let nav = ProbeNav()
    state.settingsVisible = true // Discover's first card plays, as when Settings is frontmost
    var settings: NSWindow? = host(ProbePages(app: self, nav: nav))
    for p in SettingsPage.allCases where wanted("settings:\(p)") {
      nav.page = p
      try? await Task.sleep(for: .seconds(1.5))
      report("settings \(p)")
    }
    settings?.close(); settings = nil
    if wanted("shelf") {
      shelf.add([Bundle.main.bundleURL]); shelf.show(near: nil); shelf.panel?.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
      try? await Task.sleep(for: .seconds(1.5))
      report("shelf open")
      shelf.remove([Bundle.main.bundleURL]); shelf.close()
    }
    if only == ["editorfiles"] { await probeEditors(host: host, report: report, make: true); exit(0) }
    if wanted("editors") || only?.contains(where: { $0.hasPrefix("editor:") }) == true { await probeEditors(host: host, report: report, wanted: wanted, make: false) }
    state.tour.restart()
    var w: NSWindow? = host(OnboardingView(app: self, state: state, tour: state.tour))
    state.tour.visible = true
    for p in Tour.Page.allCases where wanted("tour:\(p)") {
      state.tour.go(p)
      try? await Task.sleep(for: .seconds(2))
      report("tour \(p)")
    }
    state.tour.visible = false
    w?.close()
    w = nil
    try? await Task.sleep(for: .seconds(10))
    report("all closed, 10 s later")
    exit(0)
  }

  /// Every editor kind on real files (a 12 MP photo, a 20-page PDF, a 10 s video, a 60 s song), each loaded and shown off screen.
  /// The files are made in a run of their own (`PROBE=editorfiles`), because making them costs far more memory than the editors.
  private func probeEditors(host: (EditorView) -> NSWindow, report: (String) -> Void, wanted: (String) -> Bool = { _ in true }, make: Bool) async {
    let dir = Practice.folder.appendingPathComponent("Probe", isDirectory: true)
    let photo = dir.appendingPathComponent("photo.jpg"), pdf = dir.appendingPathComponent("doc.pdf")
    let gif = dir.appendingPathComponent("clip.gif"), song = dir.appendingPathComponent("song.wav")
    if !make {
      guard FileManager.default.fileExists(atPath: song.path) else { print("first: PROBE=editorfiles … --memoryProbe"); return }
      let runs: [(ToolID, URL)] = [(.resize, photo), (.crop, photo), (.redact, photo), (.annotate, photo), (.organize, pdf),
                                   (.trim, dir.appendingPathComponent("clip.mp4")), (.snapshot, dir.appendingPathComponent("clip.mp4")), (.trim, song)]
      for (tool, url) in runs where wanted("editors") || wanted("editor:\(tool)") {
        let m = EditorModel(tool: tool, urls: [url], redactStyle: .black)
        var w: NSWindow? = host(EditorView(model: m) { _ in })
        try? await Task.sleep(for: .seconds(2))
        if tool == .redact { let r = ProcessInfo.processInfo.environment["REDACT"] ?? "faces,text"; m.findFaces = r.contains("faces"); m.findText = r.contains("text"); m.find(); try? await Task.sleep(for: .seconds(1.5)) }
        report("editor \(tool) \(url.pathExtension)")
        w?.close(); w = nil
      }
      return
    }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let ctx = CGContext(data: nil, width: 4032, height: 3024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.4, green: 0.7, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 4032, height: 3024))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0.3, alpha: 1)); ctx.fillEllipse(in: CGRect(x: 2600, y: 1800, width: 700, height: 700))
    ctx.textPosition = CGPoint(x: 300, y: 300)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Table 12 · Card 4242", attributes: [.font: NSFont.boldSystemFont(ofSize: 240)])), ctx)
    let img = ctx.makeImage()!
    if let d = CGImageDestinationCreateWithURL(photo as CFURL, "public.jpeg" as CFString, 1, nil) { CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d) }
    try? PDFEngine.imagesToPDF(Array(repeating: photo, count: 20), at: pdf)
    if let d = CGImageDestinationCreateWithURL(gif as CFURL, "com.compuserve.gif" as CFString, 100, nil) {
      let small = try! EditEngine.render(.resize(.size(640, 480)), img)
      for _ in 0..<100 { CGImageDestinationAddImage(d, small, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary) }
      CGImageDestinationFinalize(d)
    }
    _ = try? await ConvertJob.run([gif], to: .mp4, grants: [dir])
    if let f = try? AVAudioFile(forWriting: song, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16]),
       let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 44_100 * 60) {
      b.frameLength = b.frameCapacity
      for c in 0..<2 { for i in 0..<Int(b.frameLength) { b.floatChannelData![c][i] = 0.3 * sin(Float(i) * 0.03) * sin(Float(i) * 0.00002) } }
      try? f.write(from: b)
    }
    print("editor files made in \(dir.path)")
  }
  #endif

  /// Reopening the app (Finder, Spotlight, Dock) always opens Settings.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    showSettings()
    return false
  }

  private func applyPrefs() {
    monitor.trigger = prefs.trigger
    monitor.shakeOpensShelf = UserDefaults.standard.bool(forKey: "shakeShelf")
    if !ShortcutRecorder.recording { clipboard.apply(ClipboardService.saved) }
    panel.haptics = prefs.haptics
    // Hiding the icon never strands the user: opening the app again (Finder, Spotlight, Launchpad) opens Settings.
    status.isVisible = UserDefaults.standard.object(forKey: "showMenuBarIcon") as? Bool ?? true
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    if menu.title == "Paste As" { clipboard.fill(menu); return }
    menu.item(withTitle: shelf.isOpen ? "Show Shelf" : "Hide Shelf")?.title = shelf.isOpen ? "Hide Shelf" : "Show Shelf"
    statusLine.title = busy.map { "Converting \(min($0.done + 1, $0.total)) of \($0.total)…" }
      ?? "Drag a file, tap \(prefs.trigger.symbol), drop on a petal"
    grantLine.title = grants.folders.isEmpty
      ? (grants.lost > 0 ? "A folder permission expired: allow it again in Settings" : "Saving to Downloads (no folder allowed)")
      : "Saving next to files in: " + grants.folders.map(\.lastPathComponent).joined(separator: ", ")
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    item.action == #selector(undoLast) ? (!last.isEmpty || lastUndo != nil) : item.action == #selector(stopAll) ? !batches.isEmpty : true
  }

  // MARK: Wheel

  private func openWheel() {
    let d = DragMonitor.dragged()
    let kinds = d.kinds.isEmpty ? [MediaKind.other] : d.kinds
    // Only folders: the wheel follows what is inside (read only in an allowed folder; else it assumes photos).
    let folders = !d.urls.isEmpty && kinds.allSatisfy { $0 == .folder }
    let scan = folders && readable(d.urls[0]) ? FolderWalk.scan(d.urls[0]) : nil
    let pages = folders ? FolderWalk.pages(scan: scan, caps: state.caps, hidden: prefs.hiddenOutputs, order: prefs.order)
      : WheelPlanner.pages(kinds: kinds, own: d.own, caps: state.caps, hidden: prefs.hiddenOutputs,
                           usage: prefs.smartOrder ? prefs.usage : .init(), order: prefs.order,
                           compress: prefs.compressPreset, fit: prefs.fitTarget, recipes: prefs.recipes)
    if d.urls.contains(where: Practice.isSample) { state.tour.tour.wheelOpened() }
    // Before the drop we may only read files in allowed folders (or Downloads); elsewhere we don't even try.
    let sizes = d.urls.map { readable($0) ? (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } : nil }
    let bytes = !sizes.isEmpty && sizes.allSatisfy({ $0 != nil }) ? Int64(sizes.compactMap { $0 }.reduce(0, +)) : nil
    let opens = prefs.opens
    prefs.opens = opens + 1
    pillHide?.cancel()
    panel.show(at: NSEvent.mouseLocation, pages: pages, files: max(kinds.count, 1), name: d.urls.first?.lastPathComponent,
               kind: kinds[0], bytes: folders ? nil : bytes, hint: opens < 5, scan: d.urls.count == 1 ? scan : nil)
    if !folders { startEstimates(d, pages, total: bytes) }
  }

  /// Click / keyboard wheel for files we already have (Services, Finder Quick Action, Shelf, copied files).
  private var pickURLs: [URL] = []
  func openWheel(for urls: [URL], at point: NSPoint, fromShelf: Bool = false) {
    guard !urls.isEmpty else { return }
    let kinds = urls.map(MediaKind.init(url:))
    let folders = kinds.allSatisfy { $0 == .folder }
    let scan = folders ? FolderWalk.scan(urls[0]) : nil // we hold access to these: the folder can be read
    let pages = folders ? FolderWalk.pages(scan: scan, caps: state.caps, hidden: prefs.hiddenOutputs, order: prefs.order)
      : WheelPlanner.pages(kinds: kinds, own: urls.map(Catalog.ownFormat(of:)), caps: state.caps, hidden: prefs.hiddenOutputs,
                           usage: prefs.smartOrder ? prefs.usage : .init(), order: prefs.order,
                           compress: prefs.compressPreset, fit: prefs.fitTarget, recipes: prefs.recipes)
      .map { p in fromShelf && p.kind == .actions ? WheelPlanner.paged(.actions, p.items.filter { $0 != .action(.shelf) && $0 != .more } + p.overflow.filter { $0 != .back }, dimmed: []) : p }
    let bytes = urls.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +)
    pickURLs = urls
    toShelf = fromShelf
    toClipboard = false
    pillHide?.cancel()
    panel.show(at: point, pages: pages, files: urls.count, name: urls[0].lastPathComponent, kind: kinds[0],
               bytes: folders || bytes == 0 ? nil : Int64(bytes), hint: false, interactive: true, scan: urls.count == 1 ? scan : nil)
  }

  private func picked(_ item: WheelItem) {
    let urls = pickURLs
    pickURLs = []
    handle(item, urls, promised: false)
  }

  /// Services: the job runs straight away (no wheel).
  func serviceRun(_ item: WheelItem, _ urls: [URL]) {
    toClipboard = false; toShelf = false
    handle(item, urls, promised: false)
  }

  /// A short pill outside a drop: at `point` (the pointer), or under the menu bar icon.
  func notify(_ pill: Pill, at point: NSPoint? = nil, seconds: Double) {
    guard panel.model.mode != .wheel else { return } // never over a wheel in use
    var at = point
    if at == nil, let button = status.button, let win = button.window {
      let r = win.convertToScreen(button.convert(button.bounds, to: nil))
      at = NSPoint(x: r.midX, y: r.minY - 6)
    }
    if panel.model.mode == .pill { panel.close(animated: false) }
    panel.showPill(pill, at: at ?? NSEvent.mouseLocation)
    pillHide?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.dismissPill() }
    pillHide = work
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
  }

  /// Live size estimate for the first image, scaled by bytes to the whole batch (`total`). Only readable in a granted
  /// folder or Downloads; skipped on Low Power. Cancelled when the wheel closes. A batch of mixed types (or with
  /// files we can't size) gets no estimate: the first file says nothing about the rest.
  private func startEstimates(_ d: DragMonitor.Dragged, _ pages: [WheelPage], total: Int64?) {
    estimateTask?.cancel()
    guard let url = d.urls.first, MediaKind(url: url) == .image || MediaKind(url: url) == .gif, readable(url),
          let total, d.urls.count == d.kinds.count, Set(d.urls.map { $0.pathExtension.lowercased() }).count == 1,
          !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
    let items = pages.flatMap { $0.items + $0.overflow }
    let outputs: [OutputID] = pages.first?.kind == .convert ? items.compactMap { if case .convert(let o) = $0, o.imageType != nil { o } else { nil } } : []
    let tools = items.compactMap { if case .tool(let t) = $0, ToolID.presets.contains(t) { t } else { nil } }
    let quality = prefs.quality, anyFormat = prefs.compressAnyFormat
    estimateTask = Task.detached(priority: .utility) { [weak self] in
      let first = Compress.bytes(url)
      let est = SizeEstimator.estimate(url, outputs: outputs, quality: quality).compactMapValues { SizeEstimator.batch($0, first: first, total: total) }
      let tool = Task.isCancelled ? [:] : SizeEstimator.compress(url, tools: tools, anyFormat: anyFormat)
        .compactMapValues { SizeEstimator.batch($0, first: first, total: total) }
      guard !Task.isCancelled, !(est.isEmpty && tool.isEmpty) else { return }
      await MainActor.run { self?.panel.model.estimates = est; self?.panel.model.toolEstimates = tool }
    }
  }

  func readable(_ url: URL) -> Bool {
    FolderGrants.covering(url.deletingLastPathComponent(), in: writable + [Output.downloads]) != nil
  }

  /// Allowed folders plus the tour's practice folder in our own container (always ours to write).
  var writable: [URL] { grants.folders + [Practice.folder] }

  // MARK: Drop

  /// ⌥ held at the drop sends the result to the clipboard (⌃ when ⌥ is the wheel's own key).
  private var clipboardModifier: NSEvent.ModifierFlags { prefs.trigger == .option ? .control : .option }

  private func drop(_ item: WheelItem, _ pb: NSPasteboard) {
    estimateTask?.cancel()
    toShelf = false
    toClipboard = NSEvent.modifierFlags.contains(clipboardModifier) && { if case .action = item { false } else { true } }()
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
      handle(item, urls, promised: false)
    } else if let receivers = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !receivers.isEmpty {
      // Mail, Safari, Photos: the file is written into our temp folder first, so the output goes to Downloads.
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      var received: [URL] = [], left = receivers.count
      panel.showPill(Pill(phase: .working(nil), title: "Receiving \(left == 1 ? "the file" : "\(left) files")…"))
      for r in receivers {
        r.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: .main) { [weak self] url, error in
          MainActor.assumeIsolated {
            left -= 1
            if error == nil { received.append(url) }
            guard left == 0, let self else { return }
            if received.isEmpty { self.finish([.failure(ConvertError.unreadable)], names: ["The dragged item"], promised: true) }
            else { self.handle(item, received, promised: true) }
          }
        }
      }
    }
  }

  private func handle(_ item: WheelItem, _ urls: [URL], promised: Bool) {
    if !urls.isEmpty, urls.allSatisfy({ MediaKind(url: $0) == .folder }), item.isFileJob {
      let g = writable, options = prefs.options, cores = ProcessInfo.processInfo.activeProcessorCount
      let into = toClipboard ? ClipboardService.freshFolder() : nil
      run(names: urls.map(\.lastPathComponent), hasVideo: false, promised: promised, verb: "Converting the folder",
          jobs: urls.map { root in { p in try await ConvertJob.folder(root, item: item, options: options, grants: into.map { [$0] } ?? g,
                                                                      fallback: into ?? Output.downloads, concurrency: max(1, min(4, cores / 2)), progress: p) } })
      return
    }
    let into = toClipboard && item.isFileJob ? ClipboardService.freshFolder() : nil
    switch item {
    case .action(.zip):
      let g = writable
      run(names: [urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items"], hasVideo: false, promised: promised, verb: "Zipping",
          jobs: [{ _ in try ConvertJob.zip(urls, grants: g) }])
    case .action(.unzip):
      let g = writable
      run(names: urls.map(\.lastPathComponent), hasVideo: false, promised: promised, verb: "Unzipping",
          jobs: urls.map { url in { _ in try ConvertJob.unzip(url, grants: g) } })
    case .action(let a): perform(a, urls)
    case .tool(.copyText): copyText(urls)
    case .tool(let t) where t.opensEditor: openEditor(t, urls, promised: promised)
    case .tool(let t) where Edit.instant(t) != nil: saveEdits(t, urls, edit: nil, promised: promised)
    case .recipe(let r):
      let g = writable, options = prefs.options
      run(names: urls.map(\.lastPathComponent), hasVideo: urls.contains { MediaKind(url: $0) == .video }, promised: promised, verb: r.name,
          jobs: urls.map { u in { p in try await ConvertJob.run([u], recipe: r, options: options, grants: g, into: into, progress: p) } })
    case .tool(let t):
      let g = writable, options = prefs.options
      let groups = t == .merge ? [urls] : urls.map { [$0] }
      run(names: groups.map { $0.count == 1 ? $0[0].lastPathComponent : "\($0.count) files" },
          hasVideo: urls.contains { MediaKind(url: $0) == .video }, promised: promised, verb: t.isCompress ? "Compressing" : "Working on",
          jobs: groups.map { group in { p in try await ConvertJob.run(group, tool: t, options: options, grants: g, into: into, progress: p) } })
    case .convert(let o):
      var usage = prefs.usage
      let kinds = urls.map(MediaKind.init(url:))
      for k in Set(kinds) { usage.record(k, o) }
      prefs.usage = usage
      let g = writable, options = prefs.options
      let groups = o == .pdf && kinds.allSatisfy({ $0 == .image || $0 == .gif }) ? [urls] : urls.map { [$0] }
      run(names: groups.map { $0.count == 1 ? $0[0].lastPathComponent : "\($0.count) images" },
          hasVideo: kinds.contains(.video) || (kinds.contains(.gif) && [.mp4, .mov].contains(o)), promised: promised,
          jobs: groups.map { group in { p in try await ConvertJob.run(group, to: o, options: options, grants: g, into: into, progress: p) } })
    case .more, .back: break
    }
  }

  typealias Job = @Sendable (_ progress: @escaping @Sendable (Double) -> Void) async throws -> JobResult

  /// Batch with per-file progress; one failure never stops the rest.
  func run(names: [String], hasVideo: Bool, promised: Bool, verb: String = "Converting", jobs: [Job]) {
    let n = jobs.count
    panel.showPill(Pill(phase: .working(nil), title: n == 1 ? "\(verb) \(names[0])…" : "\(verb) \(n) files…", canStop: true))
    busy = (0, n)
    let limit = Batch.limit(hasVideo: hasVideo, cores: ProcessInfo.processInfo.activeProcessorCount,
                            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                            thermalSerious: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)
    let meter = Meter(n: n) { [weak self] overall, done in
      guard let self else { return }
      self.busy = (done, n)
      LiveProgress.update(done: done, total: n, fraction: overall)
      self.panel.updatePill(Pill(phase: .working(overall),
                                 title: n == 1 ? "\(verb) \(names[0])…" : "\(verb) \(min(done + 1, n)) of \(n)…",
                                 lines: n == 1 ? [] : [names[min(done, n - 1)]], canStop: true))
    }
    LiveProgress.begin(title: n == 1 ? names[0] : "\(n) files", total: n)
    let id = UUID()
    batches[id] = Task {
      let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Converting files")
      // Off the main actor; every job also waits for room in JobGate (one memory budget for the whole app).
      let results = await Batch.run(count: n, limit: limit, job: { i, p in try await jobs[i](p) }, events: { e in
        Task { @MainActor in
          meter.handle(e)
        }
      })
      ProcessInfo.processInfo.endActivity(activity) // App Nap and idle again as soon as the job ends
      meter.closed = true // a late progress hop must never repaint the finished pill as "working"
      self.batches[id] = nil
      self.finish(results, names: names, promised: promised)
    }
  }

  /// Stop (pill or menu bar): files not started yet are skipped, a running "fit under" search ends at its next attempt.
  @objc func stopAll() { batches.values.forEach { $0.cancel() } }

  /// Quitting mid-batch: stop the batch and let the running jobs unwind (up to 3 s) so they remove their staging
  /// folders. Without this a quit while saving to another disk left "(A Document Being Saved By Daisywheel)" at its root.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !batches.isEmpty else { return .terminateNow }
    stopAll()
    Task {
      let start = Date()
      while !batches.isEmpty, Date().timeIntervalSince(start) < 3 { try? await Task.sleep(for: .milliseconds(50)) }
      NSApp.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  private func finish(_ results: [Result<JobResult, Error>], names: [String], promised: Bool) {
    busy = nil
    LiveProgress.end(ok: results.allSatisfy { (try? $0.get()) != nil })
    let ok = results.compactMap { try? $0.get() }
    lastUndo = nil
    if toClipboard {
      toClipboard = false
      let files = ok.flatMap(\.outputs)
      if !files.isEmpty { ClipboardService.put(files) }
      let failures = results.compactMap { if case .failure(let e) = $0, !(e is CancellationError) { e.localizedDescription } else { nil } }
      last = []
      present(files.isEmpty ? Pill(phase: .failed, title: "Nothing was copied", lines: failures.isEmpty ? ok.flatMap(\.changes) : failures)
              : Pill(phase: failures.isEmpty ? .done : .partial, title: files.count == 1 ? "Copied \(files[0].lastPathComponent)" : "Copied \(files.count) files",
                     lines: ["On the clipboard: paste it anywhere with ⌘V"] + failures.prefix(2)), for: 5)
      if !files.isEmpty { flashDone() }
      return
    }
    if toShelf { shelf.add(ok.flatMap(\.outputs)); toShelf = false }
    var failures: [String] = []
    let stopped = results.filter { if case .failure(let e) = $0 { e is CancellationError } else { false } }.count
    for (name, r) in zip(names, results) {
      if case .failure(let e) = r, !(e is CancellationError) {
        log.error("failed \(name, privacy: .private): \(String(describing: e), privacy: .public)")
        failures.append(results.count == 1 ? e.localizedDescription : "\(name): \(e.localizedDescription)")
      }
    }
    if let r = ok.first(where: { $0.sources.contains(where: Practice.isSample) }), let out = r.outputs.first {
      state.tour.tour.converted(out.lastPathComponent)
    }
    for r in ok { log.notice("saved → \(r.outputs.map(\.path).joined(separator: ", "), privacy: .private) beside=\(r.beside, privacy: .public)") }
    last = ok
    lastPromised = promised
    var pill = Pill()
    let outputs = ok.flatMap(\.outputs)
    let away = ok.contains { !$0.beside && !$0.outputs.isEmpty }
    if stopped > 0 {
      pill.phase = .partial
      pill.title = "Stopped: \(ok.count) of \(results.count) done"
      pill.lines = ["The rest were left as they were"] + failures
    } else if failures.isEmpty {
      pill.phase = .done
      // Compress that couldn't save anything keeps the original and says so; it isn't a failure.
      pill.title = outputs.isEmpty ? "Already small: nothing to save"
        : outputs.count == 1 ? "Saved \(outputs[0].lastPathComponent)" : "Saved \(outputs.count) files"
      pill.lines = Compress.summary(ok)
      if away { pill.lines.insert(promised ? "Saved to Downloads" : "Saved to Downloads · this folder isn't allowed yet", at: 0) }
      // A gentle tip only where it fits (the pill shows three lines) and never during the tour's practice.
      if pill.lines.count < 3, !ok.contains(where: { $0.sources.contains(where: Practice.isSample) }), let tip = Tips.take() { pill.lines.append(tip) }
    } else if ok.isEmpty {
      pill.phase = .failed
      pill.title = results.count == 1 ? "Couldn't convert \(names[0])" : "None of the \(results.count) files were converted"
      pill.lines = failures
    } else {
      pill.phase = .partial
      pill.title = "\(ok.count) of \(results.count) saved"
      pill.lines = failures
    }
    pill.canUndo = !outputs.isEmpty
    pill.canShow = !outputs.isEmpty
    pill.allowHere = away && !promised
    pill.canShare = failures.isEmpty && outputs.count == 1 && !outputs[0].hasDirectoryPath && !pill.allowHere
    present(pill, for: pill.phase == .done ? (pill.allowHere ? 10 : 6) : 12)
    if !outputs.isEmpty { flashDone() }
    if prefs.sound { NSSound(named: failures.isEmpty ? "Glass" : "Basso")?.play() }
  }

  func present(_ pill: Pill, for seconds: Double) {
    if panel.model.mode == .pill { panel.updatePill(pill) } else if panel.model.mode == .hidden { panel.showPill(pill) }
    pillHide?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.dismissPill() }
    pillHide = work
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
  }

  func dismissPill() {
    pillHide?.cancel()
    if panel.model.mode == .pill { panel.close(animated: true) }
  }

  // MARK: Actions wheel (sandbox-safe basics)

  private func perform(_ a: ActionID, _ urls: [URL]) {
    switch a {
    case .zip, .unzip: break // file jobs, handled in handle(_:_:promised:)
    case .copyPath:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
      present(Pill(phase: .done, title: urls.count == 1 ? "Path copied" : "\(urls.count) paths copied"), for: 2)
    case .copy:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.writeObjects(urls as [NSURL])
      present(Pill(phase: .done, title: "Copied", lines: ["Paste in Finder to make a copy"]), for: 2.5)
    case .reveal:
      panel.close(animated: false)
      NSWorkspace.shared.activateFileViewerSelecting(urls)
    case .airDrop:
      panel.close(animated: false)
      guard let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: urls) else {
        present(Pill(phase: .failed, title: "AirDrop isn't available", lines: ["Turn on Wi-Fi and Bluetooth, then try again."]), for: 6)
        return
      }
      NSApp.activate()
      s.perform(withItems: urls)
    case .shelf:
      let at = NSPoint(x: panel.center.x, y: panel.center.y)
      panel.close(animated: true)
      shelf.add(urls, show: at)
    case .moveTo, .copyTo, .rename, .terminal: performMore(a, urls)
    }
  }

  // MARK: Pill buttons + menu

  @objc func undoLast() {
    if let undo = lastUndo { lastUndo = nil; last = []; present(undo(), for: 3); return }
    var failed = 0
    for url in last.flatMap(\.outputs) {
      do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch { failed += 1 }
    }
    let n = last.flatMap(\.outputs).count
    last = []
    present(failed == 0 ? Pill(phase: .done, title: n == 1 ? "Moved to Trash" : "\(n) files moved to Trash")
                        : Pill(phase: .partial, title: "\(failed) file(s) couldn't be moved to the Trash"), for: 2.5)
  }

  /// The pill's Share…: the system share menu (AirDrop, Mail, Messages…) for the one new file. The pill stays while it's open.
  func shareLast() {
    guard let url = last.flatMap(\.outputs).first, let (rect, view) = panel.shareAnchor else { return }
    pillHide?.cancel()
    let picker = NSSharingServicePicker(items: [url])
    picker.delegate = self
    NSApp.activate()
    picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
  }

  func showLast() {
    let urls = last.flatMap(\.outputs)
    dismissPill()
    if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
  }

  /// "Allow saving here…": grant the source folder, then move the results beside their originals.
  func allowHere() {
    guard let folder = last.first(where: { !$0.beside })?.sources.first?.deletingLastPathComponent() else { return }
    dismissPill()
    guard grantFolder(suggested: folder) else { return }
    var moved = 0
    last = last.map { r in
      guard !r.beside, let src = r.sources.first?.deletingLastPathComponent(), FolderGrants.covering(src, in: grants.folders) != nil else { return r }
      var r = r
      r.outputs = r.outputs.map { out in
        let isDir = out.hasDirectoryPath || (try? out.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let base = isDir ? out.lastPathComponent : out.deletingPathExtension().lastPathComponent
        guard let new = try? Output.publish(out, into: src, base: base, ext: isDir ? "" : out.pathExtension) else { return out }
        moved += 1
        return new
      }
      r.beside = true
      return r
    }
    if moved > 0 { present(Pill(phase: .done, title: "Moved next to the original", lines: ["Future results here are saved beside the originals"], canUndo: true, canShow: true), for: 5) }
  }

  // MARK: Folders

  @discardableResult func grantFolder(suggested: URL? = nil) -> Bool {
    let open = NSOpenPanel()
    open.directoryURL = suggested ?? Output.realHome
    open.canChooseDirectories = true
    open.canChooseFiles = false
    open.allowsMultipleSelection = false
    open.prompt = "Allow"
    open.message = "Choose your Home folder (recommended: it covers Desktop, Documents and Downloads) or a smaller folder. Daisywheel saves converted files next to the originals there."
    panel.close(animated: false) // otherwise the wheel floats above dialogs
    NSApp.activate()
    guard open.runModal() == .OK, let url = open.url else { return false }
    do { try grants.add(url) } catch { log.error("grant failed: \(String(describing: error), privacy: .public)"); return false }
    syncFolders()
    return true
  }

  func removeGrant(at i: Int) { grants.remove(at: i); syncFolders() }
  func clearGrants() { grants.removeAll(); syncFolders() }
  private func syncFolders() { state.folders = grants.folders; state.lostGrants = grants.lost }

  // MARK: Windows

  @objc func showSettings() { openSettings(page: nil) }
  @objc func showDiscover() { openSettings(page: .discover) }

  func openSettings(page: SettingsPage?) {
    refreshShellState()
    state.pageRequest = page
    if settingsWindow == nil {
      let w = Self.window(title: "Daisywheel Settings", view: SettingsView(app: self, state: state, prefs: prefs))
      releaseOnClose(w) { $0.settingsWindow = nil }
      settingsWindow = w
      // Discover's demos play only while this window is on screen, uncovered, not minimised and frontmost (as the tour).
      for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
                   NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
        settingsObservers.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { [weak self, weak w] n in
          let closing = n.name == NSWindow.willCloseNotification
          MainActor.assumeIsolated {
            self?.state.settingsVisible = !closing && (w?.occlusionState.contains(.visible) ?? false)
              && !(w?.isMiniaturized ?? true) && (w?.isKeyWindow ?? false)
            if closing { self?.settingsObservers.forEach(NotificationCenter.default.removeObserver); self?.settingsObservers = [] }
          }
        })
      }
    }
    present(settingsWindow!)
  }

  @objc func showOnboarding() {
    refreshShellState()
    state.tour.restart()
    if onboardingWindow == nil {
      let w = Self.window(title: "Welcome to Daisywheel", view: OnboardingView(app: self, state: state, tour: state.tour))
      w.styleMask.insert(.fullSizeContentView)
      w.titlebarAppearsTransparent = true
      w.titleVisibility = .hidden
      w.isMovableByWindowBackground = true
      // Tour demos animate only while this window is on screen and not covered.
      // Demos loop only while this window is on screen, uncovered, not minimised and frontmost (key).
      for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
                   NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
        tourObservers.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { [weak self, weak w] n in
          let closing = n.name == NSWindow.willCloseNotification
          MainActor.assumeIsolated {
            self?.state.tour.visible = !closing && (w?.occlusionState.contains(.visible) ?? false)
              && !(w?.isMiniaturized ?? true) && (w?.isKeyWindow ?? false)
          }
        })
      }
      releaseOnClose(w) { app in
        app.onboardingWindow = nil
        app.tourObservers.forEach(NotificationCenter.default.removeObserver)
        app.tourObservers = []
      }
      onboardingWindow = w
    }
    present(onboardingWindow!)
    state.tour.visible = true
  }

  /// Closed windows are let go, so their views and graphics memory are freed (they are rebuilt on the next open).
  private func releaseOnClose(_ w: NSWindow, _ drop: @escaping @MainActor (AppDelegate) -> Void) {
    final class Token: @unchecked Sendable { var value: NSObjectProtocol? } // set once, read on the main queue
    let token = Token()
    token.value = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
      if let t = token.value { NotificationCenter.default.removeObserver(t) }
      // After the close finishes: AppKit still uses the window during willClose.
      DispatchQueue.main.async { MainActor.assumeIsolated { if let self { drop(self) } } }
    }
  }

  /// "Start Using Daisywheel": the tour closes and the app shows where it lives, under its menu bar icon.
  func closeOnboarding() {
    prefs.onboarded = true
    onboardingWindow?.close()
    guard let button = status.button, let win = button.window else { return }
    let r = win.convertToScreen(button.convert(button.bounds, to: nil))
    panel.showPill(Pill(phase: .done, title: "Daisywheel is ready",
                        lines: ["Drag any file and tap \(prefs.trigger.symbol). Settings and Undo live in this menu."]),
                   at: NSPoint(x: r.midX, y: r.minY - 6))
    pillHide?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.dismissPill() }
    pillHide = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
  }

  func beginPracticeDrag() { monitor.beginOwnDrag() }

  func refreshShellState() {
    state.loginStatus = SMAppService.mainApp.status
    state.conflicts = TriggerConflicts.warnings(running: NSWorkspace.shared.runningApplications.compactMap(\.localizedName), trigger: prefs.trigger)
  }

  /// Launch at login (SMAppService, off by default: App Review 2.4.5(iii)).
  func setLaunchAtLogin(_ on: Bool) {
    state.loginError = nil
    do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
    catch { state.loginError = "macOS couldn't change this. Try again in System Settings › General › Login Items." }
    state.loginStatus = SMAppService.mainApp.status
  }

  func present(_ w: NSWindow) {
    panel.close(animated: false)
    NSApp.activate()
    if !w.isVisible { place(w) }
    w.makeKeyAndOrderFront(nil)
  }

  /// Size the window to its SwiftUI content BEFORE centring. NSHostingController sizes lazily, so centring first
  /// placed the top-left of a small default frame at the centre and the window then grew down and right
  /// ("opens too far top-right, sometimes centred"). Centred on the screen with the pointer.
  private func place(_ w: NSWindow) {
    if let v = w.contentViewController?.view {
      v.layoutSubtreeIfNeeded()
      let fit = v.fittingSize
      if fit.width > 50, fit.height > 50 { w.setContentSize(fit) }
    }
    let mouse = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? w.screen ?? NSScreen.main else { w.center(); return }
    w.setFrameOrigin(WindowPlacement.centred(size: w.frame.size, in: screen.visibleFrame))
  }

  private static func window<V: View>(title: String, view: V) -> NSWindow {
    let w = NSWindow(contentViewController: NSHostingController(rootView: view))
    w.title = title
    w.styleMask = [.titled, .closable]
    w.isReleasedWhenClosed = false
    return w
  }

  /// Settings ⌘, Close ⌘W and Quit ⌘Q work whenever one of our windows is key.
  private static func mainMenu() -> NSMenu {
    let main = NSMenu()
    let appItem = NSMenuItem(), app = NSMenu()
    app.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
    app.addItem(.separator())
    app.addItem(withTitle: "Quit Daisywheel", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = app
    let winItem = NSMenuItem(), win = NSMenu(title: "Window")
    win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    winItem.submenu = win
    main.addItem(appItem); main.addItem(winItem)
    return main
  }

  func flashDone() {
    status?.button?.image = MenuGlyph.image(done: true) // no status item in --shelfCheck
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.status?.button?.image = MenuGlyph.image() }
  }
}

#if DEBUG || MEMPROBE
@MainActor @Observable final class ProbeNav { var page = SettingsPage.general }
struct ProbePages: View {
  let app: AppDelegate
  let nav: ProbeNav
  var body: some View { SettingsView(app: app, state: app.state, prefs: app.prefs, page: nav.page).id(nav.page) }
}
#endif

/// Per-file progress for the pill, redrawn at most 10 times a second.
@MainActor final class Meter {
  private var fractions: [Double]
  private var done = 0
  private var lastDraw = Date.distantPast
  private let draw: (Double, Int) -> Void
  var closed = false
  init(n: Int, draw: @escaping (Double, Int) -> Void) { fractions = Array(repeating: 0, count: n); self.draw = draw }

  func handle(_ e: Batch.Event) {
    guard !closed else { return }
    switch e {
    case .started: return
    case .progress(let i, let f): fractions[i] = f
    case .finished(let i), .failed(let i, _): fractions[i] = 1; done += 1; lastDraw = .distantPast
    }
    guard Date().timeIntervalSince(lastDraw) >= 0.1 else { return }
    lastDraw = Date()
    draw(fractions.reduce(0, +) / Double(fractions.count), done)
  }
}

#if DEBUG
// Offscreen renders of every screen for design review: `swift run Daisywheel --snapshots docs/screens`.
if let i = CommandLine.arguments.firstIndex(of: "--snapshots"), i + 1 < CommandLine.arguments.count {
  NSApplication.shared.setActivationPolicy(.prohibited)
  MainActor.assumeIsolated { Snapshot.run(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) }
  exit(0)
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

extension AppDelegate: @preconcurrency NSSharingServicePickerDelegate {
  func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
    if service == nil { present(panel.model.pill, for: 3) } else { dismissPill() } // chosen: the service takes over
  }
}
