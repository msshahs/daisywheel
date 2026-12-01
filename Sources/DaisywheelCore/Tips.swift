import Foundation

/// Gentle tips: now and then one line on the done pill about a feature that is easy to miss.
/// At most one a day, each tip once, and none when switched off (Settings › General). Pure, so the rules are tested.
public enum Tips {
  public static let all: [(id: String, text: String)] = [
    ("optionDrop", "Tip: hold ⌥ as you drop and the result goes to the clipboard."),
    ("tab", "Tip: with the wheel open, press Tab for Tools and Actions."),
    ("pasteAs", "Tip: copied a screenshot? Menu bar › Paste As makes it a JPG, PDF or text."),
    ("folder", "Tip: drop a whole folder to convert everything inside it."),
    ("shelf", "Tip: Actions › Shelf keeps files handy in a floating tray."),
    ("finder", "Tip: in Finder, right-click › Quick Actions › Daisywheel opens the wheel."),
    ("fit", "Tip: Tools › Under 5 MB makes a copy small enough for email."),
    ("watch", "Tip: Watch Folders can turn new screenshots into JPGs on their own."),
    ("discover", "Tip: menu bar › Discover shows everything else Daisywheel can do."),
  ]

  public static func next(enabled: Bool, shown: [String], last: Date?, now: Date) -> (id: String, text: String)? {
    guard enabled, last.map({ now.timeIntervalSince($0) >= 86_400 }) ?? true else { return nil }
    return all.first { !shown.contains($0.id) }
  }

  /// Picks today's tip (if any) and records it as shown.
  public static func take(_ d: UserDefaults = .standard, now: Date = Date()) -> String? {
    let shown = d.stringArray(forKey: "tipsShown") ?? []
    guard let tip = next(enabled: d.object(forKey: "tips") as? Bool ?? true, shown: shown, last: d.object(forKey: "tipLast") as? Date, now: now)
    else { return nil }
    d.set(shown + [tip.id], forKey: "tipsShown")
    d.set(now, forKey: "tipLast")
    return tip.text
  }
}
