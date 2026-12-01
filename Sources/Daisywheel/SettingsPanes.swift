import AppKit
import DaisywheelCore
import SwiftUI

/// A row: label (+ optional ⓘ) on the left, control on the right (same as SettingsView's private Row).
struct SettingRow<Control: View>: View {
  let title: String
  var info: String?
  @ViewBuilder var control: Control
  var body: some View {
    LabeledContent {
      control.labelsHidden().fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
    } label: {
      HStack(spacing: 5) {
        Text(title)
        if let info { InfoButton(text: info) }
      }
    }
  }
}

/// A short "how it works" line with a coloured glyph, used at the top of the new pages.
struct NoteRow: View {
  let symbol: String
  var color: Color = Brand.leaf
  let text: String
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: symbol).foregroundStyle(color).font(.title3).frame(width: 24)
      Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}

// MARK: - Shelf and Actions

struct ShelfPane: View {
  let app: AppDelegate
  let shelf: ShelfModel
  @AppStorage("shakeShelf") private var shake = false
  @AppStorage("renameTemplate") private var template = NameTemplate.standard
  @AppStorage("terminalApp") private var terminal = "com.apple.Terminal"

  static let terminals: [(id: String, name: String)] = [("com.apple.Terminal", "Terminal"), ("com.googlecode.iterm2", "iTerm2"),
                                                        ("com.mitchellh.ghostty", "Ghostty"), ("dev.warp.Warp-Stable", "Warp")]

  var body: some View {
    let installed = Self.terminals.filter { $0.id == "com.apple.Terminal" || NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
    Form {
      Section {
        NoteRow(symbol: "tray.full.fill", color: Brand.sunText,
                text: "Drop files on Actions › Shelf to keep them in a small floating tray. Drag them out (one, several or all), or convert them together. Your files never move; the shelf only remembers them, even after a restart.")
        SettingRow(title: "Shelf", info: "Also in the menu bar: Show Shelf. Keys on the shelf: Delete removes, ⌘A selects all, Return converts.") {
          HStack(spacing: 8) {
            Text("\(shelf.items.count) item\(shelf.items.count == 1 ? "" : "s")").foregroundStyle(.secondary)
            Button(app.shelf.isOpen ? "Hide Shelf" : "Show Shelf") { app.shelf.toggle() }
            if !shelf.items.isEmpty { Button("Clear") { app.shelf.clear() } }
          }
        }
        SettingRow(title: "Shake while dragging opens the Shelf", info: "Shake the pointer left and right a few times while you drag a file: the shelf opens next to it, ready for the drop. Off by default (Dropover and Yoink users may already shake).") {
          Toggle("", isOn: $shake).labelsHidden().toggleStyle(SunSwitchStyle())
        }
      }
      Section("Rename") {
        SettingRow(title: "Last rename pattern", info: "Actions › More › Rename asks for the new name each time and offers this pattern as “Last” (it remembers the last one you used). {name} the old name · {w}×{h} picture size · {date} created (2026-11-28) · {n} 1, 2, 3… · {ext} the extension. Undo puts the names back. Works in allowed folders.") {
          TextField("Template", text: $template).frame(width: 220).textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
            .accessibilityLabel("Rename template")
        }
        HStack {
          Menu("Add a Token") {
            ForEach(NameTemplate.tokens, id: \.self) { t in Button(t) { template += t } }
          }
          .fixedSize()
          Spacer()
          Button("Reset") { template = NameTemplate.standard }.buttonStyle(.borderless)
        }
        LabeledContent("Example") {
          Text(NameTemplate.render(template, .init(name: "beach", ext: "jpg", width: 4032, height: 3024, date: Date(), index: 1)) + ".jpg")
            .font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Brand.sunText)
        }
      }
      Section("Terminal") {
        SettingRow(title: "Open folders in", info: "Actions › More › Terminal opens this app at the file's folder. Daisywheel asks it to open the folder, the way Finder does; it never runs commands.") {
          Picker("", selection: $terminal) { ForEach(installed, id: \.id) { Text($0.name).tag($0.id) } }.labelsHidden()
        }
      }
    }
  }
}

// MARK: - Clipboard

struct ClipboardPane: View {
  let app: AppDelegate
  @AppStorage("trigger") private var trigger = Modifier.shift.rawValue

