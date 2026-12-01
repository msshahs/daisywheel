import AVFoundation
import CoreServices
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import DaisywheelCore

private func png(_ url: URL, _ w: Int = 64, _ h: Int = 48, orientation: Int = 1) throws {
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
  let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(d, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
  #expect(CGImageDestinationFinalize(d))
}

struct ShelfTests {
  @Test func survivesRelaunchKeepsOrderAndDedupes() throws {
    let dir = try tempFolder(), d = UserDefaults(suiteName: "dw-shelf-\(UUID())")!
    let a = dir.appendingPathComponent("a.txt"), b = dir.appendingPathComponent("b.txt"), sub = dir.appendingPathComponent("Sub", isDirectory: true)
    try write("a", to: a); try write("b", to: b); try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let shelf = ShelfStore(defaults: d, securityScoped: false)
    #expect(shelf.add([b, a, sub]) == 3)
    #expect(shelf.add([a]) == 0) // already there
    // "Relaunch": a new store over the same defaults resolves the same files, in the same order.
    let again = ShelfStore(defaults: d, securityScoped: false)
    again.load()
    #expect(again.items.map(\.lastPathComponent) == ["b.txt", "a.txt", "Sub"])
    again.remove([a])
    #expect(again.items.map(\.lastPathComponent) == ["b.txt", "Sub"])
    // A file that is gone is dropped and counted, never shown broken.
    try FileManager.default.removeItem(at: b)
    again.load()
    #expect(again.items.map(\.lastPathComponent) == ["Sub"] && again.lost == 1)
    again.clear()
    #expect(again.items.isEmpty)
    #expect(FileManager.default.fileExists(atPath: a.path)) // the shelf never touches originals
  }

  @Test func followsAFileThatWasMoved() throws {
    let dir = try tempFolder(), d = UserDefaults(suiteName: "dw-shelf-\(UUID())")!
    let a = dir.appendingPathComponent("a.txt"); try write("a", to: a)
    let shelf = ShelfStore(defaults: d, securityScoped: false)
    shelf.add([a])
    let moved = dir.appendingPathComponent("renamed.txt")
    try FileManager.default.moveItem(at: a, to: moved)
    shelf.load()
    #expect(shelf.items.map(\.lastPathComponent) == ["renamed.txt"])
  }

  @Test func shakeNeedsFourQuickReversals() {
    var s = ShakeDetector()
    var t = 0.0
    func stroke(_ to: Double) -> Bool { t += 0.08; return s.feed(x: to, at: t) }
    let first = s.feed(x: 0, at: 0)
    #expect(!first)
    // Slow, small wobble: never a shake.
    for x in [10.0, 0, 12, 2, 11, 0, 9, 1] { let fired = stroke(x); #expect(!fired) }
    // Four big quick reversals: one shake.
    var fired = 0
    for x in [60.0, 0, 60, 0, 60, 0] where stroke(x) { fired += 1 }
    #expect(fired == 1)
    // Reversals spread over seconds don't add up.
    s.reset(); t = 0
    var late = false
    for x in [60.0, 0, 60, 0, 60] { t += 0.5; late = late || s.feed(x: x, at: t) }
    #expect(!late)
  }
}

struct FolderTests {
  /// root/a.png, root/2024/b.png, root/2024/Trip/c.png, root/notes.txt, root/.hidden.png, root/App.app/x.png
  func tree() throws -> URL {
    let root = try tempFolder().appendingPathComponent("Photos", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: root.appendingPathComponent("2024/Trip"), withIntermediateDirectories: true)
    try fm.createDirectory(at: root.appendingPathComponent("App.app"), withIntermediateDirectories: true)
    try png(root.appendingPathComponent("a.png")); try png(root.appendingPathComponent("2024/b.png")); try png(root.appendingPathComponent("2024/Trip/c.png"))
    try png(root.appendingPathComponent(".hidden.png")); try png(root.appendingPathComponent("App.app/x.png"))
    try write("hi", to: root.appendingPathComponent("notes.txt"))
    return root
  }

  @Test func scanSkipsHiddenAndPackagesAndCountsKinds() throws {
    let root = try tree()
    let s = FolderWalk.scan(root)
    #expect(s.files.map(\.lastPathComponent).sorted() == ["a.png", "b.png", "c.png", "notes.txt"])
    #expect(s.kinds[.image] == 3 && s.kinds[.document] == 1 && s.dominant == .image && !s.truncated)
    #expect(s.count(.convert(.jpg)) == 3 && s.count(.tool(.smaller)) == 3)
    #expect(s.count(.convert(.png)) == 0) // they already are PNGs: nothing to do
    #expect(FolderWalk.relativeFolders(root.appendingPathComponent("2024/Trip/c.png"), in: root) == ["2024", "Trip"])
    #expect(FolderWalk.scan(root, limit: 2).truncated)
  }

  @Test func convertsIntoAMirrorBesideTheFolder() async throws {
    let root = try tree(), parent = root.deletingLastPathComponent()
    let r = try await ConvertJob.folder(root, item: .convert(.jpg), grants: [parent], fallback: parent)
    #expect(r.beside && r.outputs.count == 1 && r.outputs[0].lastPathComponent == "Photos (converted)")
    let out = r.outputs[0]
    let made = FolderWalk.scan(out).files.map { (FolderWalk.relativeFolders($0, in: out) + [$0.lastPathComponent]).joined(separator: "/") }.sorted()
    #expect(made == ["2024/Trip/c.jpg", "2024/b.jpg", "a.jpg"])
    #expect(r.changes.first == "3 of 4 files saved in a folder")
    #expect(r.changes.contains { $0.hasPrefix("1 skipped") })
    // Again: a second mirror, never mixed into the first.
    let again = try await ConvertJob.folder(root, item: .convert(.jpg), grants: [parent], fallback: parent)
    #expect(again.outputs[0].lastPathComponent == "Photos (converted) 2")
    // Originals untouched.
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("2024/b.png").path))
  }

  @Test func refusesTooManyFilesAndFoldersWithNothingToDo() async throws {
    let root = try tree(), parent = root.deletingLastPathComponent()
    await #expect(throws: ConvertError.self) { try await ConvertJob.folder(root, item: .convert(.jpg), grants: [parent], fallback: parent, limit: 2) }
    await #expect(throws: ConvertError.self) { try await ConvertJob.folder(root, item: .convert(.m4a), grants: [parent], fallback: parent) }
    #expect(!FileManager.default.fileExists(atPath: parent.appendingPathComponent("Photos (converted)").path))
  }

  @Test func folderWheelFollowsContentsAndLimit() throws {
    let caps = Capabilities(outputs: Set(OutputID.allCases))
    let root = try tree()
    let pages = FolderWalk.pages(scan: FolderWalk.scan(root), caps: caps)
    #expect(pages.map(\.kind) == [.convert, .tools, .actions])
    #expect(pages[0].items.first == .convert(.jpg))
    #expect(!pages[1].items.contains(.tool(.merge)))
    #expect(FolderWalk.pages(scan: nil, caps: caps).map(\.kind) == [.convert, .tools, .actions]) // unknown: photos
    var big = FolderWalk.Scan(); big.truncated = true
    #expect(FolderWalk.pages(scan: big, caps: caps).map(\.kind) == [.actions])
    #expect(!pages[2].items.contains(.action(.rename)))
  }
}

