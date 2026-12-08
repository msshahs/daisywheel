import Foundation

/// Tools wheel. Compress presets, "fit under" targets, metadata and PDF page tools.
public enum ToolID: String, CaseIterable, Codable, Sendable {
  case smaller, smallest, share, fit1, fit2, fit5, fit10, fit25
  case stripLocation, stripMetadata
  case merge, split, rotate
  // Editors (a small window with a preview opens after the drop) and one-drop edits.
  case removeBackground, copyText, resize, crop, turn, redact, annotate, background
  case organize, extract
  case trim, speed, mute, snapshot
  case normalize, channels

  public static let presets: [ToolID] = [.smaller, .smallest]
  public static let fits: [ToolID] = [.fit1, .fit2, .fit5, .fit10, .fit25]

  /// "Fit under" target in bytes (1 MB = 1,000,000 bytes, as Finder and mail apps count).
  public var target: Int64? {
    switch self { case .fit1: 1_000_000; case .fit2: 2_000_000; case .fit5: 5_000_000; case .fit10: 10_000_000; case .fit25: 25_000_000; default: nil }
  }
  public var isCompress: Bool { [.smaller, .smallest, .share].contains(self) || target != nil }
  /// Opens an editor after the drop; the others run at once.
  public var opensEditor: Bool { [.resize, .crop, .turn, .redact, .annotate, .background, .organize, .extract, .trim, .speed, .snapshot].contains(self) }
  /// Page and time editors work on one file at a time.
  public var oneFile: Bool { [.organize, .extract, .trim, .snapshot].contains(self) }

  public var label: String {
    switch self {
    case .smaller: "Compress"; case .smallest: "Smallest"; case .share: "1080p" // was "Share", but it shares nothing
    case .stripLocation: "No Location"; case .stripMetadata: "No Metadata"
    case .merge: "Merge"; case .split: "Split"; case .rotate: "Rotate"
    case .removeBackground: "Remove BG"; case .copyText: "Copy Text"; case .resize: "Resize"; case .crop: "Crop"; case .turn: "Rotate"
    case .redact: "Redact"; case .annotate: "Annotate"; case .background: "Background"; case .organize: "Organize"; case .extract: "Extract"
    case .trim: "Trim"; case .speed: "Speed"; case .mute: "Mute"; case .snapshot: "Snapshot"; case .normalize: "Normalize"; case .channels: "Channels"
    default: "Under \(target! / 1_000_000) MB"
    }
  }
  public var symbol: String {
    switch self {
    case .smaller: "arrow.down.right.and.arrow.up.left"; case .smallest: "arrow.down.forward.and.arrow.up.backward.square"
    case .share: "film"; case .stripLocation: "location.slash"; case .stripMetadata: "eye.slash"
    case .merge: "doc.on.doc"; case .split: "square.split.2x1"; case .rotate: "rotate.right"
    case .removeBackground: "person.and.background.dotted"; case .copyText: "text.viewfinder"; case .resize: "arrow.up.left.and.arrow.down.right"
    case .crop: "crop"; case .turn: "rotate.left"; case .redact: "rectangle.dashed"; case .annotate: "pencil.tip.crop.circle"
    case .background: "square.on.square"; case .organize: "square.grid.2x2"; case .extract: "arrow.up.doc"
    case .trim: "timeline.selection"; case .speed: "gauge.with.dots.needle.67percent"; case .mute: "speaker.slash"; case .snapshot: "camera"
    case .normalize: "speaker.wave.2"; case .channels: "headphones"
    default: target == 25_000_000 ? "envelope" : "scalemass"
    }
  }
  public var spoken: String {
    switch self {
    case .smaller: "Compress, smaller copy"; case .smallest: "Compress, smallest copy"; case .share: "1080p for sharing, a smaller copy to send"
    case .stripLocation: "Remove location"; case .stripMetadata: "Remove all metadata"
    case .merge: "Merge into one PDF"; case .split: "Split into single pages"; case .rotate: "Rotate all pages 90 degrees"
    case .removeBackground: "Remove the background"; case .copyText: "Copy the text in the picture"; case .resize: "Resize, opens an editor"
    case .crop: "Crop, opens an editor"; case .turn: "Rotate or flip, opens an editor"; case .redact: "Redact faces and text, opens an editor"
    case .annotate: "Annotate, opens an editor"; case .background: "Add a background colour, opens an editor"
    case .organize: "Reorder or delete pages, opens an editor"; case .extract: "Extract pages, opens an editor"
    case .trim: "Trim, opens an editor"; case .speed: "Change speed, opens an editor"; case .mute: "Remove the sound"
    case .snapshot: "Save a frame as a picture, opens an editor"; case .normalize: "Even out loudness to podcast level"
    case .channels: "Switch between mono and stereo"
    default: "Fit under \(target! / 1_000_000) megabytes"
    }
  }
  /// Suffix for the output name: "photo (compressed).jpg", "photo-no-location.jpg".
  public var suffix: String {
    switch self {
    case .stripLocation: "-no-location"; case .stripMetadata: "-no-metadata"
    case .merge: " (merged)"; case .split: " pages"; case .rotate: " (rotated)"
    case .removeBackground: " (no background)"; case .snapshot: " (frame)"; case .copyText: " (text)"
    default: isCompress ? " (compressed)" : " (edited)"
    }
  }

