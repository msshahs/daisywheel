import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DaisywheelCore

/// A fresh temp folder per test; never touches user files.
func tempFolder() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("dw-tests-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

func write(_ text: String, to url: URL) throws { try Data(text.utf8).write(to: url) }

struct OutputTests {
  @Test func namesStepAndStayWithin255Bytes() {
    #expect(Output.name(base: "photo", ext: "jpg", attempt: 1) == "photo.jpg")
    #expect(Output.name(base: "photo", ext: "jpg", attempt: 3) == "photo 3.jpg")
    let long = String(repeating: "é", count: 200) // 400 bytes
    let n = Output.name(base: long, ext: "jpg", attempt: 12)
    #expect(n.utf8.count <= 255)
    #expect(n.hasSuffix(" 12.jpg"))
  }

  @Test func publishNeverOverwrites() throws {
    let dir = try tempFolder()
    try write("original", to: dir.appendingPathComponent("photo.jpg"))
    try write("second", to: dir.appendingPathComponent("photo 2.jpg"))
    let staged = dir.appendingPathComponent("staged.tmp")
    try write("new", to: staged)
    let out = try Output.publish(staged, into: dir, base: "photo", ext: "jpg")
    #expect(out.lastPathComponent == "photo 3.jpg")
    #expect(try String(contentsOf: dir.appendingPathComponent("photo.jpg"), encoding: .utf8) == "original")
    #expect(try String(contentsOf: dir.appendingPathComponent("photo 2.jpg"), encoding: .utf8) == "second")
    #expect(try String(contentsOf: out, encoding: .utf8) == "new")
    #expect(!FileManager.default.fileExists(atPath: staged.path))
  }

  @Test func publishRefusesToReplaceASymlink() throws {
    let dir = try tempFolder()
    let elsewhere = dir.appendingPathComponent("elsewhere.txt")
    try write("keep", to: elsewhere)
    try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("a.png"), withDestinationURL: elsewhere)
    let staged = dir.appendingPathComponent("s.tmp")
    try write("new", to: staged)
    let out = try Output.publish(staged, into: dir, base: "a", ext: "png")
    #expect(out.lastPathComponent == "a 2.png")
    #expect(try String(contentsOf: elsewhere, encoding: .utf8) == "keep")
  }

  @Test func publishMissingFolderThrows() throws {
    let dir = try tempFolder()
    let staged = dir.appendingPathComponent("s.tmp")
    try write("x", to: staged)
    #expect(throws: OutputError.self) { try Output.publish(staged, into: dir.appendingPathComponent("nope"), base: "a", ext: "png") }
  }

  @Test func stagingIsOnTheDestinationVolume() throws {
    let dir = try tempFolder()
    let staging = Output.stagingFolder(for: dir)
    let vol = { (u: URL) in try u.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
    #expect(try vol(staging) == vol(dir))
    try? FileManager.default.removeItem(at: staging)
  }

  @Test func copiesDatesTagsAndXattrs() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("src.heic"), dst = dir.appendingPathComponent("dst.jpg")
    try write("a", to: src); try write("b", to: dst)
    let created = Date(timeIntervalSince1970: 1_500_000_000), modified = Date(timeIntervalSince1970: 1_600_000_000)
    try FileManager.default.setAttributes([.creationDate: created, .modificationDate: modified], ofItemAtPath: src.path)
    try (src as NSURL).setResourceValue(["Red", "Trip"], forKey: .tagNamesKey)
    let whereFrom = Data("x".utf8)
    _ = whereFrom.withUnsafeBytes { setxattr(src.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, $0.count, 0, 0) }

    try Output.copyAttributes(from: src, to: dst)

    let attrs = try FileManager.default.attributesOfItem(atPath: dst.path)
    #expect(attrs[.creationDate] as? Date == created)
    #expect(attrs[.modificationDate] as? Date == modified)
    let tags = try dst.resourceValues(forKeys: [.tagNamesKey]).tagNames
    #expect(Set(tags ?? []) == ["Red", "Trip"])
    #expect(getxattr(dst.path, "com.apple.metadata:kMDItemWhereFroms", nil, 0, 0, 0) == 1)
  }

  @Test func checkSourceRejectsFoldersAndSymlinks() throws {
    let dir = try tempFolder()
    let file = dir.appendingPathComponent("f.png")
    try write("x", to: file)
    let link = dir.appendingPathComponent("l.png")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    try Output.checkSource(file)
    #expect(throws: OutputError.notARegularFile) { try Output.checkSource(dir) }
    #expect(throws: OutputError.notARegularFile) { try Output.checkSource(link) }
  }

  @Test func destinationPrefersGrantedSourceFolder() {
    let dl = URL(fileURLWithPath: "/Users/u/Downloads")
    let grants = [URL(fileURLWithPath: "/Users/u")]
    #expect(Output.destination(forSourceFolder: URL(fileURLWithPath: "/Users/u/Desktop"), grants: grants, fallback: dl) == (URL(fileURLWithPath: "/Users/u/Desktop"), true))
    let ext = Output.destination(forSourceFolder: URL(fileURLWithPath: "/Volumes/Card/DCIM"), grants: grants, fallback: dl)
    #expect(ext.folder == dl && !ext.beside)
  }
}

