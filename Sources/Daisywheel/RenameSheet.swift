import AppKit
import DaisywheelCore
import SwiftUI

/// Actions › Rename asks first: a small glass card where the pill would be. The name field starts with the
/// file's own name, selected (the extension stays and is shown beside it); token chips add {name} {w}×{h} {date} {n};
/// the preview shows the first result (+ N more for a batch). Return renames, Esc cancels; Undo puts the names back.
struct RenameSheet: View {
  let count: Int
  let first: NameTemplate.Values
  let last: String?
  let done: (String?) -> Void
  @State private var text: String
  @FocusState private var focused: Bool

  init(count: Int, first: NameTemplate.Values, last: String?, done: @escaping (String?) -> Void) {
    self.count = count; self.first = first; self.last = last; self.done = done
    _text = State(initialValue: NameTemplate.initial(names: Array(repeating: first.name, count: count), last: last))
  }

  static let chips: [(label: String, token: String, spoken: String)] = [
    ("{name}", "{name}", "old name"), ("{w}×{h}", "{w}x{h}", "picture size"), ("{date}", "{date}", "date created"), ("{n}", "{n}", "number"),
  ]

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    VStack(alignment: .leading, spacing: 10) {
      Text(count == 1 ? "Rename \(first.name)\(first.ext.isEmpty ? "" : ".\(first.ext)")" : "Rename \(count) files")
        .font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
      HStack(spacing: 4) {
        TextField("New name", text: $text)
          .textFieldStyle(.roundedBorder).font(.system(size: 13))
          .focused($focused)
          .onSubmit { submit() }
          .accessibilityLabel("New name")
        if !first.ext.isEmpty { Text(".\(first.ext)").font(.system(size: 13)).foregroundStyle(.secondary).accessibilityLabel("extension \(first.ext) is kept") }
      }
      HStack(spacing: 5) {
        ForEach(Self.chips, id: \.token) { c in
          Button(c.label) { text += c.token }.buttonStyle(BrandButtonStyle(small: true)).accessibilityLabel("Add \(c.spoken)")
        }
        if let last, NameTemplate.isPattern(last), last != text {
          Button { text = last } label: { Label("Last", systemImage: "clock.arrow.circlepath") }
            .buttonStyle(BrandButtonStyle(small: true)).help(last).accessibilityLabel("Use the last pattern, \(last)")
        }
      }
      .labelStyle(.titleAndIcon).fixedSize()
      HStack(spacing: 5) {
        Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
        Text(NameTemplate.preview(text, first: first, count: count))
          .font(.system(size: 12, design: .monospaced)).foregroundStyle(Brand.sunText).lineLimit(1).truncationMode(.middle)
      }
      .accessibilityElement(children: .combine).accessibilityLabel("Result: \(NameTemplate.preview(text, first: first, count: count))")
      HStack(spacing: 6) {
        Spacer()
        Button("Cancel") { done(nil) }.buttonStyle(BrandButtonStyle(small: true)).keyboardShortcut(.cancelAction)
        Button("Rename") { submit() }.buttonStyle(BrandButtonStyle(prominent: true, small: true)).keyboardShortcut(.defaultAction)
          .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
    .padding(14)
    .frame(width: 364)
    .chromeGlass(shape)
    .onAppear { focused = true }
  }

  private func submit() {
    guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    done(NameTemplate.effective(text, count: count))
  }
}

/// The card's window: borderless, floating, takes the keyboard (the field needs it), closes on Return / Esc / Cancel.
final class RenamePanel: NSPanel {
  override var canBecomeKey: Bool { true }

  convenience init(center: NSPoint, sheet: RenameSheet) {
    let host = NSHostingView(rootView: sheet)
    let size = host.fittingSize
    self.init(contentRect: NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height),
              styleMask: [.borderless], backing: .buffered, defer: false)
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    isOpaque = false; backgroundColor = .clear; hasShadow = true
    isReleasedWhenClosed = false
    contentView = host
  }

  override func cancelOperation(_ sender: Any?) { close() } // Esc even when the field isn't focused
}
