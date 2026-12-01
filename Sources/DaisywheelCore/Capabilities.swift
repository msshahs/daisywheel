import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The real format matrix on this Mac, built at launch by trying each encoder once on a tiny input.
/// No petal is shown for an output that failed here (no fake petals).
public struct Capabilities: Sendable, Equatable {
  public var outputs: Set<OutputID>

  public init(outputs: Set<OutputID>) { self.outputs = outputs }

  /// Everything, for tests and previews.
  public static let all = Capabilities(outputs: Set(OutputID.allCases))

  public func available(_ o: OutputID) -> Bool { outputs.contains(o) }

  /// About 50–150 ms on an M-series Mac (HEIC/AVIF encoder start-up dominates). Run it off the main thread.
  public static func probe() -> Capabilities {
    var ok = Set<OutputID>()
    let pixel = tinyImage()
    for o in OutputID.allCases {
      if let t = o.imageType {
        if let pixel, encodes(pixel, as: t) { ok.insert(o) }
      }
    }
    if let pixel, WebP.probe(pixel) { ok.insert(.webp) } // our own encoder (libwebp)
    ok.insert(.pdf) // Core Graphics PDF context: always present
    ok.insert(.txt) // PDFKit text layer
    ok.insert(.docx) // our own DOCX writer (DocEngine)
    ok.formUnion([.html, .md, .epub, .xlsx, .csv, .tsv]) // our own writers (TextDocs, SheetEngine)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-probe-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for o in [OutputID.m4a, .alac, .wav, .aiff, .flac, .caf] where AudioEngine.probe(o, in: dir) { ok.insert(o) }
    let presets = Set(AVAssetExportSession.allExportPresets())
    if presets.contains(AVAssetExportPresetHighestQuality) { ok.formUnion([.mp4, .mov]) }
    if presets.contains(AVAssetExportPresetHEVCHighestQuality) { ok.insert(.hevc) }
    if presets.contains(AVAssetExportPresetAppleM4A) { ok.insert(.m4a) }
    return Capabilities(outputs: ok)
  }

  static func encodes(_ image: CGImage, as type: UTType) -> Bool {
    let data = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dst, image, nil)
    guard CGImageDestinationFinalize(dst), data.length > 0 else { return false }
    // Read it back: an encoder that writes junk doesn't count.
    guard let src = CGImageSourceCreateWithData(data, nil) else { return false }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)?.width == image.width
  }

  static func tinyImage() -> CGImage? {
    guard let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    return ctx.makeImage()
  }
}
