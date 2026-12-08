import AppKit
import DaisywheelCore
import QuickLookThumbnailing
import SwiftUI

/// The Shelf (Tangerine's "Float", our look): a floating glass tray that remembers files without moving them.
/// Drop files on it, drag them out (one, a selection, or all), run the wheel on them, survives relaunch.
@MainActor @Observable final class ShelfModel {
  var items: [URL] = []
  var selected: Set<URL> = []
  var targeted = false // a drag is over the shelf
  var lost = 0         // items that vanished since the last launch
  var thumbs: [URL: NSImage] = [:]

  /// What "Convert" works on: the selection, else everything.
  var targets: [URL] { selected.isEmpty ? items : items.filter(selected.contains) }
}

@MainActor final class ShelfController {
  let store = ShelfStore()
  let model = ShelfModel()
  weak var app: AppDelegate?
  private(set) var panel: ShelfPanel?
  static let width: CGFloat = 340

  var isOpen: Bool { panel?.isVisible == true }

  func load() {
    store.load()
    sync()
    model.lost = store.lost
    if store.wasOpen, !store.items.isEmpty { show(near: nil) }
  }

  func add(_ urls: [URL], show at: NSPoint? = nil) {
    store.add(urls)
    sync()
    if let at { show(near: at) }
  }

  func remove(_ urls: [URL]) { store.remove(urls); model.selected.subtract(urls); sync() }
  func clear() { store.clear(); model.selected = []; sync() }

  private func sync() {
    model.items = store.items
    model.selected.formIntersection(model.items)
    model.thumbs = model.thumbs.filter { model.items.contains($0.key) }
    for url in model.items where model.thumbs[url] == nil { thumbnail(url) }
    resize()
  }

  /// Opens the shelf. `near`: the pointer (Shelf petal, shake); nil: where it was, else top right of the screen.
  func show(near point: NSPoint?, remember: Bool = true) {
    if panel == nil {
      let p = ShelfPanel(controller: self)
      panel = p
      let screen = NSScreen.screens.first { $0.frame.contains(point ?? NSEvent.mouseLocation) } ?? NSScreen.main
      let vis = screen?.visibleFrame ?? .init(x: 0, y: 0, width: 1440, height: 900)
      p.setFrameTopLeftPoint(NSPoint(x: vis.maxX - Self.width - 24, y: vis.maxY - 24))
    }
    resize()
    if let point, let p = panel {
      // Beside the pointer, never under it (the drop lands on the shelf, not on the wheel), kept on screen.
      let vis = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame ?? p.frame
      var o = NSPoint(x: point.x + 40, y: point.y - p.frame.height / 2)
      if o.x + p.frame.width > vis.maxX { o.x = point.x - 40 - p.frame.width }
      o.x = min(max(o.x, vis.minX + 8), vis.maxX - p.frame.width - 8)
      o.y = min(max(o.y, vis.minY + 8), vis.maxY - p.frame.height - 8)
      p.setFrameOrigin(o)
    }
    panel?.orderFrontRegardless()
    if remember { store.wasOpen = true }
  }

  /// Closing forgets nothing (the files stay on the shelf); the panel and its views are released.
  func close() {
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    store.wasOpen = false
  }

  func toggle() { isOpen ? close() : show(near: nil) }

  /// Grows with its rows (three tiles a row, up to four rows), keeping its top edge where it is.
  private func resize() {
    guard let p = panel else { return }
    let rows = max(1, min(4, Int(ceil(Double(model.items.count) / 3))))
    let h: CGFloat = model.items.isEmpty ? 196 : 70 + CGFloat(rows) * 104
    guard abs(p.frame.height - h) > 0.5 else { return }
    let top = p.frame.maxY
    p.setFrame(NSRect(x: p.frame.minX, y: top - h, width: Self.width, height: h), display: true)
  }

  func convert() {
    guard let p = panel, !model.targets.isEmpty else { return }
    app?.openWheel(for: model.targets, at: NSPoint(x: p.frame.minX - 150, y: p.frame.midY), fromShelf: true)
  }

  func open(_ url: URL) { NSWorkspace.shared.open(url) }

