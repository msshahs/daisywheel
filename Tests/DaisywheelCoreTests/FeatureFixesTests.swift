import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DaisywheelCore

/// 1.0.1 feature-test fixes (scripts/feature-check.sh found them).
struct FeatureFixesTests {
  static func folder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }
  static func picture(_ url: URL, _ type: UTType, props: [CFString: Any] = [:]) {
    let ctx = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
    let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, ctx.makeImage()!, props as CFDictionary)
    _ = CGImageDestinationFinalize(d)
  }

  /// A lossless HEIC copy kept DateTimeOriginal, so No Metadata always failed on HEIC photos.
  @Test func noMetadataCleansHEIC() async throws {
    let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let heic = dir.appendingPathComponent("p.heic")
    Self.picture(heic, .heic, props: [kCGImagePropertyOrientation: 6,
                                      kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:08 10:00:00", kCGImagePropertyExifLensModel: "Lens"],
                                      kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Make", kCGImagePropertyTIFFModel: "Model"]])
    let out = dir.appendingPathComponent("out", isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let r = try await ConvertJob.run([heic], tool: .stripMetadata, grants: [], into: out)
    let p = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(r.outputs[0] as CFURL, nil)!, 0, nil) as! [CFString: Any]
    #expect(!Facts.hasPersonalEXIF(p))
    #expect(p[kCGImagePropertyOrientation] as? Int == 6)
  }

  @Test func gifStripSaysThereIsNothingToRemove() async throws {
    let dir = try Self.folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let gif = dir.appendingPathComponent("a.gif"); Self.picture(gif, .gif)
    await #expect(throws: ConvertError.limit("A GIF holds no location or camera info: there is nothing to remove.")) {
      try await ConvertJob.run([gif], tool: .stripLocation, grants: [], into: dir)
    }
    #expect(WheelPlanner.tools(kinds: [.gif]).main.isEmpty)
  }

  /// A read-only folder we may use falls back to Downloads; errors read in plain words.
  @Test func readOnlyFolderFallsBack() async throws {
    let dir = try Self.folder(), downloads = try Self.folder()
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path); try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: downloads) }
    let png = dir.appendingPathComponent("p.png"); Self.picture(png, .png)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    #expect(Output.destination(forSourceFolder: dir, grants: [dir], fallback: downloads) == (downloads, false))
    let r = try await ConvertJob.run([png], to: .jpg, grants: [dir], fallback: downloads)
    #expect(!r.beside && r.outputs[0].deletingLastPathComponent().standardizedFileURL == downloads.standardizedFileURL)
    #expect(OutputError.notWritable("Permission denied").localizedDescription == "Couldn't save the copy here (Permission denied).")
  }
}
