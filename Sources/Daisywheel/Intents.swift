import AppIntents
import DaisywheelCore
import Foundation

// Shortcuts actions. They run inside the app, on this Mac only, and save results like the wheel does (beside the
// original in an allowed folder, else Downloads), then hand the new files on to the next action.
// This file depends only on DaisywheelCore: scripts/appintents-metadata.sh compiles it on its own to read the
// titles, so they stay literals.

/// Set by the app at launch: the folders it may write beside, and the current settings.
@MainActor enum IntentHost {
  static var writable: () -> [URL] = { [] }
  static var options: () -> ConvertOptions = { .init() }
}

enum IntentFormat: String, AppEnum, CaseIterable {
  case jpg, png, heic, avif, tiff, gif, bmp, webp, pdf, txt, docx, m4a, alac, wav, aiff, flac, caf, mp4, hevc, mov

  static var typeDisplayRepresentation: TypeDisplayRepresentation { "Format" }
  static var caseDisplayRepresentations: [IntentFormat: DisplayRepresentation] {
    [.jpg: "JPG", .png: "PNG", .heic: "HEIC", .avif: "AVIF", .tiff: "TIFF", .gif: "GIF", .bmp: "BMP", .webp: "WebP", .pdf: "PDF",
     .txt: "Plain Text", .docx: "Word", .m4a: "M4A (AAC)", .alac: "Apple Lossless", .wav: "WAV", .aiff: "AIFF", .flac: "FLAC",
     .caf: "CAF", .mp4: "MP4 (H.264)", .hevc: "MP4 (HEVC)", .mov: "MOV"]
  }
  /// Every case is a Daisywheel format (tests: IntentParsing covers the same names).
  var output: OutputID { IntentParsing.output(rawValue)! }
}

enum IntentStrength: String, AppEnum, CaseIterable {
  case smaller, smallest
  static var typeDisplayRepresentation: TypeDisplayRepresentation { "Compression" }
  static var caseDisplayRepresentations: [IntentStrength: DisplayRepresentation] { [.smaller: "Smaller", .smallest: "Smallest"] }
  var tool: ToolID { self == .smaller ? .smaller : .smallest }
}

struct IntentFailure: LocalizedError, CustomLocalizedStringResourceConvertible {
  let message: String
  var errorDescription: String? { message }
  var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
}

/// Files in, a job per file (or one job for all), new files out. A failed file fails the action, naming it.
@MainActor enum IntentRun {
  static func files(_ files: [IntentFile], together: Bool = false,
                    _ job: @escaping ([URL], [URL], ConvertOptions) async throws -> JobResult) async throws -> [IntentFile] {
    guard !files.isEmpty else { throw IntentFailure(message: "No files were given.") }
    var scoped: [URL] = [], urls: [URL] = []
    defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
    for f in files {
      if let u = f.fileURL {
        if u.startAccessingSecurityScopedResource() { scoped.append(u) }
        urls.append(u)
      } else { // data only (from another action): a copy in our container, so results go to Downloads
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent(f.filename.isEmpty ? "File" : f.filename)
        try f.data.write(to: u)
        urls.append(u)
      }
    }
    let grants = IntentHost.writable(), options = IntentHost.options()
    var out: [URL] = [], failed: [String] = []
    for group in together ? [urls] : urls.map({ [$0] }) {
      do { out += try await job(group, grants, options).outputs }
      catch { failed.append("\(group.count == 1 ? group[0].lastPathComponent : "The files"): \(error.localizedDescription)") }
    }
    if !failed.isEmpty { throw IntentFailure(message: failed.joined(separator: "\n")) }
    return out.map { IntentFile(fileURL: $0, filename: $0.lastPathComponent) }
  }
}

struct ConvertFileIntent: AppIntent {
  static var title: LocalizedStringResource { "Convert Files" }
  static var description: IntentDescription { IntentDescription("Converts photos, PDFs, songs, videos and Word files to another format on this Mac. Each copy is saved next to its original (or in Downloads), and the original is never changed.") }
  static var openAppWhenRun: Bool { false }