  // Quick Look thumbnails, 2× of the tile, cached; the file icon until (or unless) one arrives.
  private func thumbnail(_ url: URL) {
    model.thumbs[url] = NSWorkspace.shared.icon(forFile: url.path)
    let scale = NSScreen.main?.backingScaleFactor ?? 2
    let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 56, height: 56), scale: scale, representationTypes: .thumbnail)
    QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
      guard let cg = rep?.cgImage else { return }
      let img = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
      nonisolated(unsafe) let image = img // NSImage made here and only handed to the main actor
      DispatchQueue.main.async { MainActor.assumeIsolated { if self?.model.items.contains(url) == true { self?.model.thumbs[url] = image } } }
    }
  }
}

/// Floating, never steals focus until clicked, on every Space. Keys: Delete removes, ⌘A selects all,
/// Return converts, Esc clears the selection, ⌘W closes.
final class ShelfPanel: NSPanel {
  weak var controller: ShelfController?

  init(controller: ShelfController) {
    self.controller = controller
    super.init(contentRect: NSRect(x: 0, y: 0, width: ShelfController.width, height: 196),
               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false // SwiftUI draws the shadow with the glass
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    animationBehavior = .utilityWindow
    let drop = ShelfDropView(controller: controller)
    let host = NSHostingView(rootView: ShelfView(controller: controller, model: controller.model))
    host.frame = drop.bounds; host.autoresizingMask = [.width, .height]
    drop.addSubview(host)
    contentView = drop
    setAccessibilityLabel("Daisywheel Shelf")
  }

  override var canBecomeKey: Bool { true }

  override func keyDown(with e: NSEvent) {
    guard let c = controller else { return super.keyDown(with: e) }
    let m = c.model
    switch (e.keyCode, e.modifierFlags.intersection(.deviceIndependentFlagsMask)) {
    case (51, _), (117, _): if !m.selected.isEmpty { c.remove(Array(m.selected)) }        // Delete, Forward Delete
    case (0, .command): m.selected = Set(m.items)                                          // ⌘A
    case (13, .command): c.close()                                                         // ⌘W
    case (36, _), (76, _): c.convert()                                                     // Return
    case (53, _): m.selected = []                                                          // Esc
    default: super.keyDown(with: e)
    }
  }
}

/// The panel's root view: takes file drops anywhere on the shelf (the SwiftUI content isn't a drop target).
final class ShelfDropView: NSView {
  weak var controller: ShelfController?
  init(controller: ShelfController) {
    self.controller = controller
    super.init(frame: NSRect(x: 0, y: 0, width: ShelfController.width, height: 196))
    registerForDraggedTypes([.fileURL])
  }
  required init?(coder: NSCoder) { nil }

  private func ours(_ s: NSDraggingInfo) -> Bool { s.draggingSource is TileMouseView }
  override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
    guard !ours(s) else { return [] }
    controller?.model.targeted = true
    s.draggingFormation = .stack // one stack with a count, like the wheel
    return .copy
  }
  override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { ours(s) ? [] : .copy }
  override func draggingExited(_ s: NSDraggingInfo?) { s?.draggingFormation = .default; controller?.model.targeted = false }
  override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
    controller?.model.targeted = false
    // The drop carries the sandbox access; the shelf turns it into a bookmark that lasts.
    guard !ours(s), let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
          !urls.isEmpty else { return false }
    controller?.add(urls)
    return true
  }
}