struct WatchTests {
  let folder = URL(fileURLWithPath: "/Users/me/Desktop")
  let new = WatchFilter.created | WatchFilter.isFile

  @Test func onlyNewSourceFilesDirectlyInside() {
    let paths = ["/Users/me/Desktop/Screenshot 1.png", "/Users/me/Desktop/photo.heic", "/Users/me/Desktop/.Screenshot 2.png",
                 "/Users/me/Desktop/sub/inner.png", "/Users/me/Desktop/Screenshot 1.png", "/Users/me/Desktop/old.png"]
    let flags = [new, new, new, new, new, WatchFilter.removed | WatchFilter.isFile]
    let got = WatchFilter.candidates(paths: paths, flags: flags, folder: folder, preset: .pngToJPG, produced: [])
    #expect(got.map(\.lastPathComponent) == ["Screenshot 1.png"]) // deduped, no hidden temp, no subfolder, no removal
    let dirFlag = WatchFilter.created | UInt32(kFSEventStreamEventFlagItemIsDir)
    #expect(WatchFilter.candidates(paths: ["/Users/me/Desktop/x.png"], flags: [dirFlag], folder: folder, preset: .pngToJPG, produced: []).isEmpty)
    #expect(WatchFilter.candidates(paths: ["/Users/me/Desktop/x.png"], flags: [WatchFilter.renamed | WatchFilter.isFile], folder: folder,
                                   preset: .pngToJPG, produced: []).count == 1) // the screenshot tool renames its temp file in
  }

  @Test func neverReprocessesItsOwnOutputs() {
    for p in WatchPreset.allCases { #expect(!p.sources.contains(p.output.ext), "\(p) can't feed itself") }
    let out = "/Users/me/Desktop/photo.jpg"
    #expect(WatchFilter.candidates(paths: [out], flags: [new], folder: folder, preset: .heicToJPG, produced: []).isEmpty)
    let heic = "/Users/me/Desktop/photo.heic"
    #expect(WatchFilter.candidates(paths: [heic], flags: [new], folder: folder, preset: .heicToJPG, produced: [heic]).isEmpty)
    // HEIC preset outputs feed nothing; the JPG+PNG → HEIC preset's output isn't one of its sources either.
    #expect(WatchFilter.candidates(paths: ["/Users/me/Desktop/a.heic"], flags: [new], folder: folder, preset: .imagesToHEIC, produced: []).isEmpty)
  }

  @Test func screenshotsPresetOnlyTakesScreenshots() throws {
    let dir = try tempFolder()
    let shot = dir.appendingPathComponent("Screenshot 2026-11-28.png"), plain = dir.appendingPathComponent("logo.png")
    let tagged = dir.appendingPathComponent("Bildschirmfoto.png")
    for u in [shot, plain, tagged] { try png(u) }
    setxattr(tagged.path, "com.apple.metadata:kMDItemIsScreenCapture", [1], 1, 0, 0)
    let got = WatchFilter.candidates(paths: [shot, plain, tagged].map(\.path), flags: [new, new, new], folder: dir,
                                     preset: .screenshotsToJPG, produced: [], isScreenshot: WatchFilter.isScreenshot)
    #expect(Set(got.map(\.lastPathComponent)) == ["Screenshot 2026-11-28.png", "Bildschirmfoto.png"])
  }

  @Test func fsEventsSeeANewFileAndIgnoreOurOwnWrites() async throws {
    let dir = try tempFolder().resolvingSymlinksInPath()
    final class Box: @unchecked Sendable { var paths: [String] = []; let lock = NSLock()
      func add(_ p: [String]) { lock.lock(); paths += p; lock.unlock() }
      var all: [String] { lock.lock(); defer { lock.unlock() }; return paths } }
    let box = Box()
    let w = FolderWatcher { paths, _ in box.add(paths) }
    w.start([dir], latency: 0.2)
    defer { w.stop() }
    try await Task.sleep(for: .milliseconds(300))
    // Our own write: IgnoreSelf means FSEvents never reports it to us (this is the test process writing).
    try png(dir.appendingPathComponent("mine.png"))
    try await Task.sleep(for: .seconds(1.2))
    #expect(!box.all.contains { $0.hasSuffix("mine.png") })
    // Another process's write (like the screenshot tool's) is reported.
    let touch = Process(); touch.executableURL = URL(fileURLWithPath: "/usr/bin/touch"); touch.arguments = [dir.appendingPathComponent("theirs.png").path]
    try touch.run(); touch.waitUntilExit()
    try await Task.sleep(for: .seconds(1.2))
    #expect(box.all.contains { $0.hasSuffix("theirs.png") })
    #expect(w.isRunning)
  }

  @Test func settleWaitsForTwoEqualSizes() {
    #expect(WatchSettle.step(size: nil, lastSize: nil, tries: 0) == .wait)
    #expect(WatchSettle.step(size: 0, lastSize: 0, tries: 3) == .wait)        // still empty
    #expect(WatchSettle.step(size: 10, lastSize: nil, tries: 0) == .wait)     // first look
    #expect(WatchSettle.step(size: 20, lastSize: 10, tries: 1) == .wait)      // still growing
    #expect(WatchSettle.step(size: 20, lastSize: 20, tries: 2) == .ready)
    #expect(WatchSettle.step(size: 30, lastSize: 20, tries: WatchSettle.maxTries) == .giveUp)
    #expect(WatchSettle.latency + WatchSettle.interval <= 1) // was 1.5 s + 1 s checks (~5 s seen)
  }

  /// A file another process writes in steps is picked up 1–2 s after its last byte, never mid-copy.
  @Test func watchPicksUpACopyWithinTwoSeconds() async throws {
    let dir = try tempFolder().resolvingSymlinksInPath()
    let file = dir.appendingPathComponent("shot.png")
    final class Box: @unchecked Sendable { var first: Date?; let lock = NSLock()
      func hit() { lock.lock(); if first == nil { first = Date() }; lock.unlock() }
      var at: Date? { lock.lock(); defer { lock.unlock() }; return first } }
    let box = Box()
    let w = FolderWatcher { paths, _ in if paths.contains(where: { $0.hasSuffix("shot.png") }) { box.hit() } }
    w.start([dir]) // the app's latency
    defer { w.stop() }
    try await Task.sleep(for: .milliseconds(300))
    // Another process writes 3 chunks 0.25 s apart (a slow copy), like Finder or AirDrop.
    let sh = Process(); sh.executableURL = URL(fileURLWithPath: "/bin/sh")
    sh.arguments = ["-c", "for i in 1 2 3; do head -c 200000 /dev/zero >> '\(file.path)'; sleep 0.25; done"]
    try sh.run()
    var seen: Date?
    for _ in 0..<40 where seen == nil { try await Task.sleep(for: .milliseconds(100)); seen = box.at }
    let event = try #require(seen)
    // The app's settle loop, at its real interval.
    var last: Int?, tries = 0, ready: Date?
    while ready == nil {
      let size = WatchSettle.size(file)
      switch WatchSettle.step(size: size, lastSize: last, tries: tries) {
      case .ready: ready = Date()
      case .giveUp: Issue.record("gave up"); return
      case .wait: last = size; tries += 1; try await Task.sleep(for: .seconds(WatchSettle.interval))
      }
    }
    sh.waitUntilExit()
    let done = try #require(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
    #expect(WatchSettle.size(file) == 600_000) // never mid-copy
    #expect(ready!.timeIntervalSince(done) < 2.0)
    #expect(event.timeIntervalSince(done) < 1.0)
  }
}

