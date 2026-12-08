import AppKit
import AVFoundation
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import DaisywheelCore

/// Synthetic fixtures for the Tools wheel, Zip and Word.
enum ToolFixture {
  /// A PDF whose pages each hold a big noisy picture, a line of text and a web link (an image-heavy scan-like file).
  static func heavyPDF(_ url: URL, pages: Int = 3) throws {
    let img = Fixture.image(2000, 1500)
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    for i in 1...pages {
      ctx.beginPage(mediaBox: &box)
      ctx.draw(img, in: CGRect(x: 36, y: 300, width: 540, height: 405))
      ctx.textPosition = CGPoint(x: 72, y: 200)
      CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Searchable page \(i)", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 24, nil)])), ctx)
      ctx.setURL(URL(string: "https://example.com/\(i)")! as CFURL, for: CGRect(x: 72, y: 190, width: 220, height: 30))
      ctx.endPage()
    }
    ctx.closePDF()
  }

  /// A one-page "scan": the words are pixels in a picture, with no text layer.
  static func scannedPDF(_ url: URL, text: String) throws {
    let w = 1224, h = 1584
    let bmp = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    bmp.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); bmp.fill(CGRect(x: 0, y: 0, width: w, height: h))
    bmp.textPosition = CGPoint(x: 120, y: 1300)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica-Bold" as CFString, 64, nil)])), bmp)
    let image = try #require(bmp.makeImage())
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    ctx.beginPage(mediaBox: &box); ctx.draw(image, in: box); ctx.endPage()
    ctx.beginPage(mediaBox: &box); ctx.draw(Fixture.image(400, 300), in: CGRect(x: 100, y: 300, width: 400, height: 300)); ctx.endPage() // a photo page
    ctx.closePDF()
  }

  /// scan.pdf as scripts/fixtures.swift makes it for manual testing: one 150 dpi picture of a letter, tilted, grey on off-white.
  static let scanLines = ["Daisywheel Scanned Letter", "Invoice 2026 for twelve boxes of fresh daisies.",
                          "Delivered to the flower market on Tuesday morning.", "Please pay within thirty days. Thank you."]
  static func handsOnScanPDF(_ url: URL) throws {
    let w = 1275, h = 1650
    let bmp = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    bmp.setFillColor(CGColor(red: 0.96, green: 0.95, blue: 0.91, alpha: 1)); bmp.fill(CGRect(x: 0, y: 0, width: w, height: h))
    bmp.rotate(by: 0.006)
    for (i, line) in scanLines.enumerated() {
      let font = CTFontCreateWithName((i == 0 ? "Times-Bold" : "Times-Roman") as CFString, i == 0 ? 44 : 30, nil)
      bmp.textPosition = CGPoint(x: 150, y: 1400 - i * 70)
      CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: font, .foregroundColor: CGColor(gray: 0.2, alpha: 1)])), bmp)
    }
    let image = try #require(bmp.makeImage())
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    ctx.beginPage(mediaBox: &box); ctx.draw(image, in: box); ctx.endPage()
    ctx.closePDF()
  }

  /// A rich document: a big bold heading, then `paragraphs` paragraphs of body text.
  static func document(paragraphs: Int) -> NSAttributedString {
    let s = NSMutableAttributedString(string: "Quarterly Report\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 28)])
    for i in 1...paragraphs {
      s.append(NSAttributedString(string: "Paragraph \(i) talks about daisies, petals and the sun in plain words so the layout has something to wrap. \n",
                                  attributes: [.font: NSFont(name: "Helvetica", size: 12)!]))
    }
    return s
  }

  static func zipEntry(_ name: String, _ text: String, mode: UInt32 = 0o100644) throws -> Data {
    var z = ZipWriter()
    try z.add(name, data: Data(text.utf8), mode: mode)
    return z.finalized()
  }
}