struct ShelfView: View {
  let controller: ShelfController
  let model: ShelfModel
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    VStack(spacing: 0) {
      header
      if model.items.isEmpty { empty } else { grid }
    }
    .frame(width: ShelfController.width)
    .frame(maxHeight: .infinity, alignment: .top)
    .chromeGlass(shape)
    .overlay(shape.strokeBorder(Brand.sun, lineWidth: 2.5).opacity(model.targeted ? 1 : 0))
    .animation(Motion.resolve(Motion.press), value: model.targeted)
    .padding(0)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Shelf, \(model.items.count) item\(model.items.count == 1 ? "" : "s")")
  }

  private var header: some View {
    HStack(spacing: 8) {
      SquircleIcon(symbol: "tray.full.fill", colors: [Color(hex: 0xFFC83D), Color(hex: 0xF08F12)], size: 24)
      VStack(alignment: .leading, spacing: 0) {
        Text("Shelf").font(.system(size: 13.5, weight: .bold))
        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 4)
      if !model.items.isEmpty {
        Button(model.selected.isEmpty ? "Convert All" : "Convert \(model.selected.count)") { controller.convert() }
          .buttonStyle(BrandButtonStyle(prominent: true, small: true))
          .help("Open the wheel for \(model.selected.isEmpty ? "every file on the shelf" : "the selected files"). Results land beside the originals and on the shelf.")
        ShelfIconButton(symbol: "trash", label: "Clear the shelf (your files stay where they are)") { controller.clear() }
      }
      ShelfIconButton(symbol: "xmark", label: "Close the shelf. Its files are kept for next time.") { controller.close() }
    }
    .padding(.horizontal, 12).frame(height: 52)
    .contentShape(Rectangle())
    .gesture(WindowDragGesture())
  }

  private var subtitle: String {
    if model.items.isEmpty { return model.lost > 0 ? "\(model.lost) file\(model.lost == 1 ? " was" : "s were") moved away or deleted" : "Drop files here" }
    let n = model.items.count
    return model.selected.isEmpty ? "\(n) item\(n == 1 ? "" : "s")" : "\(model.selected.count) of \(n) selected"
  }

  private var empty: some View {
    VStack(spacing: 8) {
      Image(systemName: "tray.and.arrow.down").font(.system(size: 26, weight: .light)).foregroundStyle(Brand.sunText)
      Text("Drop files to keep them handy").font(.system(size: 13, weight: .semibold))
      Text("They stay where they are. The shelf only remembers them, even after a restart.")
        .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
      .foregroundStyle(Color.primary.opacity(0.18)))
    .padding([.horizontal, .bottom], 12)
  }

  private var grid: some View {
    ScrollView {
      LazyVGrid(columns: Array(repeating: GridItem(.fixed(100), spacing: 6), count: 3), spacing: 6) {
        ForEach(model.items, id: \.self) { url in
          ShelfTile(controller: controller, model: model, url: url)
        }
      }
      .padding(.horizontal, 10).padding(.bottom, 12)
    }
    .scrollIndicators(.never)
  }
}

private struct ShelfIconButton: View {
  let symbol: String, label: String, action: () -> Void
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
        .frame(width: 26, height: 26).background(Circle().fill(Color.primary.opacity(0.08)))
    }
    .buttonStyle(.plain).help(label).accessibilityLabel(label)
  }
}

struct ShelfTile: View {
  let controller: ShelfController
  let model: ShelfModel
  let url: URL
  @State private var hover = false