  /// Every tool for one source kind, in default order. Merge needs 2+ files (the planner decides).
  public static func all(for kind: MediaKind) -> [ToolID] {
    switch kind {
    case .image: presets + fits + [.removeBackground, .copyText, .resize, .crop, .redact, .turn, .annotate, .background, .stripLocation, .stripMetadata, .merge]
    // No GIF tools: ImageIO can't copy a GIF losslessly (No Location/No Metadata always failed) and GIF has no EXIF or GPS.
    case .pdf: presets + [.fit5, .fit10, .fit25, .merge, .split, .rotate, .organize, .extract]
    case .video: [.smaller, .share, .trim, .crop, .speed, .mute, .snapshot]
    case .audio: [.trim, .normalize, .channels]
    default: []
    }
  }
}

public enum ActionID: String, CaseIterable, Sendable {
  case copyPath, copy, zip, unzip, shelf, reveal, airDrop, moveTo, copyTo, rename, terminal
  public var label: String {
    switch self {
    case .zip: "Zip"; case .unzip: "Unzip"; case .shelf: "Shelf"
    case .copyPath: "Copy Path"; case .copy: "Copy"; case .reveal: "Show"; case .airDrop: "AirDrop"
    case .moveTo: "Move to…"; case .copyTo: "Copy to…"; case .rename: "Rename"; case .terminal: "Terminal"
    }
  }
  public var symbol: String {
    switch self {
    case .zip: "doc.zipper"; case .unzip: "arrow.up.bin"; case .shelf: "tray.full"
    case .copyPath: "link"; case .copy: "doc.on.doc"; case .reveal: "folder"; case .airDrop: "airplayaudio"
    case .moveTo: "folder.badge.plus"; case .copyTo: "plus.rectangle.on.folder"; case .rename: "character.cursor.ibeam"; case .terminal: "terminal"
    }
  }
  public var spoken: String {
    switch self {
    case .zip: "Zip into one archive"; case .unzip: "Unzip into a folder"; case .shelf: "Put on the Shelf"
    case .copyPath: "Copy path"; case .copy: "Copy file"; case .reveal: "Show in Finder"; case .airDrop: "Send with AirDrop"
    case .moveTo: "Move to a folder"; case .copyTo: "Copy to a folder"; case .rename: "Rename: you pick the name"; case .terminal: "Open Terminal here"
    }
  }
}

public enum WheelItem: Equatable, Sendable {
  case convert(OutputID)
  case tool(ToolID)
  case action(ActionID)
  case recipe(Recipe) // a saved chain of steps, one petal (Settings › Recipes)
  case more   // opens the next ring
  case back   // returns to the one before

  public var label: String {
    switch self {
    case .convert(let o): o.label; case .tool(let t): t.label; case .action(let a): a.label; case .recipe(let r): r.name
    case .more: "More…"; case .back: "Back"
    }
  }
}

