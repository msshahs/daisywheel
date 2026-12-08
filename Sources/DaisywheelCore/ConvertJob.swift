import AVFoundation
import Foundation

public struct JobResult: Sendable, Equatable {
  public var sources: [URL]
  public var outputs: [URL]     // published files (or one "name pages" folder)
  public var beside: Bool       // false = saved to the fallback (Downloads)
  public var changes: [String]  // "what changed" lines
  public init(sources: [URL], outputs: [URL], beside: Bool, changes: [String]) {
    self.sources = sources; self.outputs = outputs; self.beside = beside; self.changes = changes
  }
}

/// Check → stage on the destination volume → engine (which runs the output check) → copy attributes → publish.
/// Never overwrites, never leaves partial files, never touches the original.
public enum ConvertJob {
  /// Converts `sources` to `output`. Several sources only for images → one PDF.
  /// `into`: an explicit destination (folder mirrors, clipboard); nil = beside the source when allowed, else `fallback`.
  public static func run(_ sources: [URL], to output: OutputID, options: ConvertOptions = .init(), grants: [URL],
                         fallback: URL = Output.downloads, into: URL? = nil,
                         progress: @escaping VideoEngine.Progress = { _ in }) async throws -> JobResult {
    try await JobGate.run(sources) {
      guard let first = sources.first else { throw ConvertError.unreadable }
      for s in sources { try Output.checkSource(s) }
      let kind = MediaKind(url: first)
      guard let op = Catalog.op(output, for: kind) else { throw ConvertError.unsupported(output.label) }
      let dest = into.map { (folder: $0, beside: true) } ?? Output.destination(forSourceFolder: first.deletingLastPathComponent(), grants: grants, fallback: fallback)
      let staging = Output.stagingFolder(for: dest.folder)
      defer { try? FileManager.default.removeItem(at: staging) } // no partial files left behind
      let base = first.deletingPathExtension().lastPathComponent
      let staged = staging.appendingPathComponent(base + "." + output.ext)
      var changes: [String] = []

      switch op {
      case .pdfToImages(let o):
        let pages = staging.appendingPathComponent(base + " pages", isDirectory: true)
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        let files = try PDFEngine.pdfToImages(first, to: o, in: pages, base: base, quality: options.quality)
        for f in files { try Output.copyAttributes(from: first, to: f) }
        if files.count == 1 {
          let url = try Output.publish(files[0], into: dest.folder, base: base, ext: o.ext)
          return JobResult(sources: sources, outputs: [url], beside: dest.beside, changes: [])
        }
        let url = try Output.publish(pages, into: dest.folder, base: base + " pages", ext: "")
        return JobResult(sources: sources, outputs: [url], beside: dest.beside, changes: ["\(files.count) pages saved in a folder"])
      default: changes = try await engine(op, sources, at: staged, options: options, progress: progress)
      }
      try Output.copyAttributes(from: first, to: staged)
      let url = try Output.publish(staged, into: dest.folder, base: base, ext: output.ext)
      return JobResult(sources: sources, outputs: [url], beside: dest.beside, changes: changes)
    }
  }

  /// One engine call that makes exactly one file at `staged` (every op but PDF → pages). Returns the "what changed" lines.
  static func engine(_ op: Op, _ sources: [URL], at staged: URL, options: ConvertOptions, progress: @escaping VideoEngine.Progress) async throws -> [String] {
    let first = sources[0]
    switch op {
    case .image(let o): return try ImageEngine.convert(first, to: o, at: staged, options: options)
    case .imagesToPDF: try PDFEngine.imagesToPDF(sources, at: staged); return []
    case .pdfToText: try PDFEngine.pdfToText(first, at: staged); return []
    case .pdfToWord: return try DocEngine.toWord(first, at: staged)
    case .documentToPDF:
      return DocEngine.documentType(first) != nil ? try DocEngine.toPDF(first, at: staged, pageSize: options.pageSize)
        : try TextDocs.convert(first, to: .pdf, at: staged, pageSize: options.pageSize)
    case .document(let o): return try TextDocs.convert(first, to: o, at: staged, pageSize: options.pageSize)
    case .sheet(let o): return try SheetEngine.convert(first, to: o, at: staged, pageSize: options.pageSize)
    case .slidesToPDF: return try SlidesEngine.toPDF(first, at: staged)
    case .imageToText: return try EditEngine.textFile(first, at: staged)
    case .audio(let o): return try await AudioEngine.convert(first, to: o, at: staged, options: options)
    case .video(let o): return try await VideoEngine.convert(first, to: o, at: staged, progress: progress)
    case .videoToGIF: return try await VideoEngine.toGIF(first, at: staged, width: options.gifWidth, fps: options.gifFPS, progress: progress)
    case .gifToVideo(let o): return try await VideoEngine.fromGIF(first, to: o, at: staged, progress: progress)
    case .extractAudio: return try await VideoEngine.extractAudio(first, at: staged, progress: progress)
    case .pdfToImages: throw ConvertError.unsupported("Pages")
    }
  }