struct FolderGrantsTests {
  @Test func coveringMatchesWholeComponents() {
    let docs = URL(fileURLWithPath: "/Users/u/Docs")
    #expect(FolderGrants.covering(URL(fileURLWithPath: "/Users/u/Docs"), in: [docs]) == docs)
    #expect(FolderGrants.covering(URL(fileURLWithPath: "/Users/u/Docs/a/b/"), in: [docs]) == docs)
    #expect(FolderGrants.covering(URL(fileURLWithPath: "/Users/u/Docs2"), in: [docs]) == nil)
    #expect(FolderGrants.covering(URL(fileURLWithPath: "/Users/u"), in: [docs]) == nil)
    #expect(FolderGrants.covering(URL(fileURLWithPath: "/Users/u/Docs/../Other"), in: [docs]) == nil)
  }

  @Test func bookmarksSurviveReloadAndDropLostOnes() throws {
    let suite = "dw-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let dir = try tempFolder(), gone = try tempFolder()

    let grants = FolderGrants(defaults: defaults)
    try grants.add(dir)
    try grants.add(gone)
    try FileManager.default.removeItem(at: gone)

    let reloaded = FolderGrants(defaults: defaults)
    reloaded.load()
    #expect(reloaded.folders.map(\.standardizedFileURL.path).contains(dir.standardizedFileURL.path))
    #expect(reloaded.folders.count + reloaded.lost == 2)
    try reloaded.add(gone.deletingLastPathComponent()) // the temp root
    let before = reloaded.folders.count
    reloaded.remove(at: 0)
    #expect(reloaded.folders.count == before - 1)
    reloaded.remove(at: 99) // out of range: no-op
    reloaded.removeAll()
    #expect(reloaded.folders.isEmpty)
  }
}

struct ImageConverterTests {
  func makePNG(at url: URL, alpha: Bool, width: Int = 8, height: Int = 8) throws {
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue))
    if !alpha { ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
    let dst = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dst, try #require(ctx.makeImage()), nil)
    #expect(CGImageDestinationFinalize(dst))
  }

  func firstPixel(_ url: URL) throws -> [UInt8] {
    let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
    var px = [UInt8](repeating: 0, count: 4)
    let ctx = try #require(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return px
  }

  func type(of url: URL) -> String? {
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? }
  }

  @Test func pngToJpegAndBack() throws {
    let dir = try tempFolder()
    let png = dir.appendingPathComponent("a.png"), jpg = dir.appendingPathComponent("a.jpg"), back = dir.appendingPathComponent("b.png")
    try makePNG(at: png, alpha: false)
    try ImageEngine.convert(png, to: .jpg, at: jpg)
    #expect(type(of: jpg) == UTType.jpeg.identifier)
    try ImageEngine.convert(jpg, to: .png, at: back)
    #expect(type(of: back) == UTType.png.identifier)
    #expect(try firstPixel(back)[0] > 240) // still red
  }

  @Test func transparentPngBecomesWhiteJpeg() throws {
    let dir = try tempFolder()
    let png = dir.appendingPathComponent("t.png"), jpg = dir.appendingPathComponent("t.jpg")
    try makePNG(at: png, alpha: true)
    try ImageEngine.convert(png, to: .jpg, at: jpg)
    #expect(try firstPixel(jpg).prefix(3).allSatisfy { $0 > 240 })
  }

  @Test func corruptInputThrows() throws {
    let dir = try tempFolder()
    let bad = dir.appendingPathComponent("bad.heic")
    try write("not an image", to: bad)
    #expect(throws: ConvertError.unreadable) { try ImageEngine.convert(bad, to: .jpg, at: dir.appendingPathComponent("o.jpg")) }
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("o.jpg").path))
  }

  @Test func heicEncodeDecodeRoundTrip() throws {
    // HEIC input is the main real-world case; make one with ImageIO (encode works on Apple silicon).
    let dir = try tempFolder()
    let png = dir.appendingPathComponent("p.png"), heic = dir.appendingPathComponent("p.heic"), jpg = dir.appendingPathComponent("p.jpg")
    try makePNG(at: png, alpha: false, width: 64, height: 64)
    let src = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
    let dst = try #require(CGImageDestinationCreateWithURL(heic as CFURL, UTType.heic.identifier as CFString, 1, nil))
    CGImageDestinationAddImageFromSource(dst, src, 0, nil)
    #expect(CGImageDestinationFinalize(dst))
    try ImageEngine.convert(heic, to: .jpg, at: jpg)
    #expect(type(of: jpg) == UTType.jpeg.identifier)
  }
}