struct RenameAndActionsTests {
  /// Rename asks first; the field, preview and remembered pattern.
  @Test func renameSheetStartsWithTheNameAndPreviews() {
    #expect(NameTemplate.initial(names: ["pic"], last: "{name}-{w}x{h}") == "pic")            // one file: its own name
    #expect(NameTemplate.initial(names: ["a", "b"], last: "{date} {name}") == "{date} {name}") // batch: the last pattern
    #expect(NameTemplate.initial(names: ["a", "b"], last: "Holiday") == "{name} {n}")          // a typed name isn't a pattern
    #expect(NameTemplate.isPattern("{name}-{w}x{h}") && !NameTemplate.isPattern("Holiday"))
    let pic = NameTemplate.Values(name: "pic", ext: "jpg", width: 1600, height: 1600, index: 1)
    #expect(NameTemplate.preview("pic", first: pic, count: 1) == "pic.jpg")
    #expect(NameTemplate.preview("{name}-{w}x{h}", first: pic, count: 1) == "pic-1600x1600.jpg")
    #expect(NameTemplate.preview("Holiday", first: pic, count: 3) == "Holiday 1.jpg + 2 more")   // a batch gets numbers
    #expect(NameTemplate.effective("Holiday", count: 1) == "Holiday")
    #expect(NameTemplate.preview("x", first: .init(name: "Makefile", ext: ""), count: 1) == "x")
  }