  var body: some View {
    let on = model.selected.contains(url)
    VStack(spacing: 5) {
      Image(nsImage: model.thumbs[url] ?? NSImage()).resizable().aspectRatio(contentMode: .fit)
        .frame(width: 52, height: 52)
        .shadow(color: .black.opacity(0.15), radius: 3, y: 1.5)
      Text(url.lastPathComponent).font(.system(size: 11, weight: on ? .semibold : .regular)).lineLimit(2).truncationMode(.middle)
        .multilineTextAlignment(.center).frame(height: 28, alignment: .top)
        .foregroundStyle(on ? AnyShapeStyle(Brand.ink) : AnyShapeStyle(.primary))
    }
    .padding(.top, 8).padding(.horizontal, 4)
    .frame(width: 100, height: 98)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
      .fill(on ? AnyShapeStyle(Brand.sunGradient.opacity(0.85)) : AnyShapeStyle(Color.primary.opacity(hover ? 0.07 : 0))))
    .overlay { TileMouse(controller: controller, url: url, hover: $hover) }
    .overlay(alignment: .topTrailing) {
      if hover {
        Button { controller.remove([url]) } label: {
          Image(systemName: "xmark.circle.fill").font(.system(size: 14)).symbolRenderingMode(.palette)
            .foregroundStyle(.white, Color.black.opacity(0.45))
        }
        .buttonStyle(.plain).padding(4).accessibilityLabel("Remove \(url.lastPathComponent) from the shelf")
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(url.lastPathComponent + (on ? ", selected" : ""))
    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    .accessibilityHint("Select. Drag to copy it somewhere.")
    .accessibilityAction { toggle() }
    .accessibilityAction(named: "Open") { controller.open(url) }
    .accessibilityAction(named: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    .accessibilityAction(named: "Remove from Shelf") { controller.remove([url]) }
  }

  private func toggle() { if model.selected.contains(url) { model.selected.remove(url) } else { model.selected.insert(url) } }
}

/// AppKit mouse handling over a tile: click selects (⌘ adds, ⇧ extends), double-click opens, right-click shows
/// the menu, dragging carries the selection (or this file) as a copy. Tells the drag monitor, so ⇧ still opens the wheel.
private struct TileMouse: NSViewRepresentable {
  let controller: ShelfController
  let url: URL
  @Binding var hover: Bool
  func makeNSView(context: Context) -> TileMouseView { let v = TileMouseView(); update(v); return v }
  func updateNSView(_ v: TileMouseView, context: Context) { update(v) }
  private func update(_ v: TileMouseView) { v.controller = controller; v.url = url; v.onHover = { h in hover = h } }
}

final class TileMouseView: NSView, NSDraggingSource {
  weak var controller: ShelfController?
  var url: URL?
  var onHover: (Bool) -> Void = { _ in }
  private var down: NSPoint?

  override init(frame: NSRect) {
    super.init(frame: frame)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }
  required init?(coder: NSCoder) { nil }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseEntered(with e: NSEvent) { onHover(true) }
  override func mouseExited(with e: NSEvent) { onHover(false) }

  override func mouseDown(with e: NSEvent) {
    guard let c = controller, let url else { return }
    window?.makeKey()
    if e.clickCount == 2 { c.open(url); return }
    let m = c.model, flags = e.modifierFlags
    if flags.contains(.command) {
      if m.selected.contains(url) { m.selected.remove(url) } else { m.selected.insert(url) }
    } else if flags.contains(.shift), let anchor = m.items.firstIndex(where: m.selected.contains), let i = m.items.firstIndex(of: url) {
      m.selected = Set(m.items[min(anchor, i)...max(anchor, i)])
    } else if !m.selected.contains(url) {
      m.selected = [url]
    }
    down = convert(e.locationInWindow, from: nil)
  }

  override func mouseUp(with e: NSEvent) {
    // A plain click on a tile in a bigger selection narrows it to this one (Finder behaviour).
    if down != nil, let url, let m = controller?.model, e.modifierFlags.intersection([.command, .shift]).isEmpty, e.clickCount == 1 { m.selected = [url] }
    down = nil
  }

  override func mouseDragged(with e: NSEvent) {
    guard let start = down, let c = controller, let url else { return }
    let p = convert(e.locationInWindow, from: nil)
    guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
    down = nil
    let urls = c.model.selected.contains(url) ? c.model.items.filter(c.model.selected.contains) : [url]
    let items = urls.enumerated().map { i, u -> NSDraggingItem in
      let item = NSDraggingItem(pasteboardWriter: u as NSURL)
      let img = c.model.thumbs[u] ?? NSWorkspace.shared.icon(forFile: u.path)
      item.setDraggingFrame(NSRect(x: p.x - 28 + CGFloat(i) * 4, y: p.y - 28 - CGFloat(i) * 4, width: 56, height: 56), contents: img)
      return item
    }
    beginDraggingSession(with: items, event: e, source: self)
  }

  override func rightMouseDown(with e: NSEvent) {
    guard let c = controller, let url else { return }
    if !c.model.selected.contains(url) { c.model.selected = [url] }
    let urls = c.model.targets
    let menu = NSMenu()
    func add(_ title: String, _ action: @escaping () -> Void) {
      let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
      let target = MenuAction(action); item.target = target; item.representedObject = target
      menu.addItem(item)
    }
    add("Open") { urls.forEach(c.open) }
    add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    add("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects(urls as [NSURL]) }
    add(urls.count == 1 ? "Convert…" : "Convert \(urls.count) Files…") { c.convert() }
    menu.addItem(.separator())
    add(urls.count == 1 ? "Remove from Shelf" : "Remove \(urls.count) from Shelf") { c.remove(urls) }
    add("Clear Shelf") { c.clear() }
    NSMenu.popUpContextMenu(menu, with: e, for: self)
  }

  static let dragOperation: NSDragOperation = .copy // never moves originals (checked by --shelfCheck)
  func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { Self.dragOperation }
  func draggingSession(_ s: NSDraggingSession, willBeginAt p: NSPoint) { (NSApp.delegate as? AppDelegate)?.beginPracticeDrag() }
}

/// A closure as a menu item target (kept alive by the item's representedObject).
final class MenuAction: NSObject {
  let action: () -> Void
  init(_ action: @escaping () -> Void) { self.action = action }
  @objc func run() { action() }
}
