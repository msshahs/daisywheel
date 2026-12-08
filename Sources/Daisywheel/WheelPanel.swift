import AppKit
import os
import DaisywheelCore
import SwiftUI

/// The only animations we use; Reduce Motion swaps them all for a fade.
enum Motion {
  static let open = Animation.spring(duration: 0.38, bounce: 0.18)
  static let close = Animation.spring(duration: 0.28, bounce: 0)
  static let morph = Animation.spring(duration: 0.42, bounce: 0.12)
  static let content = Animation.smooth(duration: 0.22)
  static let press = Animation.spring(duration: 0.16, bounce: 0)
  static let success = Animation.bouncy(duration: 0.45)
  static let fade = Animation.easeInOut(duration: 0.20)
  @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  @MainActor static func resolve(_ a: Animation) -> Animation { reduced ? fade : a }
}

/// The pill the wheel turns into after a drop: progress, then done / partial / failed.
struct Pill: Equatable {
  enum Phase: Equatable { case working(Double?), done, partial, failed }
  var phase: Phase = .working(nil)
  var title = ""
  var lines: [String] = []
  var canUndo = false
  var canShow = false
  var allowHere = false // "Saved to Downloads · Allow saving here…"
  var canShare = false  // one new file: "Share…"
  var canStop = false   // a batch is running: "Stop"
}

@MainActor @Observable final class WheelModel {
  enum Mode { case hidden, wheel, pill }
  var mode: Mode = .hidden
  var open = false                // drives the open/close spring
  var pages: [WheelPage] = []
  var page = 0
  var ring = 0                    // 0 = first ring, 1 = after "More…", 2… = deeper
  var overflow: Bool { get { ring > 0 } set { ring = newValue ? 1 : 0 } }
  var highlighted: Int?
  var fileCount = 0
  var fileName: String?           // the first dragged file, for the caption
  var kind: MediaKind = .other    // what's dragged (the first kind)
  var totalBytes: Int64?
  var pillAtTop = false           // the "ready" pill under the menu bar icon
  var estimates: [OutputID: Int64] = [:]
  var toolEstimates: [ToolID: Int64] = [:] // Compress presets ("≈ 1.2 MB")
  var showHint = false
  var pill = Pill()
  @ObservationIgnored var stopGone = Date.distantPast // when Stop left the pill (a late click must not hit what replaced it)
  @ObservationIgnored var shareAnchor = CGRect.zero // the pill's Share… button, in the panel's (flipped) SwiftUI space
  /// Click / keyboard mode (Services, Finder Quick Action, Shelf): the files are known, petals are clicked or
  /// picked with arrows, 1–8 and Return. Drag mode (false): only a drop picks.
  var interactive = false
  var folderScan: FolderWalk.Scan? // a dropped folder's contents, for "Save 96 as JPG"

  var current: WheelPage? { pages.indices.contains(page) ? pages[page] : nil }
  var items: [WheelItem] { current?.ring(ring) ?? [] }
  var slots: Int { max(items.count, 1) }

  func item(_ i: Int) -> WheelItem? { items.indices.contains(i) ? items[i] : nil }
  var firstEnabled: Int? { items.indices.first { enabled($0) && items[$0] != .more && items[$0] != .back } }

  func enabled(_ i: Int) -> Bool {
    guard let item = item(i) else { return false }
    if case .convert(let o) = item { return !(current?.dimmed.contains(o) ?? false) }
    return true
  }

  func estimate(_ item: WheelItem) -> String? {
    if case .convert(let o) = item, let b = estimates[o] { return SizeEstimator.label(b) }
    if case .tool(let t) = item, let b = toolEstimates[t] { return SizeEstimator.label(b) }
    return nil
  }

  /// "JPG, 2 of 8, about 1.2 MB".
  func spoken(_ i: Int) -> String {
    guard let item = item(i) else { return "" }
    let name: String = switch item {
    case .convert(let o): "Convert to \(o.spoken)"
    case .tool(let t): t.spoken
    case .action(let a): a.spoken
    case .recipe(let r): "Recipe \(r.name): \(r.summary)"
    case .more: current?.kind == .tools ? "More tools" : "More formats"
    case .back: "Back"
    }
    var s = "\(name), \(i + 1) of \(items.count)"
    if let e = estimate(item) { s += ", about \(e.dropFirst(2))" }
    if !enabled(i) { s += ", already this format" }
    return s
  }