  @Test func templatesRenderAndTidy() {
    let d = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .current, year: 2026, month: 11, day: 28).date!
    var v = NameTemplate.Values(name: "beach", ext: "jpg", width: 4032, height: 3024, date: d, index: 3)
    #expect(NameTemplate.render(NameTemplate.standard, v) == "beach-4032x3024")
    #expect(NameTemplate.render("{date} {name} ({n})", v) == "2026-11-28 beach (3)")
    #expect(NameTemplate.render("{name}/{ext}:x", v) == "beach-jpg-x")
    v.width = nil; v.height = nil
    #expect(NameTemplate.render(NameTemplate.standard, v) == "beach")         // a song has no size: no dangling "-x"
    #expect(NameTemplate.render("{w}-{h}--", v) == "beach")                  // nothing left: keep the name
    #expect(NameTemplate.render("trip_{n}_{w}", v) == "trip_3")
  }

  @Test func valuesComeFromThePictureAsShown() throws {
    let dir = try tempFolder(), url = dir.appendingPathComponent("p.png")
    try png(url, 64, 48, orientation: 6) // stored landscape, shown portrait
    let v = NameTemplate.values(for: url, index: 1)
    #expect(v.width == 48 && v.height == 64 && v.name == "p" && v.date != nil)
  }

  @Test func renameCopyMoveNeverOverwrite() throws {
    let dir = try tempFolder(), dest = dir.appendingPathComponent("Dest", isDirectory: true)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    let a = dir.appendingPathComponent("a.txt"), taken = dir.appendingPathComponent("b.txt")
    try write("a", to: a); try write("b", to: taken)
    let r = try FileActions.rename(a, to: "b")
    let kept = try String(contentsOf: taken, encoding: .utf8)
    #expect(r.lastPathComponent == "b 2.txt" && kept == "b")
    try write("old", to: dest.appendingPathComponent("b 2.txt"))
    let copies = try FileActions.copy([r], into: dest)
    #expect(copies.map(\.lastPathComponent) == ["b 2 2.txt"] && FileManager.default.fileExists(atPath: r.path))
    let moves = try FileActions.move([r], into: dest)
    #expect(moves.map(\.to.lastPathComponent) == ["b 2 3.txt"] && !FileManager.default.fileExists(atPath: r.path))
    #expect(try String(contentsOf: dest.appendingPathComponent("b 2.txt"), encoding: .utf8) == "old")
    #expect(FileActions.terminalFolder(for: dest) == dest && FileActions.terminalFolder(for: taken) == dir)
  }
}