struct CompressImageTests {
  @Test func fitUnderHitsTheTargetKeepsOrientationAndInfo() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("big.jpg")
    var props = Fixture.cameraProps
    props[kCGImagePropertyOrientation] = 6
    props[kCGImageDestinationLossyCompressionQuality] = 1.0
    try Fixture.write(Fixture.image(3000, 2000), to: src, type: .jpeg, props: props)
    let inBytes = Compress.bytes(src)
    #expect(inBytes > 2_000_000)
    let r = try await ConvertJob.run([src], tool: .fit2, grants: [dir], fallback: dir)
    let out = try #require(r.outputs.first)
    #expect(out.lastPathComponent == "big (compressed).jpg")
    #expect(Compress.bytes(out) <= 2_000_000)
    let f = Facts.image(try #require(CGImageSourceCreateWithURL(out as CFURL, nil)))
    #expect(f.hasGPS == true && f.hasEXIF == true)
    #expect(r.changes.first?.contains("→") == true)
    let p = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(out as CFURL, nil)!, 0, nil) as! [CFString: Any]
    #expect((p[kCGImagePropertyOrientation] as? Int) == 6)
    print("fit2 JPEG:", r.changes.joined(separator: " · "))
  }

  @Test func presetsShrinkAndSmallestResizes() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("photo.heic")
    try Fixture.write(Fixture.image(4000, 3000), to: src, type: .heic, props: [kCGImageDestinationLossyCompressionQuality: 0.95])
    let small = try await ConvertJob.run([src], tool: .smaller, grants: [dir], fallback: dir)
    #expect(Compress.bytes(small.outputs[0]) < Compress.bytes(src))
    let smallest = try await ConvertJob.run([src], tool: .smallest, grants: [dir], fallback: dir)
    let f = Facts.image(CGImageSourceCreateWithURL(smallest.outputs[0] as CFURL, nil)!)
    #expect(f.width == 2560 && f.height == 1920)
    #expect(smallest.changes.contains("Resized to 2560×1920"))
    print("HEIC smaller:", small.changes[0], "· smallest:", smallest.changes[0])
  }

  @Test func pngStaysPngUnlessAnyFormat() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("shot.png")
    try Fixture.write(Fixture.image(3200, 2000), to: src, type: .png)
    let keep = try await ConvertJob.run([src], tool: .fit5, grants: [dir], fallback: dir)
    #expect(keep.outputs[0].pathExtension == "png" && Compress.bytes(keep.outputs[0]) <= 5_000_000)
    var o = ConvertOptions(); o.anyFormat = true
    let any = try await ConvertJob.run([src], tool: .smaller, options: o, grants: [dir], fallback: dir)
    #expect(any.outputs[0].pathExtension == "jpeg" || any.outputs[0].pathExtension == "jpg")
    #expect(any.changes.contains { $0.hasPrefix("Saved as JPG") })
    print("PNG fit5:", keep.changes[0], "· any format:", any.changes[0])
  }

  @Test func alreadySmallKeepsTheOriginal() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("tiny.jpg")
    try Fixture.write(Fixture.image(64, 64), to: src, type: .jpeg, props: [kCGImageDestinationLossyCompressionQuality: 0.4])
    let r = try await ConvertJob.run([src], tool: .smaller, grants: [dir], fallback: dir)
    #expect(r.outputs.isEmpty && r.changes[0].contains("kept the original"))
    let under = try await ConvertJob.run([src], tool: .fit1, grants: [dir], fallback: dir)
    #expect(under.outputs.isEmpty && under.changes[0].contains("already under"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["tiny.jpg"])
  }

  @Test func stripInfoRemovesCameraAndLocation() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("trip.jpg")
    var props = Fixture.cameraProps; props[kCGImageDestinationLossyCompressionQuality] = 1.0
    try Fixture.write(Fixture.image(1200, 900), to: src, type: .jpeg, props: props)
    var o = ConvertOptions(); o.stripInfo = true
    let r = try await ConvertJob.run([src], tool: .smaller, options: o, grants: [dir], fallback: dir)
    let f = Facts.image(CGImageSourceCreateWithURL(r.outputs[0] as CFURL, nil)!)
    #expect(f.hasGPS == false && f.hasEXIF == false)
    #expect(r.changes.contains("Camera info and location removed"))
  }

  @Test func estimatesForPresets() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("e.jpg")
    try Fixture.write(Fixture.image(2000, 1500), to: src, type: .jpeg, props: [kCGImageDestinationLossyCompressionQuality: 1.0])
    let e = SizeEstimator.compress(src, tools: [.smaller, .smallest, .fit5])
    let real = Compress.bytes(src)
    #expect(e[.smaller].map { $0 < real } == true)
    #expect(e[.fit5] == nil)
  }

  /// A big smooth photo; the old thumbnail-based guess said 2–3× the real "Smaller" size and didn't scale to a batch.
  @Test func presetEstimateIsCloseAndScalesToTheBatch() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("sky.jpg")
    let ctx = try #require(CGContext(data: nil, width: 6000, height: 4000, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let g = try #require(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(red: 1, green: 0.4, blue: 0.1, alpha: 1),
                                    CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)] as CFArray, locations: nil))
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 6000, y: 4000), options: [])
    try Fixture.write(try #require(ctx.makeImage()), to: src, type: .jpeg, props: [kCGImageDestinationLossyCompressionQuality: 1.0])
    let original = Compress.bytes(src)
    let e = SizeEstimator.compress(src, tools: [.smaller, .smallest])
    for tool in [ToolID.smaller, .smallest] {
      let real = Compress.bytes(try #require(try Compress.image(src, tool: tool, into: dir, base: "\(tool)")).url)
      let est = try #require(e[tool])
      #expect(est < original)
      #expect(abs(Double(est - real)) / Double(real) < 0.3, "\(tool): estimate \(est), real \(real)")
    }
    // 20 alike photos: the caption is the batch total, below the batch's own size.
    let batch = try #require(SizeEstimator.batch(e[.smaller]!, first: original, total: original * 20))
    #expect(batch == e[.smaller]! * 20 && batch < original * 20)
    #expect(SizeEstimator.batch(1, first: 0, total: 5) == nil)
  }

  /// Never a "smaller copy" figure when Compress would keep the original (already small).
  @Test func noEstimateWhenNothingWouldBeSaved() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("small.jpg")
    try Fixture.write(Fixture.image(2000, 1500), to: src, type: .jpeg, props: [kCGImageDestinationLossyCompressionQuality: 0.3])
    #expect(SizeEstimator.compress(src, tools: [.smaller])[.smaller] == nil)
  }

  /// A batch's result pill shows the batch's sizes, not the first file's.
  @Test func batchSummaryTotalsTheSizes() throws {
    let dir = try tempFolder()
    var results: [JobResult] = []
    for i in 0..<3 {
      let a = dir.appendingPathComponent("\(i).jpg"), b = dir.appendingPathComponent("\(i) small.jpg")
      try Data(count: 4_000_000).write(to: a); try Data(count: 3_000_000).write(to: b)
      results.append(JobResult(sources: [a], outputs: [b], beside: true, changes: [Compress.sizeLine(4_000_000, 3_000_000), "Same picture"]))
    }
    #expect(Compress.summary(results) == [Compress.sizeLine(12_000_000, 9_000_000), "Same picture"])
    #expect(Compress.summary(Array(results.prefix(1))) == results[0].changes) // one file: as before
  }
}

