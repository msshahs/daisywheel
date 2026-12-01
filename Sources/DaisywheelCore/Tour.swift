import Foundation

/// The first-run tour: nine pages, a live practice on page 3, setup on pages 7–9. Pure logic; the views read it.
public struct Tour: Equatable, Sendable {
  public enum Page: Int, CaseIterable, Sendable {
    case welcome, dragAndTap, tryIt, modes, pill, shelf, folders, key, done
  }

  /// The practice on "Try it": only ever moves forward, so a late or repeated event can't undo a success.
  public enum Practice: Equatable, Sendable, Comparable {
    case waiting, wheelOpened, converted(String) // the saved file's name
    var rank: Int { switch self { case .waiting: 0; case .wheelOpened: 1; case .converted: 2 } }
    public static func < (a: Practice, b: Practice) -> Bool { a.rank < b.rank }
  }

  public private(set) var page: Page
  public private(set) var practice: Practice = .waiting

  public init(page: Page = .welcome) { self.page = page }

  public var isFirst: Bool { page == .welcome }
  public var isLast: Bool { page == .done }
  public var index: Int { page.rawValue }
  public static var count: Int { Page.allCases.count }

  /// Label of the main button. "Get Started" was a close button before; now the last page starts the app.
  public var primaryTitle: String {
    switch page {
    case .welcome: "Take the Tour"
    case .tryIt: practice.rank == 2 ? "Continue" : "Skip Practice"
    case .done: "Start Using Daisywheel"
    default: "Continue"
    }
  }

  /// "Skip tour" jumps to the setup pages (folders, key, done), never past them: they hold the only choices.
  public var canSkip: Bool { page.rawValue < Page.folders.rawValue }

  public mutating func next() { page = Page(rawValue: page.rawValue + 1) ?? .done }
  public mutating func back() { page = Page(rawValue: page.rawValue - 1) ?? .welcome }
  public mutating func skip() { if canSkip { page = .folders } }
  public mutating func go(to p: Page) { page = p }

  public mutating func wheelOpened() { advance(.wheelOpened) }
  public mutating func converted(_ name: String) { advance(.converted(name)) }
  private mutating func advance(_ p: Practice) { if practice < p { practice = p } }
}