struct ClipboardTests {
  func pngData() throws -> Data { let u = try tempFolder().appendingPathComponent("c.png"); try png(u); return try Data(contentsOf: u) }

  @Test func imageBecomesJPGPNGAndPDF() throws {
    let items = [ClipItem(type: UTType.png.identifier, data: try pngData())]
    #expect(ClipboardConvert.content(types: items.map(\.type)) == .image)
    let jpg = try ClipboardConvert.convert(items, to: .jpg)
    #expect(jpg.type == UTType.jpeg.identifier && CGImageSourceGetType(CGImageSourceCreateWithData(jpg.data as CFData, nil)!) as String? == UTType.jpeg.identifier)
    let pdf = try ClipboardConvert.convert(items, to: .pdf)
    #expect(PDFDocument(data: pdf.data)?.pageCount == 1)
    let back = try ClipboardConvert.convert([pdf], to: .png)
    #expect(CGImageSourceCreateWithData(back.data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } != nil)
  }

  @Test func richTextBecomesTextAndPDFButNotAPicture() throws {
    let rtf = NSAttributedString(string: "Hello clipboard").rtf(from: NSRange(location: 0, length: 15), documentAttributes: [:])!
    let items = [ClipItem(type: UTType.rtf.identifier, data: rtf), ClipItem(type: UTType.utf8PlainText.identifier, data: Data("Hello clipboard".utf8))]
    #expect(ClipboardConvert.content(types: items.map(\.type)) == .text)
    #expect(String(decoding: try ClipboardConvert.convert(items, to: .text).data, as: UTF8.self) == "Hello clipboard")
    let pdf = try ClipboardConvert.convert(items, to: .pdf)
    #expect(PDFDocument(data: pdf.data)?.string?.contains("Hello clipboard") == true)
    #expect(throws: ConvertError.self) { try ClipboardConvert.convert(items, to: .png) }
    #expect(throws: ConvertError.self) { try ClipboardConvert.convert([], to: .png) }
    #expect(ClipboardConvert.targets(for: .text) == [.pdf, .text] && ClipboardConvert.content(types: ["com.example.x"]) == .nothing)
  }
}

struct IntentParsingTests {
  @Test func formatsByNameAliasOrExtension() {
    #expect(IntentParsing.output("JPEG") == .jpg && IntentParsing.output(" .jpg ") == .jpg && IntentParsing.output("Word") == .docx)
    #expect(IntentParsing.output("tif") == .tiff && IntentParsing.output("h.265") == .hevc && IntentParsing.output("PNG") == .png)
    #expect(IntentParsing.output("mkv") == nil && IntentParsing.output("") == nil)
  }