struct CompressPDFTests {
  @Test func compressKeepsPagesTextAndLinksAndShrinks() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("scan.pdf")
    try ToolFixture.heavyPDF(src)
    for tool in [ToolID.smaller, .smallest, .fit5] {
      let r = try await ConvertJob.run([src], tool: tool, grants: [dir], fallback: dir)
      let out = try #require(r.outputs.first)
      let a = try #require(PDFDocument(url: src)), b = try #require(PDFDocument(url: out))
      #expect(b.pageCount == 3)
      #expect(PDFEngine.words(b) == PDFEngine.words(a))
      #expect(b.string?.contains("Searchable page 2") == true)
      #expect(PDFEngine.links(b) == 3)
      #expect(Compress.bytes(out) < Compress.bytes(src) / 2)
      print("PDF \(tool):", r.changes.joined(separator: " · "))
    }
  }

  @Test func textOnlyPdfIsAlreadySmall() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("letter.pdf")
    try Fixture.pdf(src, pages: 2)
    let r = try await ConvertJob.run([src], tool: .smaller, grants: [dir], fallback: dir)
    #expect(r.outputs.isEmpty && r.changes[0].contains("already small"))
    let u = try await ConvertJob.run([src], tool: .fit5, grants: [dir], fallback: dir)
    #expect(u.outputs.isEmpty)
  }

  @Test func mergeSplitRotate() async throws {
    let dir = try tempFolder()
    let a = dir.appendingPathComponent("a.pdf"), b = dir.appendingPathComponent("b.pdf"), img = dir.appendingPathComponent("c.png")
    try Fixture.pdf(a, pages: 2); try Fixture.pdf(b, pages: 1)
    try Fixture.write(Fixture.image(300, 200), to: img, type: .png)
    let m = try await ConvertJob.run([a, img, b], tool: .merge, grants: [dir], fallback: dir)
    #expect(m.outputs[0].lastPathComponent == "a (merged).pdf")
    let merged = try #require(PDFDocument(url: m.outputs[0]))
    #expect(merged.pageCount == 4)
    #expect(merged.page(at: 1)?.string?.contains("page 2") == true && merged.page(at: 3)?.string?.contains("page 1") == true)

    let s = try await ConvertJob.run([m.outputs[0]], tool: .split, grants: [dir], fallback: dir)
    let parts = try FileManager.default.contentsOfDirectory(atPath: s.outputs[0].path).sorted()
    #expect(s.outputs[0].lastPathComponent == "a (merged) pages")
    #expect(parts == ["a (merged) 1.pdf", "a (merged) 2.pdf", "a (merged) 3.pdf", "a (merged) 4.pdf"])
    await #expect(throws: ConvertError.self) { try await ConvertJob.run([b], tool: .split, grants: [dir], fallback: dir) }

    let r = try await ConvertJob.run([a], tool: .rotate, grants: [dir], fallback: dir)
    let rotated = try #require(PDFDocument(url: r.outputs[0]))
    #expect(r.outputs[0].lastPathComponent == "a (rotated).pdf")
    #expect(rotated.page(at: 0)?.rotation == 90 && rotated.page(at: 1)?.rotation == 90)
    #expect(rotated.string?.contains("Daisywheel page 1") == true)
  }
}

