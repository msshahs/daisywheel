import Foundation

/// A global shortcut for RegisterEventHotKey (the user records their own Paste As key). Pure, so the rules are unit-tested:
/// a virtual key code, Carbon modifier bits, and the key's label as typed (layout-aware, captured when recorded).
public struct KeyCombo: Equatable, Sendable {
  public static let command: UInt32 = 1 << 8, shift: UInt32 = 1 << 9, option: UInt32 = 1 << 11, control: UInt32 = 1 << 12
  public static let pasteAsDefault = KeyCombo(keyCode: 9, modifiers: control | option, key: "V")! // ⌃⌥V (kVK_ANSI_V)

  public let keyCode: UInt16
  public let modifiers: UInt32
  public let key: String

  /// nil unless it has ⌘, ⌃ or ⌥ (⇧ alone would steal typing) and a real key (not a bare modifier).
  public init?(keyCode: UInt16, modifiers: UInt32, key: String) {
    let mods = modifiers & (Self.command | Self.shift | Self.option | Self.control)
    guard mods & (Self.command | Self.option | Self.control) != 0, !Self.modifierKeys.contains(keyCode) else { return nil }
    self.keyCode = keyCode; self.modifiers = mods
    self.key = Self.names[keyCode] ?? key.uppercased()
  }

  /// "⌃⌥⇧⌘V": Apple's order.
  public var display: String {
    [(Self.control, "⌃"), (Self.option, "⌥"), (Self.shift, "⇧"), (Self.command, "⌘")]
      .filter { modifiers & $0.0 != 0 }.map(\.1).joined() + key
  }

  /// Spoken form for VoiceOver: "Control Option V".
  public var spoken: String {
    ([(Self.control, "Control"), (Self.option, "Option"), (Self.shift, "Shift"), (Self.command, "Command")]
      .filter { modifiers & $0.0 != 0 }.map(\.1) + [key]).joined(separator: " ")
  }

  /// Stored as "keyCode,modifiers,key" (a string, so @AppStorage holds it). The older preset values still load.
  public var stored: String { "\(keyCode),\(modifiers),\(key)" }
  public static let off = "off"

  /// nil = no shortcut ("off"); anything unknown or invalid falls back to ⌃⌥V.
  public static func load(_ s: String?) -> KeyCombo? {
    switch s {
    case off: return nil
    case "ctrlOptCmdV": return KeyCombo(keyCode: 9, modifiers: control | option | command, key: "V")
    case "shiftOptV": return KeyCombo(keyCode: 9, modifiers: shift | option, key: "V")
    default:
      let p = (s ?? "").split(separator: ",", maxSplits: 2).map(String.init)
      guard p.count == 3, let code = UInt16(p[0]), let mods = UInt32(p[1]) else { return pasteAsDefault }
      return KeyCombo(keyCode: code, modifiers: mods, key: p[2]) ?? pasteAsDefault
    }
  }

  /// A warning when macOS or nearly every app already uses this combination (RegisterEventHotKey would take it over).
  public var conflict: String? {
    let cmdOnly = modifiers == Self.command, cmdShift = modifiers == Self.command | Self.shift
    if let system = Self.system[display] { return "\(display) is macOS's shortcut for \(system)." }
    if (cmdOnly || cmdShift) && key.count == 1 { return "\(display) is used by most apps (\(cmdOnly ? "File, Edit and View menus" : "menu commands")). Add ⌃ or ⌥." }
    return nil
  }

  static let system: [String: String] = [
    "⌘Space": "Spotlight", "⌃Space": "switching input sources", "⌃⌥Space": "switching input sources", "⌘Tab": "switching apps",
    "⇧⌘3": "screenshots", "⇧⌘4": "screenshots", "⇧⌘5": "screenshots", "⇧⌘6": "Touch Bar screenshots", "⌃⇧⌘3": "screenshots",
    "⌃⇧⌘4": "screenshots", "⌃⌘Q": "Lock Screen", "⌥⌘Esc": "Force Quit", "⌃⌘Space": "Emoji & Symbols", "⌃⌘F": "full screen",
    "⌘`": "switching windows", "⌥⌘D": "hiding the Dock", "⌃↑": "Mission Control", "⌃↓": "App Exposé", "⌃←": "moving between Spaces",
    "⌃→": "moving between Spaces", "⌥⌘Space": "a Finder search window", "⌘H": "Hide", "⌘Q": "Quit", "⌘W": "Close", "⌘M": "Minimise",
  ]

  /// ⌘ ⇧ ⌥ ⌃ fn, Caps Lock: they alone can't be a hotkey's key.
  static let modifierKeys: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
  /// Keys whose typed character is invisible or misleading.
  static let names: [UInt16: String] = [
    49: "Space", 36: "↩", 76: "⌤", 48: "Tab", 53: "Esc", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
    115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
    100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
  ]
}
