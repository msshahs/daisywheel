import CoreGraphics
import Foundation
import Testing
@testable import DaisywheelCore

struct PetalShapeTests {
  @Test func fewPetalsFanOverTheTopInsteadOfAnEmptyDisc() {
    let g = WheelGeometry(count: 2, inner: 52, outer: 150)
    #expect(g.isFan)
    #expect(abs(g.angle(of: 0) + .pi / 6) < 1e-9 && abs(g.angle(of: 1) - .pi / 6) < 1e-9) // 11 and 1 o'clock
    #expect(g.petal(at: CGPoint(x: -40, y: 90)) == 0)
    #expect(g.petal(at: CGPoint(x: 40, y: 90)) == 1)
    #expect(g.petal(at: CGPoint(x: 0, y: -100)) == nil)  // below: nothing there, a drop cancels
    #expect(g.petal(at: CGPoint(x: 100, y: 0)) == nil)
    let three = WheelGeometry(count: 3, inner: 52, outer: 150)
    #expect(three.petal(at: CGPoint(x: 0, y: 100)) == 1)  // the middle petal sits at 12 o'clock
  }

  @Test(arguments: [2, 3, 4, 5, 6, 7, 8])
  func everyDrawnPetalSitsInsideItsOwnHitSectorAndPetalsNeverOverlap(count: Int) {
    let g = WheelGeometry(count: count, inner: 52, outer: 150)
    let paths = (0..<count).map { g.petalPath($0) }
    for (i, p) in paths.enumerated() {
      let c = g.labelCentre(of: i)
      #expect(p.contains(c), "label centre inside petal \(i)")
      #expect(g.petal(at: c) == i)
      #expect(p.boundingBoxOfPath.insetBy(dx: -1, dy: -1).width < 2 * 151)
    }
    var y: CGFloat = -150
    while y <= 150 {
      var x: CGFloat = -150
      while x <= 150 {
        let pt = CGPoint(x: x, y: y)
        let hits = paths.indices.filter { paths[$0].contains(pt) }
        #expect(hits.count <= 1, "overlap at \(pt)")
        // Outside the hub, a drawn petal is always the petal you drop on.
        if let h = hits.first, hypot(x, y) >= g.inner { #expect(g.petal(at: pt) == h) }
        x += 3
      }
      y += 3
    }
  }

  @Test func fullRingStillStartsAtTwelveOClock() {
    let g = WheelGeometry(count: 8, inner: 52, outer: 150)
    #expect(g.angle(of: 0) == 0)
    #expect(g.petal(at: CGPoint(x: 0, y: 100)) == 0)
    #expect(g.petal(at: CGPoint(x: -5, y: -100)) == 4)
  }
}

struct PlacementTests {
  let main = WheelPlacement.Screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                   visible: CGRect(x: 0, y: 0, width: 1512, height: 949)) // menu bar 33 pt
  let left = WheelPlacement.Screen(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                                   visible: CGRect(x: -1920, y: 80, width: 1920, height: 975)) // Dock at the bottom

  func inside(_ o: CGPoint, _ s: WheelPlacement.Screen, size: CGFloat = 400) -> Bool {
    s.visible.contains(CGRect(x: o.x, y: o.y, width: size, height: size))
  }

  @Test func nearTheLeftEdgeTheWheelIsPushedOnScreen() {
    let o = WheelPlacement.origin(cursor: CGPoint(x: 12, y: 500), size: 400, screens: [main, left].reversed())
    #expect(o.x == 0 && o.y == 300)
    #expect(inside(o, main))
  }

  @Test func cornersAndMenuBarAndDock() {
    for c in [CGPoint(x: 0, y: 0), CGPoint(x: 1512, y: 982), CGPoint(x: 1511, y: 960), CGPoint(x: 3, y: 970)] {
      #expect(inside(WheelPlacement.origin(cursor: c, size: 400, screens: [main, left]), main), "cursor \(c)")
    }
    let o = WheelPlacement.origin(cursor: CGPoint(x: -1900, y: 20), size: 400, screens: [main, left])
    #expect(inside(o, left)) // above the Dock, inside the left screen
  }

  @Test func cursorOnTheSeamOrOffEveryScreenStillPicksARealScreen() {
    let seam = WheelPlacement.origin(cursor: CGPoint(x: 0, y: 500), size: 400, screens: [left, main])
    #expect(inside(seam, left) || inside(seam, main))
    let lost = WheelPlacement.origin(cursor: CGPoint(x: 5000, y: 5000), size: 400, screens: [main, left])
    #expect(inside(lost, main))
  }
}

struct TourTests {
  @Test func walksForwardAndBackWithinBounds() {
    var t = Tour()
    #expect(t.isFirst && t.primaryTitle == "Take the Tour")
    t.back()
    #expect(t.page == .welcome)
    for _ in 0..<20 { t.next() }
    #expect(t.isLast && t.page == .done && t.primaryTitle == "Start Using Daisywheel")
    t.back()
    #expect(t.page == .key)
  }

  @Test func skipLandsOnSetupNeverPastIt() {
    var t = Tour(page: .dragAndTap)
    t.skip()
    #expect(t.page == .folders && !t.canSkip)
    t.next(); t.skip()
    #expect(t.page == .key)
  }

  @Test func practiceOnlyMovesForward() {
    var t = Tour(page: .tryIt)
    #expect(t.primaryTitle == "Skip Practice")
    t.wheelOpened()
    #expect(t.practice == .wheelOpened)
    t.converted("Daisy.jpg")
    t.wheelOpened() // the user tries again: the success stays
    #expect(t.practice == .converted("Daisy.jpg"))
    #expect(t.primaryTitle == "Continue")
  }
}

struct CustomOrderTests {
  @Test func customOrderLeadsUnknownDroppedRestKept() {
    #expect(Catalog.ordered(.audio, custom: [.flac, .jpg, .flac, .wav]) == [.flac, .wav, .m4a, .alac, .aiff, .caf])
    #expect(Catalog.ordered(.pdf, custom: []) == Catalog.outputs(for: .pdf))
  }

  @Test func plannerUsesCustomOrderAndUsageStillWins() {
    let caps = Capabilities(outputs: Set(OutputID.allCases))
    let order: [MediaKind: [OutputID]] = [.audio: [.flac, .wav]]
    #expect(WheelPlanner.sharedOutputs(kinds: [.audio], caps: caps, order: order).prefix(3) == [.flac, .wav, .m4a])
    var usage = UsageCounts(); usage.record(.audio, .caf)
    #expect(WheelPlanner.sharedOutputs(kinds: [.audio], caps: caps, usage: usage, order: order).prefix(2) == [.caf, .flac])
  }

  @Test func preferencesRoundTripOrderAndSmartDefault() {
    let d = UserDefaults(suiteName: "dw-order-\(UUID())")!
    let p = Preferences(d)
    #expect(p.smartOrder && p.order.isEmpty)
    p.order = [.image: [.png, .jpg]]
    p.smartOrder = false
    #expect(p.order[.image] == [.png, .jpg] && !p.smartOrder)
    p.resetOrder()
    #expect(p.order.isEmpty)
  }
}
