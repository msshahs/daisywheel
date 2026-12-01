import AppKit
import DaisywheelCore
import os

/// Glue between system events and the pure DragStateMachine. Needs no permission:
/// mouse-only global monitors (click, drag, up, scroll), the drag pasteboard, NSEvent.modifierFlags
/// and CGEventSource.keyState. Keys are never monitored, only sampled during a confirmed file drag.
@MainActor
final class DragMonitor {
  var onShow: () -> Void = {}
  var onHide: (_ afterGrace: Bool) -> Void = { _ in }
  var onFlip: (_ step: Int) -> Void = { _ in }
  var isPointerAway: () -> Bool = { false }
  /// "Shake while dragging opens the Shelf" (Settings › Shelf, off by default). Fed only by the drag poll.
  var shakeOpensShelf = false
  var onShake: () -> Void = {}
  private var shake = ShakeDetector()

  var trigger: Modifier {
    get { machine.trigger }
    set { machine.trigger = newValue }
  }

  private var machine = DragStateMachine(trigger: .shift)
  private let pasteboard = NSPasteboard(name: .drag)
  private var downMonitor: Any?
  private var tempMonitors: [Any] = []
  private var scrollMonitor: Any?
  private var timer: Timer?
  private let log = Logger(subsystem: "app.daisywheel.Daisywheel", category: "drag")
  static let fileTypes: Set<NSPasteboard.PasteboardType> =
    Set([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })

  func start() {
    // Step 1: the only always-on hook. One callback per click, no timers.
    downMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
      MainActor.assumeIsolated { self?.feed(.mouseDown(changeCount: self?.pasteboard.changeCount ?? 0, keys: Self.keys(), at: Self.now)) }
    }
    log.notice("leftMouseDown monitor installed: \(self.downMonitor != nil, privacy: .public)")
  }

  /// A drag that starts in our own window (the tour's practice photo). Global monitors never see our own events,
  /// so the drag source reports the start itself; polling then reads the key and the button as for any drag.
  func beginOwnDrag() {
    feed(.mouseDown(changeCount: -1, keys: Self.keys(), at: Self.now))
    feed(.mouseDragged(changeCount: pasteboard.changeCount, hasFiles: true, at: Self.now))
  }

  private func feed(_ input: DragInput) {
    for command in machine.handle(input) {
      switch command {
      case .watchDrag:
        tempMonitors.append(contentsOf: [
          NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            MainActor.assumeIsolated { self?.dragged() }
          },
          NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.feed(.mouseUp(at: Self.now)) }
          },
        ].compactMap { $0 })
      case .startPolling:
        log.notice("file drag confirmed; polling")
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
          MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 0.004
        RunLoop.main.add(t, forMode: .common) // keeps firing during event tracking
        timer = t
      case .watchScroll:
        guard scrollMonitor == nil else { break }
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
          let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 10 : e.scrollingDeltaY
          MainActor.assumeIsolated { self?.feed(.scroll(delta: dy, at: Self.now)) }
        }
      case .showWheel: onShow()
      case .hideWheel: onHide(false)
      case .hideWheelAfterGrace: onHide(true)
      case .flip(let step): onFlip(step)
      case .stopWatching:
        shake.reset()
        tempMonitors.forEach(NSEvent.removeMonitor)
        tempMonitors = []
        if let s = scrollMonitor { NSEvent.removeMonitor(s); scrollMonitor = nil }
        timer?.invalidate()
        timer = nil
      }
    }
  }

  private func poll() {
    if machine.state == .wheelOpen, isPointerAway() { feed(.pointerAway) }
    if shakeOpensShelf, machine.state == .fileDrag, shake.feed(x: NSEvent.mouseLocation.x, at: Self.now) { onShake() }
    feed(.poll(buttonDown: NSEvent.pressedMouseButtons & 1 != 0, keys: Self.keys(), at: Self.now))
  }

  private func dragged() {
    // Reads pasteboard types only, never contents, so no paste-privacy alert.
    let types = Set(pasteboard.types ?? [])
    feed(.mouseDragged(changeCount: pasteboard.changeCount, hasFiles: !types.isDisjoint(with: Self.fileTypes), at: Self.now))
  }

  private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private static func keys() -> Keys {
    let f = NSEvent.modifierFlags
    var m = Set<Modifier>()
    if f.contains(.shift) { m.insert(.shift) }
    if f.contains(.control) { m.insert(.control) }
    if f.contains(.option) { m.insert(.option) }
    if f.contains(.command) { m.insert(.command) }
    return Keys(m, tab: CGEventSource.keyState(.combinedSessionState, key: 0x30),
                esc: CGEventSource.keyState(.combinedSessionState, key: 0x35))
  }

  /// What is being dragged, read at wheel open from the *drag* pasteboard (file names only, no contents).
  struct Dragged { var urls: [URL]; var kinds: [MediaKind]; var own: [OutputID?] }

  static func dragged() -> Dragged {
    let promisedType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")
    var d = Dragged(urls: [], kinds: [], own: [])
    for item in NSPasteboard(name: .drag).pasteboardItems ?? [] {
      if let s = item.string(forType: .fileURL), let url = URL(string: s) {
        d.urls.append(url); d.kinds.append(MediaKind(url: url)); d.own.append(Catalog.ownFormat(of: url))
      } else if let uti = item.string(forType: promisedType) {
        d.kinds.append(MediaKind(type: UTType(uti))); d.own.append(nil)
      } else if item.types.contains(where: { NSFilePromiseReceiver.readableDraggedTypes.contains($0.rawValue) }) {
        d.kinds.append(.image); d.own.append(nil) // shortcut: an untyped promise is usually a picture (Safari, Photos)
      }
    }
    return d
  }
}

import UniformTypeIdentifiers