@Suite(.serialized) struct CompressVideoTests {
  @Test func planKeepsOrShrinksTheSize() {
    let s = VideoEngine.compressPlan(.share, width: 3840, height: 2160, sourceBitrate: 50_000_000, fps: 30)
    #expect(s.width == 1920 && s.height == 1080 && s.bitrate == 8_000_000)
    let portrait = VideoEngine.compressPlan(.share, width: 2160, height: 3840, sourceBitrate: 50_000_000, fps: 30)
    #expect(portrait.width == 1080 && portrait.height == 1920)
    let small = VideoEngine.compressPlan(.smaller, width: 1279, height: 720, sourceBitrate: 10_000_000, fps: 30)
    #expect(small.width == 1280 && small.height == 720 && small.bitrate == 5_000_000)
  }

  @Test func compressKeepsLengthSoundAndShrinks() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("clip.mov")
    try await Fixture.movie(src, seconds: 3, width: 640, height: 480, sound: true, bitrate: 12_000_000)
    for tool in [ToolID.smaller, .share] {
      let r = try await ConvertJob.run([src], tool: tool, grants: [dir], fallback: dir)
      let out = try #require(r.outputs.first, "\(r.changes) \(Compress.bytes(src))")
      #expect(out.lastPathComponent.hasPrefix("clip (compressed)") && out.pathExtension == "mov")
      let a = try await VideoEngine.facts(src), b = try await VideoEngine.facts(out)
      #expect(abs((a.duration ?? 0) - (b.duration ?? 9)) <= 0.1)
      #expect(b.audioTracks == 1 && b.videoTracks == 1 && b.width == 640)
      #expect(Compress.bytes(out) < Compress.bytes(src))
      print("Video \(tool):", r.changes.joined(separator: " · "))
    }
  }
}