  /// An editor's result (or a one-drop edit) for one file, into `folder`. nil url = nothing to save (the line says why).
  static func edited(_ edit: Edit, _ source: URL, into folder: URL, base: String, options: ConvertOptions,
                     progress: @escaping VideoEngine.Progress) async throws -> (url: URL?, lines: [String]) {
    do {
      switch (MediaKind(url: source), edit) {
      case (.image, _):
        let r = try EditEngine.image(edit, source, into: folder, base: base, quality: options.quality)
        return (r.url, r.lines)
      case (.pdf, .pages(let p)), (.pdf, .extract(let p)):
        let url = folder.appendingPathComponent(base + ".pdf")
        if case .extract = edit { return (url, try EditEngine.pdf(source, pages: p, at: url, extract: true)) }
        return (url, try EditEngine.pdf(source, pages: p, at: url, extract: false))
      case (.video, .snapshot(let t)):
        let url = folder.appendingPathComponent(base + ".png")
        return (url, try await VideoEdit.snapshot(source, at: t, to: url))
      case (.video, _):
        let url = folder.appendingPathComponent(base + "." + (source.pathExtension.lowercased() == "mov" ? "mov" : "mp4"))
        return (url, try await VideoEdit.apply(edit, source, at: url, progress: progress))
      case (.audio, _):
        let url = folder.appendingPathComponent(base + "." + AudioEdit.output(for: source).ext)
        return (url, try AudioEdit.apply(edit, source, at: url))
      default: throw ConvertError.unsupported("This edit")
      }
    } catch Skip.alreadySmall(let line) { return (nil, [line]) }
  }