  var body: some View {
    let clipKey = trigger == Modifier.option.rawValue ? "⌃" : "⌥"
    Form {
      Section {
        NoteRow(symbol: "lock.shield.fill",
                text: "Daisywheel reads the clipboard only when you pick Paste As. The first time, macOS may ask whether Daisywheel may paste from another app: choose Allow. Nothing is kept or sent anywhere.")
      }
      Section("Paste as") {
        SettingRow(title: "Keyboard shortcut", info: "Press it anywhere: a small menu at the pointer turns the clipboard into PNG, JPG, PDF or text (text is read from pictures on this Mac). Then paste with ⌘V. Also in the menu bar: Paste As. No permission needed.") {
          ShortcutRecorder(app: app)
        }
        HStack(spacing: 8) {
          Text("Try it now:").foregroundStyle(.secondary)
          ForEach(ClipTarget.allCases, id: \.self) { t in
            Button(t.label) { app.clipboard.paste(as: t) }.buttonStyle(BrandButtonStyle(small: true))
              .disabled(!ClipboardConvert.targets(for: app.clipboard.content).contains(t))
              .accessibilityLabel("Turn the clipboard into \(t.label)")
          }
        }
      }
      Section("Drop to the clipboard") {
        HStack(spacing: 10) {
          Keycap(symbol: clipKey, pressed: true, size: 30)
          Text("Hold \(clipKey) as you drop on a petal: the result goes to the clipboard instead of a file next to the original. Paste it straight into a chat or an email.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
      }
    }
  }
}

/// Settings › Clipboard: press the keys you want. Any key with ⌘, ⌃ or ⌥ (⇧ optional); Esc cancels,
/// ⌫ turns the shortcut off, Reset brings back ⌃⌥V. Saved at once; ClipboardService re-registers it live.
struct ShortcutRecorder: View {
  let app: AppDelegate
  @AppStorage("clipboardHotkey") private var stored = KeyCombo.pasteAsDefault.stored
  @State private var listening = false
  @State private var monitor: Any?
  @State private var message: String?
  @MainActor static var recording = false // applyPrefs leaves the hotkey off while true

  private var combo: KeyCombo? { KeyCombo.load(stored) }

  var body: some View {
    VStack(alignment: .trailing, spacing: 5) {
      HStack(spacing: 6) {
        Text(listening ? "Press keys…" : combo?.display ?? "Off")
          .font(.system(size: 13, weight: .semibold, design: .rounded)).monospaced()
          .padding(.horizontal, 10).frame(minWidth: 84, minHeight: 24)
          .background(RoundedRectangle(cornerRadius: 6).strokeBorder(listening ? Brand.amber : Color.secondary.opacity(0.5), lineWidth: listening ? 2 : 1))
          .accessibilityLabel(listening ? "Recording. Press the new shortcut; Escape cancels, Delete turns it off." : "Paste As shortcut: \(combo?.spoken ?? "off")")
        Button(listening ? "Cancel" : "Record Shortcut…") { listening ? stop() : start() }
          .buttonStyle(BrandButtonStyle(prominent: !listening, small: true))
        Button("Reset") { save(KeyCombo.pasteAsDefault) }
          .buttonStyle(BrandButtonStyle(small: true)).disabled(combo == KeyCombo.pasteAsDefault && !listening)
          .accessibilityLabel("Reset to Control Option V")
      }
      if let message {
        Label(message, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.secondary)
          .symbolRenderingMode(.multicolor).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 300, alignment: .trailing)
      } else if listening {
        Text("Esc cancels · ⌫ turns it off").font(.caption).foregroundStyle(.secondary)
      }
    }
    .onDisappear { if listening { stop() } }
  }

  private func start() {
    message = nil
    listening = true
    Self.recording = true
    app.clipboard.suspend() // so the current keys reach us instead of opening the menu
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
      MainActor.assumeIsolated { key(e) }
      return nil
    }
  }

  private func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    listening = false
    Self.recording = false
    app.clipboard.apply(combo) // back to the saved keys (a no-op after save)
  }

  private func key(_ e: NSEvent) {
    let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if e.keyCode == 53, f.isEmpty { message = nil; return stop() } // Esc
    if [51, 117].contains(e.keyCode), f.isEmpty { return save(nil) } // ⌫ / ⌦: no shortcut
    let mods = (f.contains(.command) ? KeyCombo.command : 0) | (f.contains(.shift) ? KeyCombo.shift : 0)
      | (f.contains(.option) ? KeyCombo.option : 0) | (f.contains(.control) ? KeyCombo.control : 0)
    guard let c = KeyCombo(keyCode: e.keyCode, modifiers: mods, key: e.charactersIgnoringModifiers ?? "?") else {
      message = "Include ⌘, ⌃ or ⌥ (with ⇧ if you like), then a key."
      return
    }
    save(c)
  }

  private func save(_ c: KeyCombo?) {
    if listening { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; listening = false; Self.recording = false }
    stored = c?.stored ?? KeyCombo.off
    if !app.clipboard.apply(c), let c {
      message = "macOS didn't accept \(c.display): another app may already use it. Try other keys."
    } else {
      message = c?.conflict
    }
  }
}

// MARK: - Watch folders

struct WatchPane: View {
  let app: AppDelegate
  let watch: WatchService