  // Caption chip above the wheel: the hovered petal's effect + estimate, else what is being dragged.
  var captionSymbol: String {
    if let i = highlighted, let item = item(i) { return item.symbol }
    return kind.symbol
  }
  var captionTitle: String {
    if let i = highlighted, let item = item(i) {
      if let scan = folderScan, case .convert(let o) = item { return "Save \(scan.count(item)) as \(o.label)" }
      if let scan = folderScan, case .tool = item { return "\(item.caption) · \(scan.count(item)) files" }
      return item.caption
    }
    if let scan = folderScan, let fileName {
      return scan.truncated ? "\(fileName) · over \(FolderWalk.limit.formatted()) files" : "\(fileName) · \(scan.files.count) file\(scan.files.count == 1 ? "" : "s")"
    }
    if fileCount == 1, let fileName { // middle-truncate long names so the chip stays compact
      return fileName.count <= 34 ? fileName : fileName.prefix(20) + "…" + fileName.suffix(12)
    }
    return fileCount == 1 ? "1 file" : "\(fileCount) files"
  }
  var captionDetail: String? {
    if let i = highlighted, let item = item(i) { return estimate(item) }
    return totalBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
  }
}

/// Borderless, non-activating, never key, `.popUpMenu` level (below the drag image), all Spaces.
/// Built once at launch; only its origin changes. The SwiftUI shapes animate inside a fixed-size window.
@MainActor
final class WheelPanel: NSPanel {
  static let size: CGFloat = 400 // wheel 328 + caption above + mode switcher below
  let model = WheelModel()
  var geometry: WheelGeometry { WheelGeometry(count: model.slots, inner: WheelFace.inner, outer: WheelFace.outer) }
  var onDrop: (_ item: WheelItem, _ pasteboard: NSPasteboard) -> Void = { _, _ in }
  /// Click / keyboard mode: a petal was picked for the files the wheel was opened with.
  var onPick: (_ item: WheelItem) -> Void = { _ in }
  var haptics = false
  private var hideWork: DispatchWorkItem?
  private var dwell: DispatchWorkItem?
  private let drop: DropView
  private(set) var center = NSPoint.zero
  private var openOffset = CGPoint.zero // cursor vs centre at open: non-zero when the wheel was shifted off a screen edge