  /// Tools with an editor, and the one-drop edits (Remove Background, Mute, Normalize, Mono/Stereo).
  /// Saved beside the original as "name (edited).ext" ("name (no background).png", "name (frame).png", "name (pages 2, 3).pdf").
  public static func run(_ sources: [URL], edit: Edit, tool: ToolID, options: ConvertOptions = .init(), grants: [URL], fallback: URL = Output.downloads,
                         into: URL? = nil, progress: @escaping VideoEngine.Progress = { _ in }) async throws -> JobResult {
    try await JobGate.run(sources) {
      guard let source = sources.first else { throw ConvertError.unreadable }
      try Output.checkSource(source)
      let dest = into.map { (folder: $0, beside: true) } ?? Output.destination(forSourceFolder: source.deletingLastPathComponent(), grants: grants, fallback: fallback)
      let staging = Output.stagingFolder(for: dest.folder)
      defer { try? FileManager.default.removeItem(at: staging) }
      let name = source.deletingPathExtension().lastPathComponent
      var base = name + tool.suffix
      if case .extract(let p) = edit { base = name + " (" + DocEngine.pageList(p.map { $0 + 1 }).lowercased() + ")" }
      let r = try await edited(edit, source, into: staging, base: base, options: options, progress: progress)
      guard let staged = r.url else { return JobResult(sources: sources, outputs: [], beside: dest.beside, changes: r.lines) }
      try Output.copyAttributes(from: source, to: staged)
      let isDir = (try? staged.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
      let url = try Output.publish(staged, into: dest.folder, base: base + (isDir ? " icons" : ""), ext: isDir ? "" : staged.pathExtension)
      return JobResult(sources: sources, outputs: [url], beside: dest.beside, changes: r.lines)
    }
  }

  /// A recipe: each step works on the previous step's file in staging; one file is published at the end,
  /// "name (Recipe name).ext". A step with nothing to do ("already small") is skipped and said so.
  public static func run(_ sources: [URL], recipe: Recipe, options: ConvertOptions = .init(), grants: [URL], fallback: URL = Output.downloads,
                         into: URL? = nil, progress: @escaping VideoEngine.Progress = { _ in }) async throws -> JobResult {
    try await JobGate.run(sources) {
      guard let source = sources.first else { throw ConvertError.unreadable }
      try Output.checkSource(source)
      guard recipe.applies(MediaKind(url: source)) else { throw ConvertError.limit("\(recipe.name) doesn't apply to \(source.lastPathComponent).") }
      let dest = into.map { (folder: $0, beside: true) } ?? Output.destination(forSourceFolder: source.deletingLastPathComponent(), grants: grants, fallback: fallback)
      let staging = Output.stagingFolder(for: dest.folder)
      defer { try? FileManager.default.removeItem(at: staging) }
      let name = source.deletingPathExtension().lastPathComponent
      var current = source, lines: [String] = []
      let steps = Double(recipe.steps.count)
      for (i, step) in recipe.steps.enumerated() {
        let dir = staging.appendingPathComponent("step \(i + 1)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p: VideoEngine.Progress = { progress((Double(i) + $0) / steps) }
        let kind = MediaKind(url: current)
        var made: URL?
        do {
          switch step {
          case .convert(let o):
            guard let op = Catalog.op(o, for: kind) else { throw ConvertError.unsupported(o.label) }
            made = dir.appendingPathComponent(name + "." + o.ext)
            lines += try await engine(op, [current], at: made!, options: options, progress: p)
          case .resize(let px):
            let r = try await edited(.resize(.longEdge(px)), current, into: dir, base: name, options: options, progress: p)
            made = r.url; lines += r.lines
          case .tool(let t) where t == .stripLocation || t == .stripMetadata:
            made = dir.appendingPathComponent(name + "." + current.pathExtension)
            lines += try ImageEngine.strip(t, current, at: made!)
          case .tool(let t) where t.isCompress:
            var o = options; o.fitBytes = nil
            switch kind {
            case .image:
              let r = try Compress.image(current, tool: t, options: o, into: dir, base: name)
              made = r?.url; lines += r?.lines ?? []
            case .pdf: made = dir.appendingPathComponent(name + ".pdf"); lines += try Compress.pdf(current, tool: t, at: made!)
            case .video: made = dir.appendingPathComponent(name + "." + current.pathExtension); lines += try await VideoEngine.compress(current, tool: t, at: made!, progress: p)
            default: throw ConvertError.unsupported(t.label)
            }
          case .tool(let t):
            let channels = kind == .audio ? Int((try? AVAudioFile(forReading: current))?.fileFormat.channelCount ?? 2) : 2
            guard let e = Edit.instant(t, channels: channels) else { throw ConvertError.unsupported(t.label) }
            let r = try await edited(e, current, into: dir, base: name, options: options, progress: p)
            made = r.url; lines += r.lines
          }
        } catch Skip.alreadySmall(let line) { lines.append(line) }
        if let made { current = made }
      }
      var seen = Set<String>()
      lines = lines.filter { seen.insert($0).inserted }
      guard current != source else { return JobResult(sources: sources, outputs: [], beside: dest.beside, changes: lines) }
      try Output.copyAttributes(from: source, to: current)
      let url = try Output.publish(current, into: dest.folder, base: name + " (\(recipe.name))", ext: current.pathExtension)
      return JobResult(sources: sources, outputs: [url], beside: dest.beside, changes: [recipe.summary] + lines)
    }
  }

  /// Tools › Copy Text: the words Vision reads in each picture (or a PDF's text layer), files separated by a blank line.
  public static func copyText(_ sources: [URL]) throws -> String {
    let parts = try sources.map { url in
      try Output.checkSource(url)
      if MediaKind(url: url) == .pdf, let t = try PDFEngine.document(url).string, !t.isEmpty { return t }
      return try EditEngine.text(url)
    }
    return parts.joined(separator: "\n\n")
  }

  /// Tools wheel. Output beside the original with a suffix: "photo (compressed).jpg", "photo-no-location.jpg",
  /// "report (rotated).pdf", "report pages/…" (Split), "first (merged).pdf" (Merge takes every source, in drop order).
  /// Compress that saves nothing returns no output and an "already small" line (the original is kept).
  public static func run(_ sources: [URL], tool: ToolID, options: ConvertOptions = .init(), grants: [URL], fallback: URL = Output.downloads,
                         into: URL? = nil, progress: @escaping VideoEngine.Progress = { _ in }) async throws -> JobResult {
    try await JobGate.run(sources) {
      guard let source = sources.first else { throw ConvertError.unreadable }
      for s in sources { try Output.checkSource(s) }
      let kind = MediaKind(url: source)
      let dest = into.map { (folder: $0, beside: true) } ?? Output.destination(forSourceFolder: source.deletingLastPathComponent(), grants: grants, fallback: fallback)
      let staging = Output.stagingFolder(for: dest.folder)
      defer { try? FileManager.default.removeItem(at: staging) }
      let base = source.deletingPathExtension().lastPathComponent + tool.suffix
      var ext = source.pathExtension
      var staged = staging.appendingPathComponent(base + "." + ext)
      var changes: [String] = []
      do {
        switch (tool, kind) {
        case (.stripLocation, _), (.stripMetadata, _):
          changes = try ImageEngine.strip(tool, source, at: staged)
        case (.merge, _):
          ext = "pdf"; staged = staging.appendingPathComponent(base + ".pdf")
          let scratch = staging.appendingPathComponent("scratch", isDirectory: true)
          try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
          changes = try PDFEngine.merge(sources, at: staged, scratch: scratch)
        case (.split, _):
          let folder = staging.appendingPathComponent(base, isDirectory: true)
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
          let files = try PDFEngine.split(source, in: folder, base: source.deletingPathExtension().lastPathComponent)
          for f in files { try Output.copyAttributes(from: source, to: f) }
          let url = try Output.publish(folder, into: dest.folder, base: base, ext: "")
          return JobResult(sources: sources, outputs: [url], beside: dest.beside, changes: ["\(files.count) pages saved in a folder"])
        case (.rotate, _): changes = try PDFEngine.rotate(source, at: staged)
        case (_, .image):
          guard let r = try Compress.image(source, tool: tool, options: options, into: staging, base: base) else { throw ConvertError.encodeFailed }
          staged = r.url; ext = r.url.pathExtension; changes = r.lines
        case (_, .pdf): changes = try Compress.pdf(source, tool: tool, at: staged, fitBytes: options.fitBytes)
        case (_, .video): changes = try await VideoEngine.compress(source, tool: tool, at: staged, progress: progress)
        default: throw ConvertError.unsupported(tool.label)
        }
      } catch Skip.alreadySmall(let line) {
        return JobResult(sources: sources, outputs: [], beside: dest.beside, changes: [line])
      }
      try Output.copyAttributes(from: source, to: staged)
      if tool == .stripMetadata { removexattr(staged.path, "com.apple.metadata:kMDItemWhereFroms", 0) } // the download link is metadata too
      let url = try Output.publish(staged, into: dest.folder, base: base, ext: ext)
      return JobResult(sources: sources, outputs: [url], beside: dest.beside, changes: changes)
    }
  }

  /// Actions › Zip: everything dropped → one zip beside the first item. One item: "name.zip"; several: "Archive.zip".
  public static func zip(_ items: [URL], grants: [URL], fallback: URL = Output.downloads) throws -> JobResult {
    guard let first = items.first else { throw ConvertError.unreadable }
    let dest = Output.destination(forSourceFolder: first.deletingLastPathComponent(), grants: grants, fallback: fallback)
    let staging = Output.stagingFolder(for: dest.folder)
    defer { try? FileManager.default.removeItem(at: staging) }
    let name = items.count == 1 ? (Archive.isFolder(first) ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent) : "Archive"
    let staged = staging.appendingPathComponent(name + ".zip")
    let scratch = staging.appendingPathComponent("items", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    let changes = try Archive.zip(items, name: name, at: staged, scratch: scratch)
    if items.count == 1, !Archive.isFolder(first) { try Output.copyAttributes(from: first, to: staged) } // tags of one file travel to its zip
    let url = try Output.publish(staged, into: dest.folder, base: name, ext: "zip")
    return JobResult(sources: items, outputs: [url], beside: dest.beside, changes: changes)
  }

  /// Actions › Unzip: into a folder beside the zip, named after it (a zip holding one folder gives that folder).
  public static func unzip(_ zip: URL, grants: [URL], fallback: URL = Output.downloads) throws -> JobResult {
    try Output.checkSource(zip)
    let dest = Output.destination(forSourceFolder: zip.deletingLastPathComponent(), grants: grants, fallback: fallback)
    let staging = Output.stagingFolder(for: dest.folder)
    defer { try? FileManager.default.removeItem(at: staging) }
    let name = zip.deletingPathExtension().lastPathComponent
    var folder = staging.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let (files, skipped) = try Archive.unzip(zip, into: folder)
    let top = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    if top.count == 1, Archive.isFolder(top[0]) { folder = top[0] }
    try Output.copyAttributes(from: zip, to: folder)
    let url = try Output.publish(folder, into: dest.folder, base: folder.lastPathComponent, ext: "")
    var changes = ["\(files) file\(files == 1 ? "" : "s") unpacked"]
    if skipped > 0 { changes.append("\(skipped) link\(skipped == 1 ? "" : "s") skipped (links could point outside the folder)") }
    return JobResult(sources: [zip], outputs: [url], beside: dest.beside, changes: changes)
  }
}