public enum WheelKind: String, Sendable { case convert, tools, actions
  public var title: String { self == .convert ? "Convert" : self == .tools ? "Tools" : "Actions" }
}

/// One wheel. `items` holds at most 8; `overflow` holds what didn't fit (shown after "More…"), and `deeper` the rings
/// after that when the second ring is full too (each ends with More… + Back, the last with Back).
public struct WheelPage: Equatable, Sendable {
  public var kind: WheelKind
  public var items: [WheelItem]
  public var overflow: [WheelItem]
  public var dimmed: Set<OutputID> // the files' own format: shown, but you can't drop on it
  public var deeper: [[WheelItem]] = []

  /// Ring 0 = items, 1 = overflow, 2… = deeper.
  public func ring(_ r: Int) -> [WheelItem] { r == 0 ? items : r == 1 ? overflow : deeper.indices.contains(r - 2) ? deeper[r - 2] : [] }
  public var rings: Int { overflow.isEmpty ? 1 : 2 + deeper.count }
  public var all: [WheelItem] { (0..<rings).flatMap(ring).filter { $0 != .more && $0 != .back } }
}

/// Local use counts per source kind, for smart ordering. Never leaves the Mac.
public struct UsageCounts: Sendable, Equatable {
  public var counts: [String: Int]
  public init(_ counts: [String: Int] = [:]) { self.counts = counts }
  static func key(_ kind: MediaKind, _ o: OutputID) -> String { kind.rawValue + "." + o.rawValue }
  public func count(_ kind: MediaKind, _ o: OutputID) -> Int { counts[Self.key(kind, o)] ?? 0 }
  public mutating func record(_ kind: MediaKind, _ o: OutputID) { counts[Self.key(kind, o), default: 0] += 1 }
}

public enum WheelPlanner {
  public static let maxPetals = 8