struct ZipTests {
  @Test func zipAndUnzipRoundTrip() throws {
    let dir = try tempFolder()
    let folder = dir.appendingPathComponent("Photos", isDirectory: true)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("inner"), withIntermediateDirectories: true)
    try write(String(repeating: "daisy ", count: 5000), to: folder.appendingPathComponent("a.txt"))
    try write("petal", to: folder.appendingPathComponent("inner/b.txt"))
    let note = dir.appendingPathComponent("note.txt")
    try write("hello", to: note)
    try (note as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)

    let one = try ConvertJob.zip([folder], grants: [dir], fallback: dir)
    #expect(one.outputs[0].lastPathComponent == "Photos.zip")
    let single = try ConvertJob.zip([note], grants: [dir], fallback: dir)
    #expect(single.outputs[0].lastPathComponent == "note.zip")
    #expect(try single.outputs[0].resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Red"])
    let many = try ConvertJob.zip([folder, note], grants: [dir], fallback: dir)
    #expect(many.outputs[0].lastPathComponent == "Archive.zip")
    print("Zip:", one.changes.joined(separator: " · "))

    // Unzip next to the zip: a zip holding one folder gives that folder ("Photos 2", never overwriting "Photos").
    let back = try ConvertJob.unzip(one.outputs[0], grants: [dir], fallback: dir)
    #expect(back.outputs[0].lastPathComponent == "Photos 2")
    #expect(try String(contentsOf: back.outputs[0].appendingPathComponent("inner/b.txt"), encoding: .utf8) == "petal")
    #expect(try Data(contentsOf: back.outputs[0].appendingPathComponent("a.txt")) == Data(contentsOf: folder.appendingPathComponent("a.txt")))
    let archive = try ConvertJob.unzip(many.outputs[0], grants: [dir], fallback: dir)
    #expect(archive.outputs[0].lastPathComponent == "Archive")
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: archive.outputs[0].path)) == ["Photos", "note.txt"])
  }

  @Test func zipSlipAndAbsoluteNamesAreRefusedAndNothingIsWritten() throws {
    let dir = try tempFolder(), out = try tempFolder()
    for name in ["../evil.txt", "a/../../evil.txt", "/tmp/evil.txt", "..\\evil.txt"] {
      let zip = dir.appendingPathComponent("bad.zip")
      try? FileManager.default.removeItem(at: zip)
      try ToolFixture.zipEntry(name, "pwned").write(to: zip)
      #expect(throws: ConvertError.self, "\(name)") { try ConvertJob.unzip(zip, grants: [out], fallback: out) }
    }
    #expect(!FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("evil.txt").path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    #expect(throws: ConvertError.self) { try ZipReader.safeComponents("x/../../y") }
    #expect(try ZipReader.safeComponents("./a/b.txt") == ["a", "b.txt"])
  }

  @Test func symlinksAreSkippedAndDamageIsCaught() throws {
    let dir = try tempFolder()
    let zip = dir.appendingPathComponent("link.zip")
    var z = ZipWriter()
    try z.add("folder/ok.txt", data: Data("fine".utf8))
    try z.add("folder/link", data: Data("/etc/passwd".utf8), mode: 0o120777) // a symlink entry
    try z.finalized().write(to: zip)
    let r = try ConvertJob.unzip(zip, grants: [dir], fallback: dir)
    #expect(r.changes.contains { $0.contains("1 link skipped") })
    #expect(!FileManager.default.fileExists(atPath: r.outputs[0].appendingPathComponent("link").path))
    // A flipped byte in the data fails the CRC check, and nothing is left behind.
    var bytes = try ToolFixture.zipEntry("x.txt", "hello hello hello")
    bytes[37] ^= 0xFF // inside the packed data (header 30 + name 5)
    let broken = dir.appendingPathComponent("broken.zip")
    try bytes.write(to: broken)
    let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).count
    #expect(throws: (any Error).self) { try ConvertJob.unzip(broken, grants: [dir], fallback: dir) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == before)
  }
}

