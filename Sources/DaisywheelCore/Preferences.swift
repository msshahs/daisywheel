import Foundation

/// Every setting, read from and written to one UserDefaults (tests pass their own suite).
/// Defaults: ⇧ trigger, High quality, location kept, sounds and haptics off.
public struct Preferences {
  public let defaults: UserDefaults
  public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

  enum Key: String { case trigger, quality, stripLocation, aacBitrate, gifWidth, hiddenOutputs, usage, haptics, sound, onboarded, opens, order, smartOrder
    case compressPreset, fitTarget, compressAnyFormat, compressStripInfo, pageSize, recipes, redactStyle }

  public var trigger: Modifier {
    get { defaults.string(forKey: Key.trigger.rawValue).flatMap(Modifier.init) ?? .shift }
    nonmutating set { defaults.set(newValue.rawValue, forKey: Key.trigger.rawValue) }
  }
  /// 0.6 Compact · 0.8 Balanced · 0.9 High · 1.0 Maximum.
  public var quality: Double {
    get { defaults.object(forKey: Key.quality.rawValue) as? Double ?? 0.9 }
    nonmutating set { defaults.set(newValue, forKey: Key.quality.rawValue) }
  }
  public var stripLocation: Bool {
    get { defaults.bool(forKey: Key.stripLocation.rawValue) }
    nonmutating set { defaults.set(newValue, forKey: Key.stripLocation.rawValue) }
  }
  public var aacBitrate: Int {
    get { defaults.object(forKey: Key.aacBitrate.rawValue) as? Int ?? 256_000 }
    nonmutating set { defaults.set(newValue, forKey: Key.aacBitrate.rawValue) }
  }
  public var gifWidth: Int {
    get { defaults.object(forKey: Key.gifWidth.rawValue) as? Int ?? 640 }
    nonmutating set { defaults.set(newValue, forKey: Key.gifWidth.rawValue) }
  }
  /// Formats the user never wants to see on the wheel.
  public var hiddenOutputs: Set<OutputID> {
    get { Set((defaults.stringArray(forKey: Key.hiddenOutputs.rawValue) ?? []).compactMap(OutputID.init)) }
    nonmutating set { defaults.set(newValue.map(\.rawValue).sorted(), forKey: Key.hiddenOutputs.rawValue) }
  }
  public var usage: UsageCounts {
    get { UsageCounts(defaults.dictionary(forKey: Key.usage.rawValue) as? [String: Int] ?? [:]) }
    nonmutating set { defaults.set(newValue.counts, forKey: Key.usage.rawValue) }
  }
  /// The user's petal order per source kind (Settings › Formats, drag to reorder). Empty = the default order.
  public var order: [MediaKind: [OutputID]] {
    get {
      let raw = defaults.dictionary(forKey: Key.order.rawValue) as? [String: [String]] ?? [:]
      return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in MediaKind(rawValue: k).map { ($0, v.compactMap(OutputID.init)) } })
    }
    nonmutating set {
      defaults.set(Dictionary(uniqueKeysWithValues: newValue.map { ($0.rawValue, $1.map(\.rawValue)) }), forKey: Key.order.rawValue)
    }
  }
  /// Most-used formats first (on by default). Off: always exactly the user's order.
  public var smartOrder: Bool {
    get { defaults.object(forKey: Key.smartOrder.rawValue) as? Bool ?? true }
    nonmutating set { defaults.set(newValue, forKey: Key.smartOrder.rawValue) }
  }
  /// The Compress petal on the first ring (Settings › Formats): Smaller (default) or Smallest.
  public var compressPreset: ToolID {
    get { defaults.string(forKey: Key.compressPreset.rawValue).flatMap(ToolID.init).flatMap { ToolID.presets.contains($0) ? $0 : nil } ?? .smaller }
    nonmutating set { defaults.set(newValue.rawValue, forKey: Key.compressPreset.rawValue) }
  }
  /// The "Fit under" petal on the first ring: 5 MB by default.
  public var fitTarget: ToolID {
    get { defaults.string(forKey: Key.fitTarget.rawValue).flatMap(ToolID.init).flatMap { $0.target != nil ? $0 : nil } ?? .fit5 }
    nonmutating set { defaults.set(newValue.rawValue, forKey: Key.fitTarget.rawValue) }
  }
  /// Off (default): a compressed PNG stays PNG. On: PNG/TIFF become JPG (or HEIC when transparent), much smaller.
  public var compressAnyFormat: Bool {
    get { defaults.bool(forKey: Key.compressAnyFormat.rawValue) }
    nonmutating set { defaults.set(newValue, forKey: Key.compressAnyFormat.rawValue) }
  }
  /// Remove camera info and location from compressed photos (off: kept, like the original).
  public var compressStripInfo: Bool {
    get { defaults.bool(forKey: Key.compressStripInfo.rawValue) }
    nonmutating set { defaults.set(newValue, forKey: Key.compressStripInfo.rawValue) }
  }
  /// Word → PDF page size: "auto" (the document's own size, else the region's: Letter in the US, A4 elsewhere), "a4", "letter".
  public var pageSize: String {
    get { defaults.string(forKey: Key.pageSize.rawValue) ?? "auto" }
    nonmutating set { defaults.set(newValue, forKey: Key.pageSize.rawValue) }
  }
  /// Saved chains (Settings › Recipes). Never set: one example, "Web JPG" (JPG, 1600 px, no location).
  public var recipes: [Recipe] {
    get { defaults.data(forKey: Key.recipes.rawValue).flatMap { try? JSONDecoder().decode([Recipe].self, from: $0) } ?? [Recipe.webJPG] }
    nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Key.recipes.rawValue) }
  }
  /// Redact: solid black (default, safe for secrets) or blur.
  public var redactStyle: RedactStyle {
    get { defaults.string(forKey: Key.redactStyle.rawValue).flatMap(RedactStyle.init) ?? .black }
    nonmutating set { defaults.set(newValue.rawValue, forKey: Key.redactStyle.rawValue) }
  }
  public var haptics: Bool {
    get { defaults.bool(forKey: Key.haptics.rawValue) }
    nonmutating set { defaults.set(newValue, forKey: Key.haptics.rawValue) }
  }
  public var sound: Bool {
    get { defaults.bool(forKey: Key.sound.rawValue) }
    nonmutating set { defaults.set(newValue, forKey: Key.sound.rawValue) }
  }
  public var onboarded: Bool {
    get { defaults.bool(forKey: Key.onboarded.rawValue) }
    nonmutating set { defaults.set(newValue, forKey: Key.onboarded.rawValue) }
  }
  /// Wheel opens so far; the "Tab: more wheels" hint shows for the first 5.
  public var opens: Int {
    get { defaults.integer(forKey: Key.opens.rawValue) }
    nonmutating set { defaults.set(newValue, forKey: Key.opens.rawValue) }
  }

  public var options: ConvertOptions {
    var o = ConvertOptions()
    o.quality = quality; o.stripLocation = stripLocation; o.aacBitrate = aacBitrate; o.gifWidth = gifWidth
    o.anyFormat = compressAnyFormat; o.stripInfo = compressStripInfo; o.pageSize = pageSize
    return o
  }

  public func resetUsage() { defaults.removeObject(forKey: Key.usage.rawValue) }
  public func resetOrder() { defaults.removeObject(forKey: Key.order.rawValue) }
}

/// Other apps that also react to file drags. Matched by name, so no bundle-ID guesses.
public enum TriggerConflicts {
  public static let known: [(name: String, keys: Set<Modifier>)] = [
    ("Tangerine", [.shift, .command, .control]), // its default wheel keys
    ("Dropover", [.shift]),                      // "shake or ⇧ while dragging"
    ("Yoink", []),                               // shows its shelf on any drag
  ]

  /// Plain-word warnings for running apps that clash with `trigger`.
  public static func warnings(running: [String], trigger: Modifier) -> [String] {
    known.compactMap { app in
      guard running.contains(where: { $0.localizedCaseInsensitiveContains(app.name) }) else { return nil }
      if app.keys.contains(trigger) {
        return "\(app.name) is running and also reacts to \(trigger.symbol) during a drag. If both show up, pick another key."
      }
      return app.keys.isEmpty ? "\(app.name) is running; its shelf may appear during the same drags." : nil
    }
  }
}

public extension Modifier {
  var symbol: String {
    switch self { case .shift: "⇧"; case .control: "⌃"; case .option: "⌥"; case .command: "⌘" }
  }
  var name: String {
    switch self { case .shift: "Shift"; case .control: "Control"; case .option: "Option"; case .command: "Command" }
  }
}