struct ConvertJobTests {
  @Test func grantedFolderGetsOutputBesideSourceUngrantedGoesToFallback() async throws {
    let src = try tempFolder(), fallback = try tempFolder()
    let png = src.appendingPathComponent("shot.png")
    try ImageConverterTests().makePNG(at: png, alpha: false)
    let before = try Data(contentsOf: png)
    try (png as NSURL).setResourceValue(["Blue"], forKey: .tagNamesKey)

    let beside = try await ConvertJob.run([png], to: .jpg, grants: [src], fallback: fallback)
    #expect(beside.beside && beside.outputs[0] == src.appendingPathComponent("shot.jpg"))
    #expect(try beside.outputs[0].resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Blue"])

    let again = try await ConvertJob.run([png], to: .jpg, grants: [src], fallback: fallback)
    #expect(again.outputs[0].lastPathComponent == "shot 2.jpg")

    let away = try await ConvertJob.run([png], to: .jpg, grants: [], fallback: fallback)
    #expect(!away.beside && away.outputs[0] == fallback.appendingPathComponent("shot.jpg"))

    #expect(try Data(contentsOf: png) == before) // the original is never modified
    let left = try FileManager.default.contentsOfDirectory(atPath: src.path).sorted()
    #expect(left == ["shot 2.jpg", "shot.jpg", "shot.png"]) // no staging leftovers
  }
}

@Suite struct ImageFormatTests {
  @Test func ownFormatIsDetectedSoItsPetalIsDimmed() {
    let f = { (e: String) in Catalog.ownFormat(of: URL(fileURLWithPath: "/x/a." + e)) }
    #expect(f("PNG") == .png)
    #expect(f("jpeg") == .jpg)
    #expect(f("jpg") == .jpg)
    #expect(f("heic") == .heic)
    #expect(f("tif") == .tiff)
    #expect(f("aif") == .aiff)
    #expect(f("m4v") == .mp4)
    #expect(f("pdf") == .pdf)
    #expect(f("xyz") == nil)
    #expect(f("alac") == nil) // not a real extension
  }

  @Test(arguments: [OutputID.heic, .tiff, .gif, .bmp, .avif, .png, .jpg]) func stillTargetsEncode(_ f: OutputID) throws {
    try #require(Capabilities.encodes(Capabilities.tinyImage()!, as: f.imageType!))
    let dir = try tempFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = dir.appendingPathComponent("in.png")
    try ImageConverterTests().makePNG(at: src, alpha: false)
    let out = dir.appendingPathComponent("out." + f.ext)
    try ImageEngine.convert(src, to: f, at: out)
    let back = CGImageSourceCreateWithURL(out as CFURL, nil)
    #expect(back.flatMap { CGImageSourceGetType($0) as String? } == f.imageType!.identifier)
  }
}

@Suite struct WindowPlacementTests {
  @Test func centredAndSlightlyHigh() {
    let p = WindowPlacement.centred(size: CGSize(width: 760, height: 640), in: CGRect(x: 0, y: 0, width: 1512, height: 944))
    #expect(p.x == 376)
    #expect(p.y > (944 - 640) / 2 && p.y + 640 <= 944)
  }
  @Test func tooBigStaysInside() {
    let v = CGRect(x: 1512, y: 0, width: 800, height: 600)
    let p = WindowPlacement.centred(size: CGSize(width: 900, height: 700), in: v)
    #expect(p.x == v.minX && p.y == v.minY)
  }
}
