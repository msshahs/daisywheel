import CoreGraphics
import Testing
@testable import DaisywheelCore

struct DragStateMachineTests {
  /// Mouse down, then a file drag confirmed at t = 0.1.
  func fileDrag(trigger: Modifier = .shift, held: Set<Modifier> = []) -> DragStateMachine {
    var m = DragStateMachine(trigger: trigger)
    #expect(m.handle(.mouseDown(changeCount: 5, keys: Keys(held), at: 0)) == [.watchDrag])
    #expect(m.handle(.mouseDragged(changeCount: 6, hasFiles: true, at: 0.1)) == [.startPolling])
    #expect(m.state == .fileDrag)
    return m
  }

  @Test func idleIgnoresEverythingButMouseDown() {
    var m = DragStateMachine()
    #expect(m.handle(.mouseDragged(changeCount: 9, hasFiles: true, at: 0)).isEmpty)
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0)).isEmpty)
    #expect(m.handle(.mouseUp(at: 0)).isEmpty)
    #expect(m.state == .idle)
  }

  @Test func clickWithoutDragStops() {
    var m = DragStateMachine()
    _ = m.handle(.mouseDown(changeCount: 1, keys: Keys(), at: 0))
    #expect(m.handle(.mouseUp(at: 0.1)) == [.stopWatching])
    #expect(m.state == .idle)
  }

  @Test func nonFileDragStopsWithoutPolling() {
    var m = DragStateMachine()
    _ = m.handle(.mouseDown(changeCount: 1, keys: Keys(), at: 0))
    #expect(m.handle(.mouseDragged(changeCount: 2, hasFiles: false, at: 0.1)) == [.stopWatching])
    #expect(m.state == .idle)
  }

  @Test func unchangedPasteboardStaysArmedAndThrottles() {
    var m = DragStateMachine()
    _ = m.handle(.mouseDown(changeCount: 1, keys: Keys(), at: 0))
    #expect(m.handle(.mouseDragged(changeCount: 1, hasFiles: false, at: 0.10)).isEmpty) // window move so far
    // Within 50 ms of the last check: not even looked at.
    #expect(m.handle(.mouseDragged(changeCount: 2, hasFiles: true, at: 0.12)).isEmpty)
    #expect(m.handle(.mouseDragged(changeCount: 2, hasFiles: true, at: 0.16)) == [.startPolling])
  }

  @Test func risingEdgeOfTriggerOpensWheel() {
    var m = fileDrag()
    #expect(m.handle(.poll(buttonDown: true, keys: Keys(), at: 0.2)).isEmpty)
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0.3)) == [.showWheel, .watchScroll])
    #expect(m.state == .wheelOpen)
    // Wheel stays open after the key comes up.
    #expect(m.handle(.poll(buttonDown: true, keys: Keys(), at: 0.4)).isEmpty)
    #expect(m.state == .wheelOpen)
  }

  @Test func keyHeldAtMouseDownDoesNotTrigger() {
    var m = fileDrag(held: [.shift])
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0.2)).isEmpty)
    #expect(m.state == .fileDrag)
    _ = m.handle(.poll(buttonDown: true, keys: Keys(), at: 0.3))
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0.4)) == [.showWheel, .watchScroll]) // released and tapped again
  }

  @Test func otherModifierDoesNotTrigger() {
    var m = fileDrag()
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.option]), at: 0.2)).isEmpty)
    #expect(m.state == .fileDrag)
  }

  @Test func commandChordAndTabAreIgnored() {
    var m = fileDrag()
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift, .command]), at: 0.2)).isEmpty)
    _ = m.handle(.poll(buttonDown: true, keys: Keys(), at: 0.3))
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift], tab: true), at: 0.4)).isEmpty)
    #expect(m.state == .fileDrag)
  }

  @Test func commandAsTriggerWorks() {
    var m = fileDrag(trigger: .command)
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.command]), at: 0.2)) == [.showWheel, .watchScroll])
  }

  @Test func buttonUpWithWheelOpenHidesAfterGrace() {
    var m = fileDrag()
    _ = m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0.2))
    #expect(m.handle(.poll(buttonDown: false, keys: Keys(), at: 0.5)) == [.hideWheelAfterGrace, .stopWatching])
    #expect(m.state == .idle)
  }

  @Test func mouseUpEventAlsoEnds() {
    var m = fileDrag()
    _ = m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0.2))
    #expect(m.handle(.mouseUp(at: 0.5)) == [.hideWheelAfterGrace, .stopWatching])
    // A late poll after stop does nothing.
    #expect(m.handle(.poll(buttonDown: false, keys: Keys(), at: 0.52)).isEmpty)
  }

  @Test func buttonUpWithoutWheelJustStops() {
    var m = fileDrag()
    #expect(m.handle(.poll(buttonDown: false, keys: Keys(), at: 0.5)) == [.stopWatching])
  }

  @Test func escClosesWheelAndTriggerReopens() {
    var m = fileDrag()
    _ = m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0.2))
    #expect(m.handle(.poll(buttonDown: true, keys: Keys(esc: true), at: 0.3)) == [.hideWheel])
    #expect(m.state == .fileDrag)
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0.4)) == [.showWheel, .watchScroll])
  }

  @Test func thirtySecondCapStops() {
    var m = fileDrag()
    _ = m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 1))
    #expect(m.handle(.poll(buttonDown: true, keys: Keys(), at: 30.1)) == [.hideWheel, .stopWatching])
    #expect(m.state == .idle)
  }

  @Test func lostMouseUpRearmsWithoutDuplicateMonitors() {
    var m = DragStateMachine()
    _ = m.handle(.mouseDown(changeCount: 1, keys: Keys(), at: 0))
    #expect(m.handle(.mouseDown(changeCount: 3, keys: Keys(), at: 5)).isEmpty)
    #expect(m.state == .armed(baseline: 3, lastCheck: nil))
  }
}

struct WheelGeometryTests {
  let g = WheelGeometry(count: 6, inner: 44, outer: 140)

  @Test func hubAndOutsideAreNoPetal() {
    #expect(g.petal(at: .zero) == nil)
    #expect(g.petal(at: CGPoint(x: 0, y: 30)) == nil)
    #expect(g.petal(at: CGPoint(x: 0, y: 200)) == nil)
  }

  @Test func petalsGoClockwiseFromTwelve() {
    #expect(g.petal(at: CGPoint(x: 0, y: 100)) == 0)   // top
    #expect(g.petal(at: CGPoint(x: 87, y: 50)) == 1)   // 60°
    #expect(g.petal(at: CGPoint(x: 87, y: -50)) == 2)  // 120°
    #expect(g.petal(at: CGPoint(x: 0, y: -100)) == 3)  // bottom
    #expect(g.petal(at: CGPoint(x: -87, y: -50)) == 4)
    #expect(g.petal(at: CGPoint(x: -87, y: 50)) == 5)
    #expect(g.petal(at: CGPoint(x: -20, y: 100)) == 0) // just left of top still petal 0
  }
}
