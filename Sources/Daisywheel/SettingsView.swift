import AppKit
import DaisywheelCore
import ServiceManagement
import SwiftUI

/// Settings: a sidebar with coloured icons and search; each page opens with an icon, a title and one sentence.
/// Changes apply at once; no Save button.
struct SettingsView: View {
  let app: AppDelegate
  let state: AppState
  let prefs: Preferences
  @State var page: SettingsPage = .general
  @State private var query = ""

  var body: some View {
    HStack(spacing: 0) {
      Sidebar(page: $page, query: $query)
        .frame(width: 210)
      Divider()
      VStack(spacing: 0) {
        PageHeader(page: page).padding(.horizontal, 28).padding(.top, 26).padding(.bottom, 4)
        Group {
          switch page {
          case .general: GeneralPane(app: app, state: state)
          case .discover: DiscoverPane(app: app, state: state)
          case .wheel: WheelPane(app: app, state: state, prefs: prefs)
          case .formats: FormatsPane(state: state, prefs: prefs)
          case .recipes: RecipesPane(prefs: prefs)
          case .shelf: ShelfPane(app: app, shelf: app.shelf.model)
          case .clipboard: ClipboardPane(app: app)
          case .watch: WatchPane(app: app, watch: app.watch)
          case .shortcuts: ShortcutsPane()
          case .folders: FoldersPane(app: app, state: state)
          case .about: AboutPane(app: app, state: state)
          }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .frame(width: 780, height: 580)
    .background(Color(nsColor: .windowBackgroundColor))
    .onAppear { take() }
    .onChange(of: state.pageRequest) { take() }
  }

  /// Menu bar › Discover… and the Discover cards' "Try it" open a page in this window.
  private func take() { if let p = state.pageRequest { page = p; state.pageRequest = nil } }
}

enum SettingsPage: String, CaseIterable, Identifiable {
  case general, discover, wheel, formats, recipes, shelf, clipboard, watch, shortcuts, folders, about
  var id: String { rawValue }
  var title: String {
    switch self {
    case .general: "General"; case .discover: "Discover"; case .wheel: "Wheel"; case .formats: "Formats"; case .recipes: "Recipes"; case .folders: "Folders"; case .about: "About"
    case .shelf: "Shelf and Actions"; case .clipboard: "Clipboard"; case .watch: "Watch Folders"; case .shortcuts: "Shortcuts"
    }
  }
  var symbol: String {
    switch self {
    case .general: "gearshape.fill"; case .discover: "sparkles"; case .wheel: "camera.macro"; case .formats: "photo.stack.fill"; case .recipes: "list.bullet.rectangle.fill"
    case .folders: "folder.fill"; case .about: "info.circle.fill"
    case .shelf: "tray.full.fill"; case .clipboard: "doc.on.clipboard.fill"; case .watch: "eye.fill"; case .shortcuts: "square.stack.3d.up.fill"
    }
  }
  var colors: [Color] {
    switch self {
    case .general: [Color(hex: 0x9AA0AA), Color(hex: 0x6C727C)]
    case .discover: [Color(hex: 0xFFD45A), Color(hex: 0xE0457B)]
    case .wheel: [Color(hex: 0xFFC83D), Color(hex: 0xF08F12)]
    case .formats: [Color(hex: 0x3FD0C2), Color(hex: 0x14968C)]
    case .recipes: [Color(hex: 0xC79BFF), Color(hex: 0xE0457B)]
    case .folders: [Color(hex: 0x5AA8FF), Color(hex: 0x2F6FE0)]
    case .about: [Color(hex: 0xB28BFF), Color(hex: 0x7A52E6)]
    case .shelf: [Color(hex: 0xFFB25C), Color(hex: 0xE8731E)]
    case .clipboard: [Color(hex: 0x7ED67E), Color(hex: 0x2F9E58)]
    case .watch: [Color(hex: 0xFF8FB0), Color(hex: 0xE0457B)]
    case .shortcuts: [Color(hex: 0x8FA8FF), Color(hex: 0x4F63E6)]
    }
  }
  var blurb: String {
    switch self {
    case .general: "Start at login, feedback, tips and the getting-started tour."
    case .discover: "Things Daisywheel can do that are easy to miss. Hover a card to play it."
    case .wheel: "Choose the key that opens the wheel and see how it will look."
    case .formats: "Pick which formats appear, how good the copies are, and how Compress works."
    case .recipes: "Save a few steps as one petal: convert, resize and tidy up in one drop."
    case .folders: "Folders where copies are saved right next to the originals."
    case .about: "Version, privacy, energy use, the open-source licence and Uninstall."
    case .shelf: "A floating tray for files you're working with, plus Rename and Terminal."
    case .clipboard: "Turn a copied picture, PDF or text into another format, then paste."
    case .watch: "Convert new files in a folder on their own. Off until you add one."
    case .shortcuts: "Use Daisywheel without dragging: Finder, Services, Shortcuts and the keyboard."
    }
  }
  /// Words the sidebar search matches, so "shift", "quality" or "privacy" find their page.
  var keywords: String {
    switch self {
    case .general: "login startup haptic sound tour replay quit getting started tips"
    case .discover: "discover features tips learn what can help how"
    case .wheel: "key shift option control command trigger tab scroll preview clash tangerine dropover"
    case .recipes: "recipe chain steps preset workflow resize convert combine second ring"
    case .formats: "quality jpg png heic pdf audio video gif bitrate order reorder hide location compress fit under size email tools word docx page a4 letter zip"
    case .folders: "home permission allow downloads desktop documents grant"
    case .about: "version privacy network energy battery licence license github source uninstall remove delete"
    case .shelf: "shelf float stack tray shake rename template terminal iterm ghostty move copy"
    case .clipboard: "clipboard paste png jpg pdf text ocr hotkey shortcut option"
    case .watch: "watch folder screenshots heic downloads automatic auto convert"
    case .shortcuts: "finder quick action services shortcuts automation keyboard voiceover arrows intents"
    }
  }
}

private struct Sidebar: View {
  @Binding var page: SettingsPage
  @Binding var query: String
  var body: some View {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    let shown = SettingsPage.allCases.filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.keywords.contains(q) }
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Search", text: $query).textFieldStyle(.plain)
          .onSubmit { if let f = shown.first { page = f } }
      }
      .font(.system(size: 12.5))
      .padding(.horizontal, 8).frame(height: 28)
      .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
      .padding(.bottom, 10)
      ForEach(shown) { p in
        Button { page = p } label: {
          HStack(spacing: 9) {
            SquircleIcon(symbol: p.symbol, colors: p.colors, size: 22)
            Text(p.title).font(.system(size: 13, weight: page == p ? .semibold : .regular))
            Spacer()
          }
          .padding(.horizontal, 8).frame(height: 32)
          .background(RoundedRectangle(cornerRadius: 8).fill(page == p ? Color.primary.opacity(0.09) : .clear))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(page == p ? .isSelected : [])
      }
      if shown.isEmpty { Text("No matches").font(.callout).foregroundStyle(.secondary).padding(8) }
      Spacer()
      HStack(spacing: 6) {
        DaisyMark(petals: 10).frame(width: 16, height: 16)
        Text("Daisywheel").font(Brand.Font.wordmark)
      }
      .foregroundStyle(.secondary).padding(.leading, 6)
    }
    .padding(.horizontal, 12).padding(.top, 40).padding(.bottom, 14)
    .frame(maxHeight: .infinity)
    .background(Color.primary.opacity(0.035))
  }
}

private struct PageHeader: View {
  let page: SettingsPage
  var body: some View {
    HStack(spacing: 14) {
      SquircleIcon(symbol: page.symbol, colors: page.colors, size: 52)
      VStack(alignment: .leading, spacing: 3) {
        Text(page.title).font(.system(size: 22, weight: .bold))
        Text(page.blurb).font(.system(size: 13)).foregroundStyle(.secondary)
      }
      Spacer()
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}

/// A row: label (+ optional ⓘ) on the left, control on the right.
private struct Row<Control: View>: View {
  let title: String
  var info: String?
  @ViewBuilder var control: Control
  var body: some View {
    LabeledContent {
      // Every control hugs the trailing edge: empty Picker labels used to reserve space and push menus inward.
      control.labelsHidden().fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
    } label: {
      HStack(spacing: 5) {
        Text(title)
        if let info { InfoButton(text: info) }
      }
    }
  }
}

struct LaunchAtLoginRow: View {
  let app: AppDelegate
  let state: AppState
  var body: some View {
    Row(title: "Open at login", info: "Starts Daisywheel when you log in, so the wheel is ready. Off by default. Uses no energy while idle.") {
      Toggle("", isOn: Binding(get: { state.loginStatus == .enabled || state.loginStatus == .requiresApproval },
                               set: { app.setLaunchAtLogin($0) }))
        .labelsHidden().toggleStyle(SunSwitchStyle())
    }
    if state.loginStatus == .requiresApproval {
      HStack {
        Text("Allow Daisywheel in Login Items to finish.").foregroundStyle(.secondary)
        Spacer()
        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
      }
    }
    if let e = state.loginError { Text(e).foregroundStyle(Brand.amber) }
  }
}

struct GeneralPane: View {
  let app: AppDelegate
  let state: AppState
  @AppStorage("haptics") private var haptics = false
  @AppStorage("sound") private var sound = false
  @AppStorage("showMenuBarIcon") private var showIcon = true
  @AppStorage("tips") private var tips = true

  var body: some View {
    Form {
      Section("Startup") { LaunchAtLoginRow(app: app, state: state) }
      Section("Menu bar") {
        Row(title: "Show Daisywheel in the menu bar", info: "Hide the flower if your menu bar is crowded. The wheel keeps working. To get back here, open Daisywheel again from Applications or Spotlight.") {
          Toggle("", isOn: $showIcon).labelsHidden().toggleStyle(SunSwitchStyle())
        }
        if !showIcon {
          Text("Hidden. Open Daisywheel from Applications or Spotlight to see these settings again.")
            .font(.callout).foregroundStyle(.secondary)
        }
      }
      Section("Feedback") {
        Row(title: "Haptic tap on a trackpad", info: "A light tap when your pointer moves onto a petal or the wheel flips. Off by default.") {
          Toggle("", isOn: $haptics).labelsHidden().toggleStyle(SunSwitchStyle())
        }
        Row(title: "Tips on the pill", info: "Now and then, one short line on the done pill about something Daisywheel can do. At most once a day, never the same tip twice.") {
          Toggle("", isOn: $tips).labelsHidden().toggleStyle(SunSwitchStyle())
        }
        Row(title: "Sound when a conversion finishes", info: "A soft chime when copies are saved, a low tone if something failed. Off by default.") {
          Toggle("", isOn: $sound).labelsHidden().toggleStyle(SunSwitchStyle())
        }
      }
      Section("Help") {
        Row(title: "Getting-started tour", info: "The nine-page tour with the live practice. Your settings stay as they are.") {
          Button("Replay Tour") { app.showOnboarding() }
        }
        Row(title: "Quit Daisywheel", info: "The wheel stops until you open the app again. Opening it again shows these settings.") {
          Button("Quit") { NSApp.terminate(nil) }
        }
      }
    }
  }
}

struct WheelPane: View {
  let app: AppDelegate
  let state: AppState
  let prefs: Preferences
  @AppStorage("trigger") private var trigger = Modifier.shift.rawValue
  @State private var preview: MediaKind = .image

  var body: some View {
    let key = Modifier(rawValue: trigger) ?? .shift
    Form {
      Section {
        HStack(spacing: 18) {
          WheelFace(model: .demo(kinds: [preview], own: [nil], name: Self.sampleName(preview), order: prefs.order,
                                 hidden: prefs.hiddenOutputs, caps: state.caps, bytes: nil), bloom: 1)
            .scaleEffect(0.56).frame(width: 224, height: 224)
            .environment(\.flatGlass, true)
            .allowsHitTesting(false)
            .accessibilityLabel("Preview of the wheel for \(Self.sampleName(preview))")
          VStack(alignment: .leading, spacing: 12) {
            Text("Live preview").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            HStack(spacing: 8) {
              Text("Drag a file, tap").font(.system(size: 13))
              Keycap(symbol: key.symbol, pressed: true, size: 28)
            }
            Picker("Preview for", selection: $preview) {
              Text("Photos").tag(MediaKind.image); Text("PDF").tag(MediaKind.pdf)
              Text("Audio").tag(MediaKind.audio); Text("Video").tag(MediaKind.video)
            }
            .pickerStyle(.segmented).labelsHidden()
            Text("Petal order and hidden formats come from the Formats page.").font(.system(size: 11.5)).foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity).frame(height: 236)
      }
      Section("Key to tap while dragging") {
        KeyPicker(trigger: $trigger, compact: true).frame(maxWidth: .infinity)
        ForEach(state.conflicts, id: \.self) { w in
          Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber).font(.callout)
        }
        Row(title: "Flip wheels", info: "While the wheel is open: Tab or scroll shows Tools and Actions, ⇧Tab goes back. Esc closes the wheel; your drag goes on.") {
          Text("Tab or scroll").foregroundStyle(.secondary)
        }
      }
    }
    .onChange(of: trigger) { app.refreshShellState() }
  }

  static func sampleName(_ k: MediaKind) -> String {
    switch k { case .pdf: "report.pdf"; case .audio: "song.wav"; case .video: "clip.mov"; default: "photo.heic" }
  }
}

struct FormatsPane: View {
  let state: AppState
  let prefs: Preferences
  @AppStorage("quality") private var quality = 0.9
  @AppStorage("stripLocation") private var stripLocation = false
  @AppStorage("aacBitrate") private var aacBitrate = 256_000
  @AppStorage("gifWidth") private var gifWidth = 640
  @AppStorage("smartOrder") private var smartOrder = true
  @AppStorage("compressPreset") private var compressPreset = ToolID.smaller.rawValue
  @AppStorage("fitTarget") private var fitTarget = ToolID.fit5.rawValue
  @AppStorage("compressAnyFormat") private var compressAnyFormat = false
  @AppStorage("compressStripInfo") private var compressStripInfo = false
  @AppStorage("pageSize") private var pageSize = "auto"
  @State private var hidden: Set<OutputID> = []
  @State private var order: [MediaKind: [OutputID]] = [:]

  static let groups: [(String, MediaKind)] = [("Photos and images", .image), ("PDF", .pdf), ("Audio", .audio), ("Video", .video), ("Documents", .document), ("Spreadsheets", .sheet), ("Slides", .slides)]

  var body: some View {
    Form {
      Section("Quality") {
        Row(title: "Photo quality", info: "For JPG, HEIC and AVIF. High keeps photos looking the same at about half the size of Maximum.") {
          Picker("", selection: $quality) {
            Text("Compact").tag(0.6); Text("Balanced").tag(0.8); Text("High").tag(0.9); Text("Maximum").tag(1.0)
          }.labelsHidden()
        }
        Row(title: "Remove location from copies", info: "Off: GPS stays in the copy, like the original. On: it's removed from every converted photo.") {
          Toggle("", isOn: $stripLocation).labelsHidden().toggleStyle(SunSwitchStyle())
        }
        Row(title: "M4A (AAC) bitrate", info: "256 kbps sounds the same as the source for almost everyone.") {
          Picker("", selection: $aacBitrate) {
            Text("128 kbps").tag(128_000); Text("192 kbps").tag(192_000); Text("256 kbps").tag(256_000); Text("320 kbps").tag(320_000)
          }.labelsHidden()
        }
        Row(title: "GIF width from video", info: "Wider GIFs look sharper but grow quickly in size.") {
          Picker("", selection: $gifWidth) { Text("480 px").tag(480); Text("640 px").tag(640); Text("800 px").tag(800) }
            .labelsHidden()
        }
      }
      Section("Compress and tools") {
        Row(title: "Compress petal", info: "The Tools wheel's first petal. Smaller: quality 70 %, same size. Smallest: quality 50 % and at most 2560 px. PDFs: pictures at 150 or 100 dpi, text untouched. The other one is under More….") {
          Picker("", selection: $compressPreset) {
            Text("Smaller").tag(ToolID.smaller.rawValue); Text("Smallest").tag(ToolID.smallest.rawValue)
          }.labelsHidden()
        }
        Row(title: "Fit under petal", info: "The size the \"Under … MB\" petal aims for. 25 MB fits most email. The other sizes are under More…. PDFs start at 5 MB.") {
          Picker("", selection: $fitTarget) {
            ForEach(ToolID.fits, id: \.self) { Text($0.label.replacingOccurrences(of: "Under ", with: "")).tag($0.rawValue) }
          }.labelsHidden()
        }
        Row(title: "PNG may become JPG", info: "Off: a compressed PNG stays PNG and only gets smaller by resizing. On: it becomes JPG (HEIC if it has transparency), usually 5–10 times smaller.") {
          Toggle("", isOn: $compressAnyFormat).labelsHidden().toggleStyle(SunSwitchStyle())
        }
        Row(title: "Remove photo info when compressing", info: "Off: camera, date and location stay, like the original. On: compressed copies carry none of it.") {
          Toggle("", isOn: $compressStripInfo).labelsHidden().toggleStyle(SunSwitchStyle())
        }
        Row(title: "Word → PDF page size", info: "Automatic uses the document's own page size, or Letter in the US and A4 elsewhere.") {
          Picker("", selection: $pageSize) { Text("Automatic").tag("auto"); Text("A4").tag("a4"); Text("Letter").tag("letter") }.labelsHidden()
        }
      }
      Section {
        Row(title: "Most-used first", info: "On: formats you use most move to the front, counted on this Mac only. Off: always exactly your order below.") {
          Toggle("", isOn: $smartOrder).labelsHidden().toggleStyle(SunSwitchStyle())
        }
        HStack {
          Text("Drag rows to set the order. Untick a format to hide it.").font(.callout).foregroundStyle(.secondary)
          Spacer()
          Button("Reset Order") { prefs.resetOrder(); prefs.resetUsage(); order = [:] }
        }
      }
      ForEach(Self.groups, id: \.0) { title, kind in
        Section(title) {
          let outs = Catalog.ordered(kind, custom: order[kind] ?? []).filter(state.caps.available)
          ForEach(Array(outs.enumerated()), id: \.element) { i, o in
            FormatRow(output: o, shown: Binding(get: { !hidden.contains(o) }, set: { on in
              if on { hidden.remove(o) } else { hidden.insert(o) }
              prefs.hiddenOutputs = hidden
            }))
            .draggable(o.rawValue)
            .dropDestination(for: String.self) { items, _ in
              guard let id = items.first.flatMap(OutputID.init), id != o, outs.contains(id) else { return false }
              move(kind, outs, id, to: i); return true
            }
            .accessibilityAction(named: "Move up") { if i > 0 { move(kind, outs, o, to: i - 1) } }
            .accessibilityAction(named: "Move down") { if i < outs.count - 1 { move(kind, outs, o, to: i + 1) } }
          }
        }
      }
      let missing = OutputID.allCases.filter { !state.caps.available($0) }
      if !missing.isEmpty {
        Section { Text("Not available on this Mac yet: \(missing.map(\.label).joined(separator: ", ")).").font(.callout).foregroundStyle(.secondary) }
      }
    }
    .onAppear { hidden = prefs.hiddenOutputs; order = prefs.order }
  }

  private func move(_ kind: MediaKind, _ list: [OutputID], _ o: OutputID, to i: Int) {
    var l = list
    l.removeAll { $0 == o }
    l.insert(o, at: min(i, l.count))
    withAnimation(Motion.resolve(Motion.content)) { order[kind] = l }
    prefs.order = order
  }
}

private struct FormatRow: View {
  let output: OutputID
  @Binding var shown: Bool
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
      Image(systemName: output.symbol).foregroundStyle(Brand.sunText).frame(width: 20)
      Text(output.label).font(.system(size: 13, weight: .semibold, design: .rounded))
      Text(output.spoken == output.label ? "" : output.spoken).font(.callout).foregroundStyle(.secondary)
      Spacer()
      // Our own tick box (a plain Button): 36 system checkboxes on one page cost several MB of graphics memory.
      Button { shown.toggle() } label: {
        Image(systemName: shown ? "checkmark.square.fill" : "square").font(.system(size: 15))
          .foregroundStyle(shown ? AnyShapeStyle(Brand.sunText) : AnyShapeStyle(.secondary))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Show \(output.spoken) on the wheel")
      .accessibilityAddTraits(.isToggle)
      .accessibilityValue(shown ? "on" : "off")
    }
    .opacity(shown ? 1 : 0.55)
    .contentShape(Rectangle())
  }
}

struct FoldersPane: View {
  let app: AppDelegate
  let state: AppState
  var body: some View {
    Form {
      Section {
        HStack(alignment: .top, spacing: 10) {
          Image(systemName: "lock.shield.fill").foregroundStyle(Brand.leaf).font(.title3)
          Text("Daisywheel can only write where you allow. Allowing your Home folder covers Desktop, Documents and Downloads. Anywhere else, copies go to Downloads.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if state.lostGrants > 0 {
          Label("\(state.lostGrants) folder permission(s) expired. Allow the folder again.", systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(Brand.amber)
        }
      }
      Section("Allowed folders") {
        if state.folders.isEmpty {
          Label("No folders allowed yet: copies go to Downloads", systemImage: "folder.badge.questionmark").foregroundStyle(.secondary)
        }
        ForEach(Array(state.folders.enumerated()), id: \.offset) { i, url in
          HStack(spacing: 10) {
            Image(systemName: url.path == Output.realHome.path ? "house.fill" : "folder.fill").foregroundStyle(Color(hex: 0x2F74E8))
            VStack(alignment: .leading, spacing: 1) {
              Text(url.lastPathComponent).font(.system(size: 13, weight: .semibold))
              Text(url.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button { app.removeGrant(at: i) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
              .buttonStyle(.borderless).accessibilityLabel("Remove access to \(url.lastPathComponent)")
          }
        }
        HStack {
          Button("Add Folder…") { app.grantFolder() }
          Spacer()
          if !state.folders.isEmpty { Button("Remove All", role: .destructive) { app.clearGrants() } }
        }
      }
    }
  }
}

struct AboutPane: View {
  let app: AppDelegate
  let state: AppState
  @State private var licences = false
  @State private var uninstall = false
  var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
  var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–" }

  var body: some View {
    Form {
      Section {
        HStack(spacing: 16) {
          AppIconView().frame(width: 72, height: 72)
          VStack(alignment: .leading, spacing: 3) {
            Text("Daisywheel").font(.system(size: 20, weight: .bold, design: .rounded))
            Text("Version \(version) (\(build))").foregroundStyle(.secondary)
            Text("Free and open source · MIT licence").foregroundStyle(.secondary)
          }
        }
      }
      Section {
        HStack(alignment: .top, spacing: 12) {
          Image(systemName: "checkmark.shield.fill").font(.title2).foregroundStyle(Brand.leaf)
          VStack(alignment: .leading, spacing: 4) {
            Text("Nothing leaves your Mac.").font(.system(size: 14, weight: .semibold))
            Text("Daisywheel has no network access at all: macOS blocks it from going online. No accounts, no analytics, no tracking. Format counts for the smart order stay in this Mac's settings.")
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        }
        .padding(.vertical, 4)
        .listRowBackground(Brand.leaf.opacity(0.1))
      }
      Section("Energy") {
        LabeledContent("While idle", value: "0.00 % CPU · 0 wakeups a second")
        LabeledContent("Memory at rest", value: "about 37 MB")
        LabeledContent("While you drag", value: "checks the keys only during a file drag")
        LabeledContent("Shelf open, or watching a folder", value: "0.00 % CPU · wakes only when a file arrives")
      }
      Section("Formats on this Mac") {
        Text(OutputID.allCases.filter(state.caps.available).map(\.label).joined(separator: " · ")).font(.callout)
      }
      Section {
        LabeledContent("Source code") { Link("GitHub", destination: Brand.sourceURL) }
        LabeledContent("Privacy Policy") { Link("Read Online", destination: Brand.privacyURL) }
        LabeledContent("Licences") { Button("Open-Source Licences…") { licences = true } }
      }
      Section {
        Row(title: "Uninstall Daisywheel", info: "Removes the login item, folder permissions, the Shelf, watch folders and every setting, and quits. Then drag Daisywheel from Applications to the Trash.") {
          Button("Uninstall…", role: .destructive) { uninstall = true }
        }
      }
    }
    .sheet(isPresented: $uninstall) { UninstallSheet(app: app, shown: $uninstall) }
    .sheet(isPresented: $licences) {
      VStack(alignment: .leading) {
        ScrollView { Text(Self.notices).font(.system(.callout, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
        HStack { Spacer(); Button("Done") { licences = false }.keyboardShortcut(.defaultAction) }
      }
      .padding(16).frame(width: 460, height: 420)
    }
  }

  static var notices: String {
    Bundle.main.url(forResource: "THIRD_PARTY", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
      ?? "Daisywheel is MIT-licensed. See THIRD_PARTY.md in the source."
  }
}

/// The app icon as drawn by scripts/make-icon.swift (same layers), for About.
struct AppIconView: View {
  var body: some View {
    if let img = NSImage(named: "AppIcon") ?? Bundle.main.image(forResource: "AppIcon") {
      Image(nsImage: img).resizable()
    } else {
      AppIconArt()
    }
  }
}