  @Test func sizesInDecimalUnits() {
    #expect(IntentParsing.bytes("5") == 5_000_000 && IntentParsing.bytes("5 MB") == 5_000_000 && IntentParsing.bytes("4.5mb") == 4_500_000)
    #expect(IntentParsing.bytes("500 KB") == 500_000 && IntentParsing.bytes("2,5 MB") == 2_500_000 && IntentParsing.bytes("1 GB") == 1_000_000_000)
    #expect(IntentParsing.bytes("0") == nil && IntentParsing.bytes("5 TB") == nil && IntentParsing.bytes("five") == nil && IntentParsing.bytes("1 KB") == nil)
  }

  @Test func anyFitTargetIsHonoured() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("big.png")
    try png(src, 1200, 900)
    var o = ConvertOptions(); o.fitBytes = 20_000; o.anyFormat = true
    let r = try await ConvertJob.run([src], tool: .fit5, options: o, grants: [dir], fallback: dir)
    #expect(r.outputs.count == 1 && Compress.bytes(r.outputs[0]) <= 20_000)
  }
}

struct SongTagTests {
  /// A tagged M4A source (title, artist, artwork) converted to each format: tags travel where the container allows.
  @Test func tagsAndArtworkTravelToM4AAndALAC() async throws {
    let dir = try tempFolder()
    let raw = dir.appendingPathComponent("raw.m4a"), src = dir.appendingPathComponent("song.m4a")
    do { // the file is finished when AVAudioFile goes away
      let f = try AVAudioFile(forWriting: raw, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2],
                              commonFormat: .pcmFormatFloat32, interleaved: false)
      let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 44_100)!; b.frameLength = 44_100
      try f.write(from: b)
      f.close()
    }
    let art = dir.appendingPathComponent("art.png"); try png(art)
    func item(_ k: AVMetadataKey, _ v: NSCopying & NSObjectProtocol) -> AVMetadataItem { let m = AVMutableMetadataItem(); m.keySpace = .common; m.key = k.rawValue as NSString; m.value = v; return m }
    let ex = AVAssetExportSession(asset: AVURLAsset(url: raw), presetName: AVAssetExportPresetPassthrough)!
    ex.metadata = [item(.commonKeyTitle, "Daisy Song" as NSString), item(.commonKeyArtist, "Bloom" as NSString), item(.commonKeyArtwork, try Data(contentsOf: art) as NSData)]
    try await ex.export(to: src, as: .m4a)

    for o in [OutputID.alac, .m4a] {
      let out = dir.appendingPathComponent("out-\(o.rawValue).m4a")
      let lines = try await AudioEngine.convert(src, to: o, at: out)
      let keys = try await AVURLAsset(url: out).load(.commonMetadata).compactMap(\.commonKey)
      #expect(keys.contains(.commonKeyTitle) && keys.contains(.commonKeyArtist) && keys.contains(.commonKeyArtwork), "\(o)")
      #expect(lines.contains("Song info and artwork kept"))
      #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".untagged-out-\(o.rawValue).m4a").path))
    }
    let wav = dir.appendingPathComponent("out.wav")
    #expect(try await AudioEngine.convert(src, to: .wav, at: wav).contains("Song info not kept: macOS can't write tags into WAV"))
    let caf = dir.appendingPathComponent("out.caf")
    #expect(try await AudioEngine.convert(src, to: .caf, at: caf).contains("Song info kept; artwork isn't (CAF has no place for it)"))
  }
}

struct WebPTests {
  @Test func roundTripsThroughImageIOWithSizeOrientationAndAlpha() async throws {
    #expect(Capabilities.probe().available(.webp))
    let dir = try tempFolder(), src = dir.appendingPathComponent("turned.png")
    try png(src, 64, 48, orientation: 6) // shown 48 × 64
    let r = try await ConvertJob.run([src], to: .webp, grants: [dir], fallback: dir)
    let out = try #require(r.outputs.first)
    #expect(out.pathExtension == "webp")
    let s = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
    #expect(CGImageSourceGetType(s) as String? == UTType.webP.identifier)
    let p = try #require(CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any])
    #expect(p[kCGImagePropertyPixelWidth] as? Int == 48 && p[kCGImagePropertyPixelHeight] as? Int == 64)
    // A half-transparent pixel stays half transparent (straight alpha handed to libwebp).
    let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.5)); ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    let data = try WebP.encode(ctx.makeImage()!, quality: 0.9)
    let back = try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    #expect(back.alphaInfo != .none && back.alphaInfo != .noneSkipLast)
    let big = CGContext(data: nil, width: 16_384, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
    #expect(throws: ConvertError.self) { try WebP.encode(big, quality: 0.9) }
  }
}

