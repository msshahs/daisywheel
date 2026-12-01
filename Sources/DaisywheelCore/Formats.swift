import Foundation
import UniformTypeIdentifiers

/// What a dropped item is. Decided from its file extension (or promised content type) only,
/// because the wheel opens before the drop gives us access to the file.
public enum MediaKind: String, CaseIterable, Sendable {
  case image, gif, pdf, audio, video, document, sheet, slides, archive, folder, other

  public init(type: UTType?) {
    guard let t = type, !Self.notInM1.contains(where: { t.conforms(to: $0) }) else { self = .other; return }
    // Sheets before documents (CSV is plain text) and both before zip (EPUB and Office files are zips inside).
    if t.conforms(to: .gif) { self = .gif }
    else if Self.sheetTypes.contains(where: { t.conforms(to: $0) }) { self = .sheet }
    else if Self.slideTypes.contains(where: { t.conforms(to: $0) }) { self = .slides }
    else if Self.documents.contains(where: { t.conforms(to: $0) }) { self = .document }
    else if t.conforms(to: .zip) { self = .archive }
    else if t.conforms(to: .pdf) { self = .pdf }
    else if t.conforms(to: .image) { self = .image }
    else if t.conforms(to: .audiovisualContent) && !t.conforms(to: .audio) { self = .video }
    else if t.conforms(to: .audio) { self = .audio }
    else if t.conforms(to: .directory) || t.conforms(to: .package) { self = .folder }
    else { self = .other }
  }

  /// Types Apple frameworks can't read (they would need ffmpeg or a renderer).
  static let notInM1: [UTType] = [.svg] + ["mkv", "webm", "wmv", "flv", "wma", "ogv", "vob"].compactMap { UTType(filenameExtension: $0) }

  /// Word, RTF, HTML, Markdown, plain text, EPUB. Pages files are packages nothing here can read.
  static let documents: [UTType] = [.rtf, .html, .plainText] + ["docx", "doc", "md", "markdown", "epub"].compactMap { UTType(filenameExtension: $0) }
  static let sheetTypes: [UTType] = [.commaSeparatedText, .tabSeparatedText] + ["xlsx", "csv", "tsv"].compactMap { UTType(filenameExtension: $0) }
  static let slideTypes: [UTType] = ["pptx"].compactMap { UTType(filenameExtension: $0) }

  public init(url: URL) {
    if url.hasDirectoryPath { self = .folder; return }
    self.init(type: UTType(filenameExtension: url.pathExtension.lowercased()))
  }
}

/// One petal on the Convert wheel: the format you get. How it is made depends on the source kind (`Catalog.op`).
public enum OutputID: String, CaseIterable, Codable, Sendable {
  case jpg, png, heic, heif, tiff, gif, bmp, avif, webp, pdf, txt, docx
  case html, md, epub, xlsx, csv, tsv
  case m4a, alac, wav, aiff, flac, caf
  case mp4, hevc, mov

  public var label: String {
    switch self {
    case .jpg: "JPG"; case .png: "PNG"; case .heic: "HEIC"; case .heif: "HEIF"; case .tiff: "TIFF"
    case .gif: "GIF"; case .bmp: "BMP"; case .avif: "AVIF"; case .webp: "WebP"; case .pdf: "PDF"; case .txt: "TXT"; case .docx: "Word"
    case .html: "HTML"; case .md: "Markdown"; case .epub: "EPUB"; case .xlsx: "Excel"; case .csv: "CSV"; case .tsv: "TSV"
    case .m4a: "M4A"; case .alac: "ALAC"; case .wav: "WAV"; case .aiff: "AIFF"; case .flac: "FLAC"; case .caf: "CAF"
    case .mp4: "MP4"; case .hevc: "HEVC"; case .mov: "MOV"
    }
  }

  /// Spoken name for VoiceOver.
  public var spoken: String {
    switch self {
    case .alac: "Apple Lossless"; case .hevc: "MP4, HEVC"; case .m4a: "M4A audio"; case .txt: "Plain text"; case .docx: "Word document"
    case .html: "Web page"; case .epub: "EPUB book"; case .xlsx: "Excel spreadsheet"; case .csv: "CSV, comma-separated"; case .tsv: "TSV, tab-separated"
    default: label
    }
  }

  public var ext: String {
    switch self {
    case .alac: "m4a"; case .hevc: "mp4"; case .aiff: "aiff"; case .tiff: "tiff"
    default: rawValue
    }
  }

  /// The ImageIO type for still-image outputs.
  public var imageType: UTType? {
    switch self {
    case .jpg: .jpeg; case .png: .png; case .heic: .heic; case .heif: .heif; case .tiff: .tiff
    case .gif: .gif; case .bmp: .bmp; case .avif: UTType("public.avif"); case .webp: .webP
    default: nil
    }
  }