struct WordTests {
  @Test func wordAndRtfBecomePagedPdfWithText() throws {
    let dir = try tempFolder()
    let doc = ToolFixture.document(paragraphs: 60)
    let rtf = dir.appendingPathComponent("report.rtf"), docx = dir.appendingPathComponent("report.docx")
    try doc.data(from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: rtf)
    try doc.data(from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: docx)
    for src in [rtf, docx] {
      let out = dir.appendingPathComponent(src.lastPathComponent + ".pdf")
      let lines = try DocEngine.toPDF(src, at: out, pageSize: "a4")
      let pdf = try #require(PDFDocument(url: out))
      #expect(pdf.pageCount >= 2, "\(src.lastPathComponent)")
      #expect(pdf.string?.contains("Quarterly Report") == true && pdf.string?.contains("Paragraph 60") == true)
      #expect(pdf.page(at: 0)?.bounds(for: .mediaBox).width.rounded() == 595)
      #expect(lines[0].hasSuffix("A4"))
    }
    #expect(DocEngine.pageSize("auto", document: nil, us: true) == DocEngine.letter)
    #expect(DocEngine.pageSize("auto", document: nil, us: false) == DocEngine.a4)
  }

  @Test func pdfBecomesEditableWordWithHeadings() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("memo.pdf")
    // Lay out a real document as a PDF first, then turn it back into Word.
    let rtf = dir.appendingPathComponent("memo.rtf")
    let doc = ToolFixture.document(paragraphs: 8)
    try doc.data(from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: rtf)
    try DocEngine.toPDF(rtf, at: src, pageSize: "letter")
    let r = try await ConvertJob.run([src], to: .docx, grants: [dir], fallback: dir)
    let out = try #require(r.outputs.first)
    #expect(out.lastPathComponent == "memo.docx")
    let back = try NSAttributedString(url: out, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
    #expect(back.string.contains("Quarterly Report"))
    #expect(back.string.contains("Paragraph 8 talks about daisies"))
    // Wrapped lines are joined into paragraphs again: about one paragraph per source paragraph.
    let paras = back.string.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    #expect(paras.count >= 9 && paras.count <= 12)
    let heading = (back.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    #expect((heading?.pointSize ?? 0) > 20)
    #expect(r.changes.first == "Editable text; layout may differ from the PDF")
  }

  @Test func scannedPageIsReadWithOCRAndPhotoPageKeptAsPicture() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("scan.pdf"), out = dir.appendingPathComponent("scan.docx")
    try ToolFixture.scannedPDF(src, text: "INVOICE 2026 DAISY")
    let lines = try DocEngine.toWord(src, at: out)
    let back = try NSAttributedString(url: out, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
    #expect(back.string.uppercased().contains("INVOICE"))
    #expect(back.string.contains("2026"))
    #expect(lines.contains { $0.contains("text recognition") } && lines.contains { $0.contains("Page 2 kept as a picture") })
    let names = try ZipReader(out).entries.map(\.name)
    #expect(names.contains("word/media/image1.jpeg"))
  }

  /// Regression: the fixture scan.pdf must come out as recognised paragraphs, not a lone picture.
  @Test func handsOnScanFixtureBecomesText() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("scan.pdf"), out = dir.appendingPathComponent("scan.docx")
    try ToolFixture.handsOnScanPDF(src)
    let lines = try DocEngine.toWord(src, at: out)
    #expect(lines.contains { $0.contains("Page 1 read with text recognition") })
    let zip = try ZipReader(out)
    let xmlURL = dir.appendingPathComponent("document.xml")
    try zip.extract(try #require(zip.entries.first { $0.name == "word/document.xml" }), to: xmlURL)
    let xml = try String(contentsOf: xmlURL, encoding: .utf8)
    #expect(xml.contains("<w:t"))
    for word in ["Daisywheel", "Invoice", "2026", "daisies", "Tuesday", "thirty"] { #expect(xml.contains(word), "missing \(word)") }
    #expect(!zip.entries.contains { $0.name.hasPrefix("word/media/") })
  }
}