  var body: some View {
    Form {
      Section {
        NoteRow(symbol: "leaf.fill",
                text: "When a new file arrives in a watched folder, Daisywheel saves a converted copy next to it. The original stays. Nothing runs until a file arrives, so a watch costs no energy while you wait.")
      }
      Section("Watching") {
        if watch.rules.isEmpty {
          Label("No folder is watched (off by default)", systemImage: "eye.slash").foregroundStyle(.secondary)
        }
        ForEach(watch.rules) { r in
          HStack(spacing: 10) {
            Image(systemName: "folder.fill").foregroundStyle(Color(hex: 0x2F74E8))
            VStack(alignment: .leading, spacing: 1) {
              Text(r.preset.title).font(.system(size: 13, weight: .semibold))
              Text(URL(fileURLWithPath: r.path).lastPathComponent + " · " + r.path).font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { r.enabled }, set: { watch.setEnabled(r.id, $0) }))
              .labelsHidden().toggleStyle(SunSwitchStyle()).accessibilityLabel("Watch \(URL(fileURLWithPath: r.path).lastPathComponent)")
            Button { watch.remove(r.id) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
              .buttonStyle(.borderless).accessibilityLabel("Stop watching \(URL(fileURLWithPath: r.path).lastPathComponent)")
          }
        }
        Menu("Add Watch Folder…") {
          ForEach(WatchPreset.allCases, id: \.self) { p in
            Button("\(p.title): \(p.detail)") { add(p) }
          }
        }
        .fixedSize()
      }
    }
  }

  private func add(_ p: WatchPreset) {
    let open = NSOpenPanel()
    open.canChooseDirectories = true; open.canChooseFiles = false; open.allowsMultipleSelection = false
    open.prompt = "Watch"
    open.message = "\(p.title): choose the folder to watch. \(p.detail)"
    open.directoryURL = Output.realHome.appendingPathComponent(p == .screenshotsToJPG ? "Desktop" : "Downloads", isDirectory: true)
    NSApp.activate()
    guard open.runModal() == .OK, let url = open.url else { return }
    try? watch.add(url, preset: p)
  }
}

// MARK: - Finder and Shortcuts

struct ShortcutsPane: View {
  static let services = ["Open in Daisywheel", "Convert to JPG", "Convert to PDF", "Compress", "Fit Under 5 MB", "Zip", "Add to Shelf"]
  static let intents = ["Convert Files", "Compress Files", "Fit Files Under a Size", "Zip Files", "Merge into One PDF"]

  var body: some View {
    Form {
      Section("Finder") {
        NoteRow(symbol: "cursorarrow.click.2", color: Color(hex: 0x4F63E6),
                text: "Right-click files › Quick Actions › Daisywheel: the wheel opens at the pointer for those files. Not there? Turn it on in System Settings › General › Login Items & Extensions.")
        SettingRow(title: "Services", info: "Right-click files › Services (or Quick Actions): \(Self.services.joined(separator: ", ")). Each runs at once, without the wheel.") {
          Button("Keyboard Shortcuts…") { open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension") }
        }
        Text("Give “Open in Daisywheel” a shortcut in System Settings › Keyboard › Keyboard Shortcuts › Services, and the wheel opens on Finder's selection with no mouse at all.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Section("With the keyboard") {
        HStack(spacing: 14) {
          key("←", "→", "move"); key("1", "8", "pick"); key("↩", nil, "run"); key("⇥", nil, "next wheel"); key("esc", nil, "close")
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("When the wheel opens from Finder, Services or the Shelf: arrow keys move between petals, number keys 1 to 8 pick one, Return runs it, Tab shows the next wheel, Escape closes. VoiceOver reads each petal.")
      }
      Section("Shortcuts app") {
        SettingRow(title: "Actions", info: "Find them in Shortcuts under Daisywheel. They run on this Mac and hand the new files to the next action.") {
          Button("Open Shortcuts") { if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") { NSWorkspace.shared.open(u) } }
        }
        Text(Self.intents.joined(separator: " · ")).font(.callout)
      }
    }
  }

  private func key(_ a: String, _ b: String?, _ label: String) -> some View {
    VStack(spacing: 5) {
      HStack(spacing: 3) {
        Keycap(symbol: a, size: 28)
        if let b { Text("…").foregroundStyle(.secondary); Keycap(symbol: b, size: 28) }
      }
      Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
    }
  }

  private func open(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
}

// MARK: - Uninstall

struct UninstallSheet: View {
  let app: AppDelegate
  @Binding var shown: Bool
  @State private var removeData = true

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        AppIconView().frame(width: 48, height: 48)
        Text("Uninstall Daisywheel?").font(.system(size: 17, weight: .bold))
      }
      VStack(alignment: .leading, spacing: 6) {
        Label("Removes the login item", systemImage: "power")
        Label("Forgets folder permissions, the Shelf and watch folders", systemImage: "folder.badge.minus")
        Label("Clears every setting, then quits", systemImage: "gearshape")
      }
      .font(.callout)
      Toggle("Also delete Daisywheel's own data (practice photo, clipboard copies)", isOn: $removeData).toggleStyle(.checkbox)
      Text("Your files and converted copies stay. Finder then shows Daisywheel: drag it to the Trash to finish.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel") { shown = false }.keyboardShortcut(.cancelAction)
        Button("Uninstall and Quit", role: .destructive) { app.uninstall(removeData: removeData) }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(20).frame(width: 440)
  }
}