/// The Paste As shortcut recorder's rules.
struct KeyComboTests {
  let K = KeyCombo.self

  @Test func needsCommandControlOrOption() {
    #expect(KeyCombo(keyCode: 9, modifiers: 0, key: "v") == nil)
    #expect(KeyCombo(keyCode: 9, modifiers: K.shift, key: "v") == nil)          // ⇧ alone would steal typing
    #expect(KeyCombo(keyCode: 58, modifiers: K.command, key: "") == nil)        // a bare modifier key
    #expect(KeyCombo(keyCode: 9, modifiers: K.shift | K.option, key: "v")?.display == "⌥⇧V")
    #expect(KeyCombo(keyCode: 35, modifiers: K.command | K.control, key: "p")?.display == "⌃⌘P")
  }

  @Test func formatsInApplesOrderAndNamesSpecialKeys() {
    let all = KeyCombo(keyCode: 49, modifiers: K.command | K.shift | K.option | K.control, key: " ")!
    #expect(all.display == "⌃⌥⇧⌘Space")
    #expect(all.spoken == "Control Option Shift Command Space")
    #expect(KeyCombo(keyCode: 122, modifiers: K.option, key: "\u{F704}")!.display == "⌥F1")
    #expect(KeyCombo(keyCode: 126, modifiers: K.control, key: "\u{F700}")!.display == "⌃↑")
    #expect(KeyCombo.pasteAsDefault.display == "⌃⌥V")
  }

  @Test func storesAndLoadsIncludingTheOldPresets() {
    let c = KeyCombo(keyCode: 11, modifiers: K.control | K.command, key: "b")!
    #expect(KeyCombo.load(c.stored) == c)
    #expect(KeyCombo.load(nil) == .pasteAsDefault)
    #expect(KeyCombo.load("ctrlOptV") == .pasteAsDefault)
    #expect(KeyCombo.load("ctrlOptCmdV")?.display == "⌃⌥⌘V")
    #expect(KeyCombo.load("shiftOptV")?.display == "⌥⇧V")
    #expect(KeyCombo.load(KeyCombo.off) == nil)
    #expect(KeyCombo.load("9,0,V") == .pasteAsDefault)                          // invalid stored value: back to default
    #expect(KeyCombo.load("43,4352,,")?.key == ",")                          // a comma key survives the format
  }

  @Test func warnsAboutSystemAndAppShortcuts() {
    #expect(KeyCombo(keyCode: 49, modifiers: K.command, key: " ")!.conflict?.contains("Spotlight") == true)
    #expect(KeyCombo(keyCode: 21, modifiers: K.command | K.shift, key: "4")!.conflict?.contains("screenshots") == true)
    #expect(KeyCombo(keyCode: 9, modifiers: K.command, key: "v")!.conflict?.contains("most apps") == true)
    #expect(KeyCombo.pasteAsDefault.conflict == nil)
    #expect(KeyCombo(keyCode: 35, modifiers: K.control | K.option, key: "p")!.conflict == nil)
  }
}

/// Gentle tips: at most once a day, never repeated, off switch.
struct TipsTests {
  @Test func onceADayNeverTwiceAndOff() throws {
    let name = "tips-\(UUID().uuidString)", d = try #require(UserDefaults(suiteName: name))
    defer { d.removePersistentDomain(forName: name) }
    let day0 = Date(timeIntervalSince1970: 1_800_000_000)
    let first = Tips.take(d, now: day0)
    #expect(first == Tips.all[0].text)
    #expect(Tips.take(d, now: day0.addingTimeInterval(3_600)) == nil)          // same day: nothing
    #expect(Tips.take(d, now: day0.addingTimeInterval(86_400)) == Tips.all[1].text) // next day: the next tip
    d.set(false, forKey: "tips")
    #expect(Tips.take(d, now: day0.addingTimeInterval(9 * 86_400)) == nil)     // switched off
    d.set(true, forKey: "tips")
    var seen = Set([Tips.all[0].text, Tips.all[1].text])
    for day in 2..<40 { if let t = Tips.take(d, now: day0.addingTimeInterval(Double(day) * 86_400)) { #expect(seen.insert(t).inserted) } }
    #expect(seen.count == Tips.all.count)                                         // each once, then never again
  }
}
