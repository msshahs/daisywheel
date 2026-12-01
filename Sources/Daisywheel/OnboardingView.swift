import AppKit
import DaisywheelCore
import SwiftUI

/// Tour state shared with the app: the practice is advanced by the real wheel and the real conversion.
@MainActor @Observable final class TourModel {
  var tour = Tour()
  var forward = true   // direction of the last page change, for the push transition
  var visible = false  // window on screen and not covered: demos animate only then

  func restart() {
    tour = Tour()
    Practice.prepare()
  }
  func next() { forward = true; tour.next() }
  func back() { forward = false; tour.back() }
  func skip() { forward = true; tour.skip() }
  func go(_ p: Tour.Page) { forward = p.rawValue > tour.index; tour.go(to: p) }
}

/// The practice photo the tour hands you: our own container, so converting it needs no permission.
enum Practice {
  static var folder: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Practice", isDirectory: true)
  }
  static var sample: URL { folder.appendingPathComponent("Daisy.png") }
  static func isSample(_ url: URL) -> Bool {
    url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
  }

  /// Fresh start: empty the folder, then copy in the sample photo (a daisy on a sky, 900 px). It is a static file in
  /// the app bundle: drawing it with ImageRenderer at runtime cost ~150 MB of graphics memory (2026-11-27).
  @MainActor static func prepare() {
    let fm = FileManager.default
    try? fm.removeItem(at: folder)
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    if let bundled = Bundle.main.url(forResource: "Daisy", withExtension: "png") { try? fm.copyItem(at: bundled, to: sample); return }
    #if DEBUG // `swift run` has no bundle: use the repo's copy, else draw it
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/AppIcon/Daisy.png")
    if (try? fm.copyItem(at: repo, to: sample)) == nil { render(to: sample) }
    #endif
  }

  #if DEBUG
  @MainActor static func render(to url: URL) {
    let r = ImageRenderer(content: SampleArt().frame(width: 300, height: 300))
    r.scale = 3
    guard let cg = r.cgImage else { return }
    try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url)
  }
  #endif
}

struct SampleArt: View {
  var body: some View {
    ZStack {
      LinearGradient(colors: [Color(hex: 0x8CC8FF), Color(hex: 0xD9EEFF)], startPoint: .top, endPoint: .bottom)
      Ellipse().fill(Color(hex: 0x7CC576)).frame(width: 520, height: 200).offset(y: 150)
      Ellipse().fill(Color(hex: 0x5DAF5E)).frame(width: 420, height: 160).offset(x: 140, y: 170)
      DaisyMark(petals: 14).frame(width: 190, height: 190).offset(y: -12)
    }
    .clipped()
  }
}

struct OnboardingView: View {
  let app: AppDelegate
  let state: AppState
  let tour: TourModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @FocusState private var focused: Bool

  static let size = CGSize(width: 760, height: 640)