  @Parameter(title: "Files", supportedContentTypes: [.item], inputConnectionBehavior: .connectToPreviousIntentResult)
  var files: [IntentFile]
  @Parameter(title: "Format", default: .jpg)
  var format: IntentFormat

  static var parameterSummary: some ParameterSummary { Summary("Convert \(\.$files) to \(\.$format)") }

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
    let o = format.output
    return .result(value: try await IntentRun.files(files) { u, g, opt in try await ConvertJob.run(u, to: o, options: opt, grants: g) })
  }
}

struct CompressFileIntent: AppIntent {
  static var title: LocalizedStringResource { "Compress Files" }
  static var description: IntentDescription { IntentDescription("Makes smaller copies of photos, PDFs and videos. A file that can't get at least 5 % smaller is left out.") }
  static var openAppWhenRun: Bool { false }

  @Parameter(title: "Files", supportedContentTypes: [.image, .pdf, .movie], inputConnectionBehavior: .connectToPreviousIntentResult)
  var files: [IntentFile]
  @Parameter(title: "Compression", default: .smaller)
  var strength: IntentStrength

  static var parameterSummary: some ParameterSummary { Summary("Compress \(\.$files) (\(\.$strength))") }

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
    let t = strength.tool
    return .result(value: try await IntentRun.files(files) { u, g, opt in try await ConvertJob.run(u, tool: t, options: opt, grants: g) })
  }
}

struct FitUnderIntent: AppIntent {
  static var title: LocalizedStringResource { "Fit Files Under a Size" }
  static var description: IntentDescription { IntentDescription("Makes copies of photos and PDFs that fit under a size, for email or upload forms. Sizes like \"5 MB\" or \"500 KB\" (1 MB = 1,000,000 bytes).") }
  static var openAppWhenRun: Bool { false }

  @Parameter(title: "Files", supportedContentTypes: [.image, .pdf], inputConnectionBehavior: .connectToPreviousIntentResult)
  var files: [IntentFile]
  @Parameter(title: "Size", default: "5 MB")
  var size: String

  static var parameterSummary: some ParameterSummary { Summary("Fit \(\.$files) under \(\.$size)") }

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
    guard let bytes = IntentParsing.bytes(size) else { throw IntentFailure(message: "\"\(size)\" isn't a size. Try \"5 MB\" or \"500 KB\".") }
    return .result(value: try await IntentRun.files(files) { u, g, opt in
      var o = opt; o.fitBytes = bytes
      return try await ConvertJob.run(u, tool: .fit5, options: o, grants: g)
    })
  }
}

struct ZipFilesIntent: AppIntent {
  static var title: LocalizedStringResource { "Zip Files" }
  static var description: IntentDescription { IntentDescription("Puts the files and folders into one zip, saved next to the first one.") }
  static var openAppWhenRun: Bool { false }

  @Parameter(title: "Files", supportedContentTypes: [.item], inputConnectionBehavior: .connectToPreviousIntentResult)
  var files: [IntentFile]

  static var parameterSummary: some ParameterSummary { Summary("Zip \(\.$files)") }

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
    let out = try await IntentRun.files(files, together: true) { u, g, _ in try await Task.detached { try ConvertJob.zip(u, grants: g) }.value } // IntentRun is on the main actor: zip off it
    return .result(value: out[0])
  }
}

struct MergePDFIntent: AppIntent {
  static var title: LocalizedStringResource { "Merge into One PDF" }
  static var description: IntentDescription { IntentDescription("Joins PDFs and pictures into one PDF, in the order given. Text and links stay as they are.") }
  static var openAppWhenRun: Bool { false }

  @Parameter(title: "Files", supportedContentTypes: [.pdf, .image], inputConnectionBehavior: .connectToPreviousIntentResult)
  var files: [IntentFile]

  static var parameterSummary: some ParameterSummary { Summary("Merge \(\.$files) into one PDF") }

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
    guard files.count >= 2 else { throw IntentFailure(message: "Give at least two files to merge.") }
    let out = try await IntentRun.files(files, together: true) { u, g, opt in try await ConvertJob.run(u, tool: .merge, options: opt, grants: g) }
    return .result(value: out[0])
  }
}
