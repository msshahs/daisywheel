import AppKit
import DaisywheelCore

extension AppDelegate {
  /// An editor tool was dropped on: the wheel closes and the editor opens where it was. Save runs the usual batch
  /// (pill, Undo, "what changed"); Cancel or Esc leaves everything as it was.
  func openEditor(_ tool: ToolID, _ urls: [URL], promised: Bool) {
    let at = panel.center
    panel.close(animated: true)
    editorPanel?.close()
    let model = EditorModel(tool: tool, urls: urls, redactStyle: prefs.redactStyle)
    let view = EditorView(model: model) { [weak self] edit in
      guard let self else { return }
      self.editorPanel?.close(); self.editorPanel = nil
      if tool == .redact { self.prefs.redactStyle = model.style }
      if let edit { self.saveEdits(tool, urls, edit: edit, promised: promised) }
    }
    let p = EditorPanel(center: at, view: view)
    editorPanel = p
    NSApp.activate()
    p.makeKeyAndOrderFront(nil)
  }

  /// One copy per file. `edit` nil = the tool's one-drop edit (Remove Background, Mute, Normalize, Mono/Stereo).
  func saveEdits(_ tool: ToolID, _ urls: [URL], edit: Edit?, promised: Bool) {
    let g = writable, options = prefs.options
    let into = toClipboard ? ClipboardService.freshFolder() : nil
    run(names: urls.map(\.lastPathComponent), hasVideo: urls.contains { MediaKind(url: $0) == .video }, promised: promised,
        verb: tool == .removeBackground ? "Cutting out" : "Saving",
        jobs: urls.map { u in { p in
          guard let e = edit ?? Edit.instant(tool, for: u) else { throw ConvertError.unsupported(tool.label) }
          return try await ConvertJob.run([u], edit: e, tool: tool, options: options, grants: g, into: into, progress: p)
        } })
  }

  /// Tools › Copy Text: the words go on the clipboard, nothing is saved.
  func copyText(_ urls: [URL]) {
    toClipboard = false
    panel.showPill(Pill(phase: .working(nil), title: "Reading the text…"))
    Task {
      let r = await Task.detached(priority: .userInitiated) { Result { try ConvertJob.copyText(urls) } }.value
      switch r {
      case .success(let text):
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let words = text.split(whereSeparator: \.isWhitespace).count
        present(Pill(phase: .done, title: "Copied the text", lines: ["\(words) word\(words == 1 ? "" : "s") on the clipboard: paste with ⌘V",
                                                                     "Read on this Mac: check names and numbers"]), for: 5)
        flashDone()
      case .failure(let e):
        present(Pill(phase: .failed, title: "No text copied", lines: [e.localizedDescription]), for: 8)
      }
    }
  }
}