  var body: some View {
    let t = tour.tour
    ZStack {
      MeadowBackground()
      VStack(spacing: 0) {
        Group {
          stage(t.page)
            .frame(width: 680, height: 340)
            .padding(.top, 44)
          Spacer(minLength: 16)
          PageDots(count: Tour.count, index: t.index) { tour.go(Tour.Page(rawValue: $0)!) }
            .padding(.bottom, 18)
          VStack(spacing: 10) {
            Text(title(t.page)).font(Brand.Font.display).multilineTextAlignment(.center)
            Text(text(t.page)).font(Brand.Font.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
              .lineSpacing(2).frame(maxWidth: 560).fixedSize(horizontal: false, vertical: true)
          }
          .accessibilityElement(children: .combine)
          .id(t.page)
          .transition(reduceMotion ? .opacity : .push(from: tour.forward ? .trailing : .leading).combined(with: .opacity))
        }
        Spacer(minLength: 18)
        // On the folder page the main button is the real grant; "Not Now" moves on (copies then go to Downloads).
        let askFolder = t.page == .folders && state.folders.isEmpty
        Button(askFolder ? "Allow Home Folder…" : t.primaryTitle) { if askFolder { app.grantFolder() } else { primary() } }
          .buttonStyle(BrandButtonStyle(prominent: true, wide: true))
          .keyboardShortcut(.defaultAction)
        HStack(spacing: 18) {
          if !t.isFirst { Button("Back") { withAnimation(Motion.resolve(Motion.morph)) { tour.back() } } }
          if askFolder { Button("Not Now") { primary() } }
          if t.canSkip { Button(t.isFirst ? "Skip Tour" : "Skip to Setup") { withAnimation(Motion.resolve(Motion.morph)) { tour.skip() } } }
        }
        .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
        .frame(height: 34)
        .padding(.bottom, 14)
      }
    }
    .frame(width: Self.size.width, height: Self.size.height)
    .focusable().focusEffectDisabled().focused($focused)
    .onKeyPress(.rightArrow) { if !t.isLast { withAnimation(Motion.resolve(Motion.morph)) { tour.next() } }; return .handled }
    .onKeyPress(.leftArrow) { withAnimation(Motion.resolve(Motion.morph)) { tour.back() }; return .handled }
    .onAppear { focused = true }
    .onChange(of: state.tour.tour.practice) { _, p in
      if case .converted = p { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                                    userInfo: [.announcement: "Nice! The copy is saved.", .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
    }
  }

  private func primary() {
    if tour.tour.isLast { app.closeOnboarding(); return }
    withAnimation(Motion.resolve(Motion.morph)) { tour.next() }
  }

  @ViewBuilder private func stage(_ p: Tour.Page) -> some View {
    Group {
      switch p {
      case .welcome: DemoStage(demo: .welcome)
      case .dragAndTap: DemoStage(demo: .dragAndTap)
      case .tryIt: PracticeStage(app: app, tour: tour)
      case .modes: DemoStage(demo: .modes)
      case .pill: DemoStage(demo: .pill)
      case .shelf: DemoStage(demo: .shelf)
      case .folders: DemoStage(demo: .folders)
      case .key: KeyStage(app: app, state: state)
      case .done: DoneStage(app: app, state: state)
      }
    }
    .id(p)
    .transition(reduceMotion ? .opacity : .push(from: tour.forward ? .trailing : .leading).combined(with: .opacity))
    .environment(\.demoVisible, tour.visible)
  }

  @AppStorage("trigger") private var trigger = Modifier.shift.rawValue
  private var key: String { (Modifier(rawValue: trigger) ?? .shift).symbol }

  func title(_ p: Tour.Page) -> String {
    switch p {
    case .welcome: "Meet Daisywheel."
    case .dragAndTap: "Drag a file, tap \(key)."
    case .tryIt: tour.tour.practice.isDone ? "That's all there is to it." : "Now you try."
    case .modes: "Tab for Tools and Actions."
    case .pill: "Batches, progress and Undo."
    case .shelf: "Shelf, Finder and Shortcuts."
    case .folders: "Save next to your files."
    case .key: "Pick your key."
    case .done: "You're all set."
    }
  }

  func text(_ p: Tour.Page) -> String {
    switch p {
    case .welcome:
      "Convert photos, PDFs, songs and videos right where they are. No app to open, nothing uploaded. Here's a one-minute tour."
    case .dragAndTap:
      "Pick up any file and, while you still hold it, tap \(key) once. A wheel of formats blooms under your pointer. Let go on one."
    case .tryIt:
      tour.tour.practice.isDone
        ? "The copy was saved right next to the photo, and the original wasn't touched. Your real files work exactly the same way."
        : "Drag the photo below, tap \(key) while you hold it, and drop it on JPG. Nothing on your Mac is touched: it's a practice copy."
    case .modes:
      "While the wheel is open, press Tab or scroll to flip to Tools (compress, remove a background, copy text, crop, trim a video, PDF pages, your recipes) and Actions (zip, copy path, AirDrop, show in Finder)."
    case .pill:
      "Drop many files at once. A small pill shows the progress, then Show and Undo. Undo moves the new copies to the Trash; originals are never changed."
    case .shelf:
      "Drop files on the Shelf petal to keep them handy, even after a restart. No drag? Right-click in Finder › Quick Actions › Daisywheel, or use the Shortcuts app. ⌥ on a drop puts the result on the clipboard."
    case .folders:
      state.folders.isEmpty
        ? "Allow your Home folder once and every copy lands beside its original; until then they go to Downloads. macOS may ask once more for the Desktop: click Allow."
        : "Done: copies now land beside their originals. macOS may ask once more the first time you convert on the Desktop or in Documents: click Allow."
    case .key:
      "⇧ works best for most people. If another app also reacts to it during a drag, pick ⌥, ⌃ or ⌘. You can change it any time in Settings."
    case .done:
      "Daisywheel lives in your menu bar and uses no energy until you drag a file. Replay this tour any time from Settings."
    }
  }
}

extension Tour.Practice { var isDone: Bool { if case .converted = self { true } else { false } } }

/// Page dots: the current one stretches into a capsule. Each dot is a button (VoiceOver: "Page 3 of 8").
struct PageDots: View {
  let count: Int, index: Int
  let go: (Int) -> Void
  var body: some View {
    HStack(spacing: 6) {
      ForEach(0..<count, id: \.self) { i in
        Button { go(i) } label: {
          Capsule().fill(i == index ? AnyShapeStyle(Brand.sunGradient) : AnyShapeStyle(Color.primary.opacity(0.18)))
            .frame(width: i == index ? 22 : 7, height: 7)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(i + 1) of \(count)")
        .accessibilityAddTraits(i == index ? .isSelected : [])
      }
    }
    .animation(Motion.resolve(Motion.content), value: index)
  }
}

// MARK: - Stages

/// A rounded "screen" the demos play in: soft sky, two hills, our own art.
struct StageFrame<Content: View>: View {
  @ViewBuilder var content: Content
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let dark = scheme == .dark
    ZStack {
      LinearGradient(colors: dark ? [Color(hex: 0x1D2540), Color(hex: 0x2B2F4A)] : [Color(hex: 0xA9D4FF), Color(hex: 0xE4F1FF)],
                     startPoint: .top, endPoint: .bottom)
      Ellipse().fill(dark ? Color(hex: 0x24382E) : Color(hex: 0xB9E2A8)).frame(width: 760, height: 220).offset(x: -170, y: 210)
      Ellipse().fill(dark ? Color(hex: 0x1E3027) : Color(hex: 0x9CD38D)).frame(width: 640, height: 200).offset(x: 230, y: 230)
      content.environment(\.flatGlass, true)
    }
    .frame(width: 680, height: 340)
    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
    .shadow(color: .black.opacity(dark ? 0.45 : 0.14), radius: 24, y: 10)
  }
}

/// Four keycaps as picture cards; the chosen one is pressed and sun-coloured.
struct KeyPicker: View {
  @Binding var trigger: String
  var compact = false
  var body: some View {
    HStack(spacing: compact ? 6 : 14) {
      ForEach(Modifier.allCases, id: \.rawValue) { m in
        let on = m.rawValue == trigger
        Button { trigger = m.rawValue } label: {
          VStack(spacing: 8) {
            Keycap(symbol: m.symbol, pressed: on, size: compact ? 36 : 56)
            Text(m.name).font(.system(size: compact ? 10.5 : 12, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize()
            if !compact {
              Text(m.hint).font(.system(size: 10.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(width: 104, height: 28, alignment: .top)
            }
          }
          .padding(compact ? 7 : 12)
          .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Brand.paper.opacity(on ? 1 : 0.8)))
          .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(on ? Brand.sun : Color.primary.opacity(0.08), lineWidth: on ? 2 : 1))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(m.name) key")
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    .animation(Motion.resolve(Motion.press), value: trigger)
  }
}

extension Modifier {
  var hint: String {
    switch self {
    case .shift: "Recommended"
    case .option: "Good if ⇧ clashes"
    case .control: "Good if ⇧ clashes"
    case .command: "Finder also uses it to move"
    }
  }
}

