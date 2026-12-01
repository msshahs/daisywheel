import Foundation

public enum Modifier: String, CaseIterable, Sendable { case shift, control, option, command }

/// Keys the app can read without any permission (NSEvent.modifierFlags, CGEventSource.keyState).
public struct Keys: Equatable, Sendable {
  public var modifiers: Set<Modifier>
  public var tab: Bool
  public var esc: Bool
  public init(_ modifiers: Set<Modifier> = [], tab: Bool = false, esc: Bool = false) {
    self.modifiers = modifiers; self.tab = tab; self.esc = esc
  }
}

/// What the app glue feeds in. Times are seconds on one monotonic clock (systemUptime).
public enum DragInput: Equatable, Sendable {
  case mouseDown(changeCount: Int, keys: Keys, at: TimeInterval)
  case mouseDragged(changeCount: Int, hasFiles: Bool, at: TimeInterval)
  case poll(buttonDown: Bool, keys: Keys, at: TimeInterval)
  case mouseUp(at: TimeInterval)
  /// Scroll while the wheel is open, in "lines" (the glue divides precise trackpad points by 10).
  case scroll(delta: Double, at: TimeInterval)
  /// The pointer moved well outside the wheel (WheelGeometry.isAway): fade it, the drag goes on.
  case pointerAway
}

/// What the app glue must do in response, in order.
public enum DragCommand: Equatable, Sendable {
  case watchDrag            // add temporary .leftMouseDragged / .leftMouseUp monitors
  case startPolling         // 60 Hz timer, only during a confirmed file drag
  case showWheel
  case hideWheel            // Esc or cap: hide now
  case hideWheelAfterGrace  // button up: the drop arrives after mouse-up, so wait ~250 ms
  case flip(Int)            // Tab / scroll: next (+1) or previous (-1) wheel
  case watchScroll          // add a temporary .scrollWheel monitor while the wheel is open
  case stopWatching         // remove temporary monitors and the timer
}

/// Drag detection, from first drag to drop or cancel, as a pure state machine (pattern after Swivel's DragWatcher, MIT).
public struct DragStateMachine: Sendable {
  public enum State: Equatable, Sendable {
    case idle
    case armed(baseline: Int, lastCheck: TimeInterval?)
    case fileDrag
    case wheelOpen
  }

  public static let dragCheckInterval: TimeInterval = 0.05
  public static let cap: TimeInterval = 30
  public static let scrollStep = 1.0           // lines per flip
  public static let flipCooldown: TimeInterval = 0.3

  public var trigger: Modifier
  public private(set) var state: State = .idle
  private var previous = Keys()
  private var startedAt: TimeInterval = 0
  private var scrolled = 0.0
  private var lastFlip: TimeInterval = -1

  public init(trigger: Modifier = .shift) { self.trigger = trigger }

  public mutating func handle(_ input: DragInput) -> [DragCommand] {
    switch (state, input) {
    case (.idle, let .mouseDown(count, keys, at)), (.armed, let .mouseDown(count, keys, at)):
      // Re-arming from .armed covers a lost mouse-up. Keys held now never trigger (step 4).
      let wasArmed = state != .idle
      state = .armed(baseline: count, lastCheck: nil)
      previous = keys
      startedAt = at
      return wasArmed ? [] : [.watchDrag]

    case (let .armed(baseline, lastCheck), let .mouseDragged(count, hasFiles, at)):
      if let lastCheck, at - lastCheck < Self.dragCheckInterval { return [] }
      guard count != baseline else { state = .armed(baseline: baseline, lastCheck: at); return [] }
      guard hasFiles else { return stop() } // window move, text drag: nothing more runs
      state = .fileDrag
      return [.startPolling]

    case (.armed, .mouseUp), (.fileDrag, .mouseUp), (.wheelOpen, .mouseUp):
      return stop()

    case (.fileDrag, let .poll(down, keys, at)), (.wheelOpen, let .poll(down, keys, at)):
      guard down else { return stop() }
      guard at - startedAt < Self.cap else { return stop(graceful: false) }
      let rising = keys.modifiers.subtracting(previous.modifiers)
      let tabWasDown = previous.tab
      previous = keys
      if state == .wheelOpen {
        if keys.esc { state = .fileDrag; return [.hideWheel] } // tap the trigger again to reopen
        if keys.tab && !tabWasDown { return [.flip(keys.modifiers.contains(.shift) ? -1 : 1)] }
        return []
      }
      let commandChord = keys.modifiers.contains(.command) && trigger != .command
      if rising.contains(trigger), !keys.tab, !commandChord {
        state = .wheelOpen
        scrolled = 0
        return [.showWheel, .watchScroll]
      }
      return []

    case (.wheelOpen, .pointerAway):
      state = .fileDrag // tap the trigger again to reopen
      return [.hideWheel]

    case (.wheelOpen, let .scroll(delta, at)):
      // Accumulate small trackpad deltas; one flip per step, with a cooldown so momentum doesn't spin it.
      guard at - lastFlip >= Self.flipCooldown else { scrolled = 0; return [] } // momentum after a flip is dropped
      scrolled += delta
      guard abs(scrolled) >= Self.scrollStep else { return [] }
      let dir = scrolled < 0 ? 1 : -1 // scroll down = next wheel
      scrolled = 0
      lastFlip = at
      return [.flip(dir)]

    default:
      return []
    }
  }

  private mutating func stop(graceful: Bool = true) -> [DragCommand] {
    let wasOpen = state == .wheelOpen
    state = .idle
    return wasOpen ? [graceful ? .hideWheelAfterGrace : .hideWheel, .stopWatching] : [.stopWatching]
  }
}