  /// Outputs every dropped kind can reach, in smart order. Mixed kinds keep only the shared ones.
  /// `order`: the user's own order per kind (Settings › Formats); it replaces the default order, usage still sorts first.
  public static func sharedOutputs(kinds: [MediaKind], caps: Capabilities, hidden: Set<OutputID> = [], usage: UsageCounts = .init(),
                                   order: [MediaKind: [OutputID]] = [:]) -> [OutputID] {
    guard let first = kinds.first else { return [] }
    let unique = Array(Set(kinds))
    var list = Catalog.ordered(first, custom: order[first] ?? []).filter { o in
      caps.available(o) && !hidden.contains(o) && unique.allSatisfy { Catalog.op(o, for: $0) != nil }
    }
    // Most-used first; ties keep the default order. Computed at open, so it never shuffles during one.
    let rank = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1, $0) })
    let uses = { (o: OutputID) in unique.map { usage.count($0, o) }.reduce(0, +) }
    list.sort { a, b in uses(a) != uses(b) ? uses(a) > uses(b) : rank[a]! < rank[b]! }
    return list
  }

  /// The wheels for one drag, in Tab order. Empty wheels are left out, so the wheel is never empty:
  /// a mix with no shared format, or a folder, opens straight on Actions.
  public static func pages(kinds: [MediaKind], own: [OutputID?], caps: Capabilities,
                           hidden: Set<OutputID> = [], usage: UsageCounts = .init(),
                           order: [MediaKind: [OutputID]] = [:], compress: ToolID = .smaller, fit: ToolID = .fit5,
                           recipes: [Recipe] = []) -> [WheelPage] {
    var pages: [WheelPage] = []
    let outputs = sharedOutputs(kinds: kinds, caps: caps, hidden: hidden, usage: usage, order: order)
    if !outputs.isEmpty {
      // Dim the own format only when every file already is it ("PNG + JPG → PNG" still makes sense).
      let owns = Set(own.compactMap { $0 })
      let dimmed: Set<OutputID> = owns.count == 1 && own.allSatisfy({ $0 != nil }) ? owns : []
      pages.append(paged(.convert, outputs.map { .convert($0) }, dimmed: dimmed))
    }
    let (main, more) = tools(kinds: kinds, compress: compress, fit: fit)
    // Recipes open the second ring ("More…"), or the first when there are no tools.
    let mine = recipes.filter { r in !kinds.isEmpty && kinds.allSatisfy(r.applies) }.map { WheelItem.recipe($0) }
    let line = main.map { WheelItem.tool($0) } + mine + more.map { .tool($0) }
    let n = main.isEmpty ? maxPetals - 1 : main.count
    if !line.isEmpty { pages.append(ringed(.tools, Array(line.prefix(n)), Array(line.dropFirst(n)))) }
    // Zip for anything, on the top petal; a drop of only .zip files gets Unzip there instead (zipping a zip helps nobody).
    let archives = !kinds.isEmpty && kinds.allSatisfy { $0 == .archive }
    pages.append(paged(.actions, actions(archives: archives).map { .action($0) }, dimmed: []))
    return pages
  }

  /// Actions ring: Zip (or Unzip) on the top petal, the Shelf next to it; Copy to, Rename and Terminal under More….
  public static func actions(archives: Bool, folder: Bool = false) -> [ActionID] {
    [archives ? .unzip : .zip, .shelf, .copyPath, .copy, .reveal, .airDrop, .moveTo, .copyTo] + (folder ? [] : [.rename]) + [.terminal]
  }

  /// Tools every dropped kind supports, split into the first ring and the "More…" ring.
  /// First ring: the default compress preset and "fit under" target, then the metadata / PDF tools.
  /// More…: the other preset and the other targets.
  public static func tools(kinds: [MediaKind], compress: ToolID = .smaller, fit: ToolID = .fit5) -> (main: [ToolID], more: [ToolID]) {
    guard let first = kinds.first else { return ([], []) }
    let unique = Set(kinds)
    var all = ToolID.all(for: first).filter { t in unique.allSatisfy { ToolID.all(for: $0).contains(t) } }
    // Merge: 2+ files with at least one PDF (images alone already merge with Convert › PDF).
    if kinds.count < 2 || !unique.contains(.pdf) { all.removeAll { $0 == .merge } }
    if kinds.count > 1 { all.removeAll(where: \.oneFile) }
    if unique.count > 1 { all.removeAll(where: \.opensEditor) } // one editor shows one kind of file
    let fits = all.filter { $0.target != nil }
    let mainFit = fits.contains(fit) ? fit : fits.first { ($0.target ?? 0) >= (fit.target ?? 0) } ?? fits.last
    let mainPreset = all.contains(compress) ? compress : all.first { ToolID.presets.contains($0) }
    let head = all.filter { $0 == mainPreset || $0 == mainFit || !(ToolID.presets.contains($0) || $0.target != nil) }
    let main = Array(head.prefix(maxPetals - 1))
    let more = head.dropFirst(maxPetals - 1) + all.filter { !head.contains($0) }
    return (main, Array(more))
  }

  /// A wheel whose first ring is `first` (≤ 7) and whose rest goes on rings behind More…: a ring that isn't the last
  /// shows 6 items + More… + Back, the last up to 7 + Back.
  public static func ringed(_ kind: WheelKind, _ first: [WheelItem], _ rest: [WheelItem]) -> WheelPage {
    guard !rest.isEmpty else { return WheelPage(kind: kind, items: first, overflow: [], dimmed: []) }
    var rings: [[WheelItem]] = [], left = rest[...]
    while !left.isEmpty {
      if left.count <= maxPetals - 1 { rings.append(Array(left) + [.back]); break }
      rings.append(Array(left.prefix(maxPetals - 2)) + [.more, .back])
      left = left.dropFirst(maxPetals - 2)
    }
    return WheelPage(kind: kind, items: first + [.more], overflow: rings[0], dimmed: [], deeper: Array(rings.dropFirst()))
  }

  public static func paged(_ kind: WheelKind, _ all: [WheelItem], dimmed: Set<OutputID>) -> WheelPage {
    guard all.count > maxPetals else { return WheelPage(kind: kind, items: all, overflow: [], dimmed: dimmed) }
    let head = Array(all.prefix(maxPetals - 1))
    let rest = Array(all.dropFirst(maxPetals - 1).prefix(maxPetals - 1))
    return WheelPage(kind: kind, items: head + [.more], overflow: rest + [.back], dimmed: dimmed)
  }
}