  /// SF Symbol shown on the petal next to the label.
  public var symbol: String {
    switch self {
    case .jpg, .heic, .heif, .avif, .webp: "photo"
    case .png: "photo.on.rectangle"
    case .tiff: "photo.artframe"
    case .bmp: "square.grid.3x3"
    case .gif: "livephoto"
    case .pdf: "doc.richtext"
    case .txt: "text.alignleft"
    case .docx: "doc.text"
    case .html: "chevron.left.forwardslash.chevron.right"; case .md: "number"; case .epub: "book"
    case .xlsx: "tablecells"; case .csv, .tsv: "tablecells.badge.ellipsis"
    case .m4a: "music.note"
    case .alac, .flac, .wav, .aiff, .caf: "waveform"
    case .mp4, .mov: "film"
    case .hevc: "film.stack"
    }
  }

  /// Formats that can hold transparency (JPG and BMP flatten onto white).
  public var keepsAlpha: Bool { imageType != nil && ![.jpg, .bmp].contains(self) }
  /// Formats that can hold EXIF photo info.
  public var keepsEXIF: Bool { [.jpg, .heic, .heif, .tiff, .avif, .png, .webp].contains(self) }
}

/// The engine call a petal maps to for one source kind.
public enum Op: Equatable, Sendable {
  case image(OutputID)          // still image → still image
  case imagesToPDF              // all dropped images → one PDF
  case pdfToImages(OutputID)    // one image per page
  case pdfToText
  case pdfToWord                // editable text (+ OCR for scans), layout may differ
  case documentToPDF            // Word / RTF → paginated PDF (HTML, Markdown, text, EPUB through TextDocs)
  case document(OutputID)       // documents ↔ each other; PDF → EPUB / Markdown / HTML (TextDocs)
  case sheet(OutputID)          // XLSX / CSV / TSV ↔ each other, → PDF (SheetEngine)
  case slidesToPDF              // PPTX → PDF, simple slides (SlidesEngine)
  case imageToText              // Vision text recognition → .txt
  case audio(OutputID)
  case video(OutputID)          // mp4 (H.264), hevc, mov; passthrough when the codecs allow
  case videoToGIF
  case gifToVideo(OutputID)     // mp4 / mov
  case extractAudio             // video → m4a
}

public enum Catalog {
  /// Default order per source kind (most common first). Smart order re-sorts by local use counts.
  public static func outputs(for kind: MediaKind) -> [OutputID] {
    switch kind {
    case .image: [.jpg, .png, .heic, .pdf, .webp, .avif, .tiff, .gif, .bmp, .heif, .txt]
    case .gif: [.mp4, .png, .jpg, .mov, .heic, .webp, .pdf, .tiff, .avif, .bmp]
    case .pdf: [.png, .jpg, .docx, .txt, .heic, .tiff, .epub, .md, .html]
    case .audio: [.m4a, .wav, .flac, .alac, .aiff, .caf]
    case .video: [.mp4, .mov, .hevc, .gif, .m4a]
    case .document: [.pdf, .docx, .txt, .html, .md, .epub]
    case .sheet: [.xlsx, .csv, .tsv, .pdf]
    case .slides: [.pdf]
    case .archive, .folder, .other: []
    }
  }

  /// The default order with the user's custom order on top: listed formats first (unknown ones dropped), the rest after.
  public static func ordered(_ kind: MediaKind, custom: [OutputID]) -> [OutputID] {
    let all = outputs(for: kind)
    var seen = Set<OutputID>()
    let head = custom.filter { all.contains($0) && seen.insert($0).inserted }
    return head + all.filter { !seen.contains($0) }
  }

  public static func op(_ output: OutputID, for kind: MediaKind) -> Op? {
    guard outputs(for: kind).contains(output) else { return nil }
    switch (kind, output) {
    case (.image, .pdf), (.gif, .pdf): return .imagesToPDF
    case (.image, .txt): return .imageToText
    case (.image, _): return .image(output)
    case (.gif, .mp4), (.gif, .mov): return .gifToVideo(output)
    case (.gif, _): return .image(output)
    case (.pdf, .txt): return .pdfToText
    case (.pdf, .docx): return .pdfToWord
    case (.document, .pdf): return .documentToPDF
    case (.document, _): return .document(output)
    case (.pdf, .epub), (.pdf, .md), (.pdf, .html): return .document(output)
    case (.sheet, _): return .sheet(output)
    case (.slides, .pdf): return .slidesToPDF
    case (.pdf, _): return .pdfToImages(output)
    case (.audio, _): return .audio(output)
    case (.video, .gif): return .videoToGIF
    case (.video, .m4a): return .extractAudio
    case (.video, _): return .video(output)
    default: return nil
    }
  }

  /// The format a file already is, so its petal is dimmed ("PNG → PNG" is never offered).
  public static func ownFormat(of url: URL) -> OutputID? {
    switch url.pathExtension.lowercased() {
    case "jpg", "jpeg", "jpe": .jpg
    case "tif", "tiff": .tiff
    case "aif", "aiff": .aiff
    case "m4v": .mp4
    case "htm": .html
    case "markdown": .md
    case let e: OutputID(rawValue: e).flatMap { $0 == .alac || $0 == .hevc ? nil : $0 }
    }
  }
}