  init() {
    drop = DropView(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
    super.init(contentRect: NSRect(x: 0, y: 0, width: Self.size, height: Self.size),
               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    level = .popUpMenu
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
    let host = ClickThroughHostingView(rootView: WheelRoot(model: model, panel: self))
    drop.panel = self // on top, so the hosting view never swallows the drag
    for v in [host, drop] as [NSView] { v.frame = container.bounds; v.autoresizingMask = [.width, .height]; container.addSubview(v) }
    contentView = container
    container.layoutSubtreeIfNeeded() // pre-render
  }

  // Key only in click / keyboard mode; a drag never makes it key (the Finder drag must keep going).
  override var canBecomeKey: Bool { model.interactive && model.mode == .wheel }
  override var canBecomeMain: Bool { false }

  func show(at point: NSPoint, pages: [WheelPage], files: Int, name: String?, kind: MediaKind, bytes: Int64?, hint: Bool,
            interactive: Bool = false, scan: FolderWalk.Scan? = nil) {
    hideWork?.cancel()
    place(at: point)
    var t = Transaction(); t.disablesAnimations = true
    withTransaction(t) {
      model.mode = .wheel; model.open = false; model.pages = pages; model.page = 0; model.ring = 0; model.pillAtTop = false
      model.highlighted = nil; model.fileCount = files; model.fileName = name; model.kind = kind
      model.totalBytes = bytes; model.estimates = [:]; model.toolEstimates = [:]; model.showHint = hint
      model.interactive = interactive; model.folderScan = scan
      if interactive { model.highlighted = model.firstEnabled }
    }
    drop.isHidden = false
    if interactive { NSApp.activate(); makeKeyAndOrderFront(nil); makeFirstResponder(drop) } else { orderFrontRegardless() }
    DispatchQueue.main.async { withAnimation(Motion.resolve(Motion.open)) { self.model.open = true } }
  }

  /// Clicking elsewhere closes a click / keyboard wheel (the pill stays until it times out).
  override func resignKey() {
    super.resignKey()
    if model.interactive, model.mode == .wheel { close(animated: true) }
  }

  // MARK: Keyboard (click / keyboard mode): ← → ↑ ↓ move, 1–8 pick, Return/Space run, Tab flips, Esc closes.

  func key(_ e: NSEvent) -> Bool {
    guard model.interactive, model.mode == .wheel else { return false }
    let n = model.items.count
    switch e.keyCode {
    case 53: close(animated: true) // Esc
    case 48: flip(e.modifierFlags.contains(.shift) ? -1 : 1); highlight(model.firstEnabled)
    case 124, 125: step(1)  // → ↓ clockwise
    case 123, 126: step(-1) // ← ↑
    case 36, 76, 49: if let i = model.highlighted { pick(i) } // Return, Enter, Space
    default:
      guard let c = e.charactersIgnoringModifiers, let d = Int(c), d >= 1, d <= n else { return false }
      pick(d - 1)
    }
    return true
  }

  private func step(_ by: Int) {
    let n = model.items.count
    guard n > 0 else { return }
    var i = model.highlighted ?? (by > 0 ? -1 : 0)
    for _ in 0..<n { i = ((i + by) % n + n) % n; if model.enabled(i) { break } }
    highlight(i)
    NSAccessibility.post(element: self, notification: .announcementRequested,
                         userInfo: [.announcement: model.spoken(i), .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }

  /// Runs petal i (More / Back swap the ring at once: no need to rest on them with keys or clicks).
  func pick(_ i: Int) {
    guard model.enabled(i), let item = model.item(i) else { return }
    if item == .more || item == .back {
      withAnimation(Motion.resolve(Motion.content)) { model.ring = max(0, model.ring + (item == .more ? 1 : -1)); model.highlighted = model.firstEnabled }
      return
    }
    model.interactive = false
    onPick(item)
  }

  /// Centre the panel on `point`, fully inside the visible frame of that screen (WheelPlacement, unit-tested).
  private func place(at point: NSPoint) {
    let screens = NSScreen.screens.map { WheelPlacement.Screen(frame: $0.frame, visible: $0.visibleFrame) }
    let origin = WheelPlacement.origin(cursor: point, size: Self.size, screens: screens)
    setFrame(NSRect(origin: origin, size: NSSize(width: Self.size, height: Self.size)), display: false)
    if frame.origin != origin { // a clipped wheel was seen once: log what AppKit did instead
      Logger(subsystem: "app.daisywheel.Daisywheel", category: "wheel")
        .error("panel placed at \(self.frame.debugDescription, privacy: .public), wanted \(origin.debugDescription, privacy: .public)")
      setFrameOrigin(origin)
    }
    center = NSPoint(x: origin.x + Self.size / 2, y: origin.y + Self.size / 2)
    openOffset = CGPoint(x: point.x - center.x, y: point.y - center.y)
  }

  /// Button up / Esc / pointer away. Ignored once the wheel has become the pill.
  func hide(afterGrace: Bool) {
    hideWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.model.mode == .wheel else { return }
      self.close(animated: true)
    }
    hideWork = work
    // The drop arrives after the mouse-up, so wait before closing.
    DispatchQueue.main.asyncAfter(deadline: .now() + (afterGrace ? 0.25 : 0), execute: work)
  }

  func close(animated: Bool) {
    dwell?.cancel()
    model.interactive = false
    drop.isHidden = true
    guard animated else { model.mode = .hidden; model.open = false; orderOut(nil); return }
    withAnimation(Motion.resolve(Motion.close)) { model.open = false } completion: {
      guard !self.model.open else { return } // reopened meanwhile
      self.model.mode = .hidden
      self.orderOut(nil) // content leaves the hierarchy, nothing keeps animating
    }
  }

  /// Drop accepted: the wheel morphs into the pill at the same spot (glassEffectID).
  /// `at`: a fresh pill somewhere else (under the menu bar icon); otherwise it appears where the wheel was.
  func showPill(_ pill: Pill, at point: NSPoint? = nil) {
    hideWork?.cancel(); dwell?.cancel()
    drop.isHidden = true
    if let point { place(at: NSPoint(x: point.x, y: point.y - Self.size / 2)) }
    if model.mode == .hidden {
      var t = Transaction(); t.disablesAnimations = true
      withTransaction(t) { model.open = false; model.mode = .pill; model.pill = pill; if point != nil { model.pillAtTop = true } }
      orderFrontRegardless()
      DispatchQueue.main.async { withAnimation(Motion.resolve(Motion.open)) { self.model.open = true } }
      return
    }
    withAnimation(Motion.resolve(Motion.morph)) { model.mode = .pill; model.open = true; model.pill = pill }
  }

  /// Moves a hidden panel so the next pill appears just below `point` (Services run without a wheel).
  func park(at point: NSPoint) {
    guard model.mode == .hidden else { return }
    place(at: NSPoint(x: point.x, y: point.y - Self.size / 2))
    model.pillAtTop = true
  }

  /// The Share… button's frame, for NSSharingServicePicker (the SwiftUI host is flipped and fills the panel).
  var shareAnchor: (NSRect, NSView)? {
    guard let host = contentView?.subviews.first, model.shareAnchor != .zero else { return nil }
    return (model.shareAnchor, host)
  }

  func updatePill(_ pill: Pill) {
    guard model.mode == .pill, model.pill != pill else { return }
    if model.pill.canStop, !pill.canStop { model.stopGone = Date() }
    withAnimation(Motion.resolve(Motion.content)) { model.pill = pill }
  }

  func flip(_ step: Int) {
    guard model.mode == .wheel, model.pages.count > 1 else { return }
    let n = model.pages.count
    withAnimation(Motion.resolve(Motion.content)) {
      model.page = ((model.page + step) % n + n) % n
      model.ring = 0
      model.highlighted = nil
      model.showHint = false
    }
    if haptics { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
  }

  func isAway(_ screenPoint: NSPoint) -> Bool {
    // A wheel shifted off a screen corner starts with the pointer far from its centre: widen the limit by that much.
    guard model.mode == .wheel else { return false }
    var g = geometry
    g.outer = max(g.outer, hypot(openOffset.x, openOffset.y))
    return g.isAway(CGPoint(x: screenPoint.x - center.x, y: screenPoint.y - center.y))
  }

  /// Hit test in window coordinates → enabled item index.
  func petal(at windowPoint: NSPoint) -> Int? {
    let c = Self.size / 2
    guard model.mode == .wheel, let i = geometry.petal(at: CGPoint(x: windowPoint.x - c, y: windowPoint.y - c)),
          model.enabled(i) else { return nil }
    return i
  }

  func highlight(_ i: Int?) {
    guard model.highlighted != i else { return } // guard writes: no re-render while the petal is unchanged
    withAnimation(Motion.resolve(Motion.press)) { model.highlighted = i }
    if i != nil, haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    dwell?.cancel()
    guard !model.interactive, let i, let item = model.item(i), item == .more || item == .back else { return }
    // Resting on "More…" / "Back" for 0.35 s swaps the ring (no click is possible mid-drag).
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.model.highlighted == i else { return }
      withAnimation(Motion.resolve(Motion.content)) { self.model.ring = max(0, self.model.ring + (item == .more ? 1 : -1)); self.model.highlighted = nil }
      if self.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
    }
    dwell = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
  }

  func performDrop(at windowPoint: NSPoint, _ pb: NSPasteboard) -> Bool {
    guard let i = petal(at: windowPoint), let item = model.item(i), item != .more, item != .back else { return false }
    onDrop(item, pb)
    return true
  }
}

/// Pill buttons must work on the first click while another app stays active (the panel is never key).
final class ClickThroughHostingView<V: View>: NSHostingView<V> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The drop target. Always `.copy`, never `.move`: the original is never touched. Hidden while the pill shows.
/// In click / keyboard mode it also takes the clicks, hovers and keys.
@MainActor
final class DropView: NSView {
  weak var panel: WheelPanel?

  override init(frame: NSRect) {
    super.init(frame: frame)
    registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { nil }

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func keyDown(with e: NSEvent) { if panel?.key(e) != true { super.keyDown(with: e) } }
  override func mouseMoved(with e: NSEvent) {
    guard let panel, panel.model.interactive else { return }
    panel.highlight(panel.petal(at: convert(e.locationInWindow, from: nil)))
  }
  override func mouseDown(with e: NSEvent) {
    guard let panel, panel.model.interactive else { return }
    if let i = panel.petal(at: convert(e.locationInWindow, from: nil)) { panel.pick(i) } else { panel.close(animated: true) }
  }

  private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
    // Many files: one stack with a count badge instead of every file's name label covering the petals.
    if sender.draggingFormation != .stack { sender.draggingFormation = .stack }
    let i = panel?.petal(at: convert(sender.draggingLocation, from: nil))
    panel?.highlight(i)
    guard let i, let item = panel?.model.item(i), item != .more, item != .back else { return [] }
    return .copy
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
  override func draggingExited(_ sender: NSDraggingInfo?) { sender?.draggingFormation = .default; panel?.highlight(nil) }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    // Only a real drop carries the sandbox extension; AppKit starts access for these URLs.
    panel?.performDrop(at: convert(sender.draggingLocation, from: nil), sender.draggingPasteboard) ?? false
  }
}
