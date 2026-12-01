// Sandbox self-test: runs every engine on synthetic files inside its own sandbox container, with the app's
// entitlements. Proves the frameworks work under the sandbox without touching the screen or user files.
// Built and run by scripts/sandbox-selftest.sh; never shipped in the app.
import AppKit
import AVFoundation
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString)", isDirectory: true)
let src = root.appendingPathComponent("in", isDirectory: true), out = root.appendingPathComponent("out", isDirectory: true)
try fm.createDirectory(at: src, withIntermediateDirectories: true)
try fm.createDirectory(at: out, withIntermediateDirectories: true)
print("sandboxed:", ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil, "temp:", fm.temporaryDirectory.path)
print("staging for out:", Output.stagingFolder(for: out).path)

func image(_ w: Int, _ h: Int) -> CGImage {
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  ctx.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
  return ctx.makeImage()!
}
let photo = src.appendingPathComponent("photo.heic")
let d = CGImageDestinationCreateWithURL(photo as CFURL, UTType.heic.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d, image(400, 300), [kCGImagePropertyOrientation: 6] as CFDictionary); _ = CGImageDestinationFinalize(d)
let gif = src.appendingPathComponent("anim.gif")
let g = CGImageDestinationCreateWithURL(gif as CFURL, UTType.gif.identifier as CFString, 5, nil)!
for _ in 0..<5 { CGImageDestinationAddImage(g, image(64, 48), [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary) }
_ = CGImageDestinationFinalize(g)
let pdf = src.appendingPathComponent("doc.pdf")
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
let pc = CGContext(pdf as CFURL, mediaBox: &box, nil)!
for i in 1...2 {
  pc.beginPage(mediaBox: &box); pc.textPosition = CGPoint(x: 72, y: 700)
  CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Page \(i)", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 24, nil)])), pc)
  pc.endPage()
}
pc.closePDF()
let wav = src.appendingPathComponent("tone.wav")
let af = try AVAudioFile(forWriting: wav, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                                      AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
let buf = AVAudioPCMBuffer(pcmFormat: af.processingFormat, frameCapacity: 96_000)!; buf.frameLength = 96_000
for c in 0..<2 { for i in 0..<96_000 { buf.floatChannelData![c][i] = 0.3 * sin(Float(i) * 0.05) } }
try af.write(from: buf); af.close()

var failures = 0
func job(_ label: String, _ body: () async throws -> JobResult) async {
  do {
    let r = try await body()
    print("PASS", label, "→", r.outputs.map(\.lastPathComponent).joined(separator: ", "), r.changes.isEmpty ? "" : "· " + r.changes.joined(separator: "; "))
  } catch { failures += 1; print("FAIL", label, "→", error.localizedDescription) }
}
for o in [OutputID.jpg, .png, .avif, .tiff, .gif, .bmp, .pdf] { await job("HEIC → \(o.label)") { try await ConvertJob.run([photo], to: o, grants: [src], fallback: out) } }
await job("GIF → MP4") { try await ConvertJob.run([gif], to: .mp4, grants: [src], fallback: out) }
let mp4 = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil).first { $0.pathExtension == "mp4" }!
for o in [OutputID.mov, .hevc, .gif] { await job("MP4 → \(o.label)") { try await ConvertJob.run([mp4], to: o, grants: [], fallback: out) } }
await job("PDF → PNG pages") { try await ConvertJob.run([pdf], to: .png, grants: [src], fallback: out) }
await job("PDF → TXT") { try await ConvertJob.run([pdf], to: .txt, grants: [src], fallback: out) }
for o in [OutputID.m4a, .alac, .flac, .aiff, .caf] { await job("WAV → \(o.label)") { try await ConvertJob.run([wav], to: o, grants: [src], fallback: out) } }
await job("No Location") { try await ConvertJob.run([photo], tool: .stripLocation, grants: [src], fallback: out) }

// Tools wheel: compress, fit under, PDF tools, video compress; Actions: zip / unzip; Convert: Word ↔ PDF.
func noisy(_ w: Int, _ h: Int) -> CGImage {
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  let px = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
  var x: UInt64 = 7
  for i in 0..<(w * h * 4) { x = x &* 6364136223846793005 &+ 1442695040888963407; px[i] = UInt8(truncatingIfNeeded: x >> 58) &+ UInt8(i / 4 % w * 200 / w) }
  return ctx.makeImage()!
}
let big = src.appendingPathComponent("big.jpg")
let bd = CGImageDestinationCreateWithURL(big as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(bd, noisy(3000, 2000), [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary); _ = CGImageDestinationFinalize(bd)
for t in [ToolID.smaller, .smallest, .fit2] { await job("Compress JPG \(t.label)") { try await ConvertJob.run([big], tool: t, grants: [src], fallback: out) } }
let heavy = src.appendingPathComponent("heavy.pdf")
let hc = CGContext(heavy as CFURL, mediaBox: &box, nil)!
for i in 1...2 {
  hc.beginPage(mediaBox: &box); hc.draw(noisy(1600, 1200), in: CGRect(x: 36, y: 300, width: 540, height: 405)); hc.textPosition = CGPoint(x: 72, y: 200)
  CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Searchable \(i)", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 24, nil)])), hc)
  hc.setURL(URL(string: "https://example.com")! as CFURL, for: CGRect(x: 72, y: 190, width: 200, height: 30)); hc.endPage()
}
hc.closePDF()
for t in [ToolID.smaller, .smallest, .fit5, .rotate, .split] { await job("PDF \(t.label)") { try await ConvertJob.run([heavy], tool: t, grants: [src], fallback: out) } }
await job("PDF Merge") { try await ConvertJob.run([heavy, pdf, photo], tool: .merge, grants: [src], fallback: out) }
// A camera-like clip (640×480, 12 Mbps H.264) so the HEVC writer really runs in the sandbox.
let cam = src.appendingPathComponent("camera.mov")
do {
  let w = try AVAssetWriter(outputURL: cam, fileType: .mov)
  let vi = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 480,
                                                                  AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000]])
  let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vi, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                                                   kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 480])
  w.add(vi); w.startWriting(); w.startSession(atSourceTime: .zero)
  for f in 0..<60 {
    while !vi.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    let c = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb!),
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    c.draw(noisy(640, 480), in: CGRect(x: f * 4 - 120, y: 0, width: 760, height: 480))
    CVPixelBufferUnlockBaseAddress(pb!, [])
    ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30))
  }
  vi.markAsFinished(); await w.finishWriting()
}
await job("Video Compress (camera clip)") { try await ConvertJob.run([cam], tool: .smaller, grants: [src], fallback: out) }
await job("Video Compress") { try await ConvertJob.run([mp4], tool: .smaller, grants: [src], fallback: out) }
await job("Video Share") { try await ConvertJob.run([mp4], tool: .share, grants: [src], fallback: out) }
await job("Zip") { try ConvertJob.zip([photo, pdf, wav], grants: [src], fallback: out) }
let archive = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil).first { $0.pathExtension == "zip" }!
await job("Unzip") { try ConvertJob.unzip(archive, grants: [src], fallback: out) }
// Zip-slip: a "../" name must be refused and nothing written.
var evil = Data([0x50, 0x4b, 0x03, 0x04]) // built by hand: one stored entry named "../evil.txt"
func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)] }
func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24)] }
let ename = Array("../evil.txt".utf8), body = Array("pwned".utf8)
var crcv: UInt32 = 0xffff_ffff
for b in body { crcv ^= UInt32(b); for _ in 0..<8 { crcv = crcv & 1 != 0 ? 0xedb8_8320 ^ (crcv >> 1) : crcv >> 1 } }
crcv = ~crcv
evil += le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(crcv) + le32(5) + le32(5) + le16(ename.count) + le16(0) + ename + body
let cdStart = evil.count
evil += le32(0x02014b50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(crcv) + le32(5) + le32(5)
evil += le16(ename.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(0) + ename
evil += le32(0x06054b50) + le16(0) + le16(0) + le16(1) + le16(1) + le32(UInt32(evil.count - cdStart)) + le32(UInt32(cdStart)) + le16(0)
let evilZip = src.appendingPathComponent("evil.zip"); try evil.write(to: evilZip)
do { _ = try ConvertJob.unzip(evilZip, grants: [src], fallback: out); failures += 1; print("FAIL zip-slip was unpacked") }
catch { print(fm.fileExists(atPath: root.appendingPathComponent("evil.txt").path) ? "FAIL zip-slip wrote a file" : "PASS zip-slip refused →", error.localizedDescription) }
let rtf = src.appendingPathComponent("letter.rtf")
let doc = NSMutableAttributedString(string: "Dear Daisy\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 24)])
for i in 1...40 { doc.append(NSAttributedString(string: "Line \(i) of a letter about petals and the sun.\n", attributes: [.font: NSFont.systemFont(ofSize: 12)])) }
try doc.data(from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: src.appendingPathComponent("letter.docx"))
try doc.data(from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: rtf)
await job("Word → PDF") { try await ConvertJob.run([src.appendingPathComponent("letter.docx")], to: .pdf, grants: [src], fallback: out) }
await job("RTF → PDF") { try await ConvertJob.run([rtf], to: .pdf, grants: [src], fallback: out) }
await job("PDF → Word") { try await ConvertJob.run([pdf], to: .docx, grants: [src], fallback: out) }
// A scan: text as pixels only, so Vision must read it inside the sandbox.
let scan = src.appendingPathComponent("scan.pdf")
let sb = CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
sb.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); sb.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584)); sb.textPosition = CGPoint(x: 120, y: 1300)
CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "SANDBOX OCR WORKS", attributes: [.font: CTFontCreateWithName("Helvetica-Bold" as CFString, 64, nil)])), sb)
let sc = CGContext(scan as CFURL, mediaBox: &box, nil)!
sc.beginPage(mediaBox: &box); sc.draw(sb.makeImage()!, in: box); sc.endPage(); sc.closePDF()
await job("Scan PDF → Word (OCR)") {
  let r = try await ConvertJob.run([scan], to: .docx, grants: [src], fallback: out)
  let text = try NSAttributedString(url: r.outputs[0], options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil).string
  guard text.uppercased().contains("OCR") else { throw ConvertError.checkFailed(["OCR found: \(text)"]) }
  return r
}
// Inside the sandbox: WebP, song tags, folder mirror, shelf bookmarks, rename / copy / move, clipboard, FSEvents.
await job("HEIC → WebP (libwebp)") { try await ConvertJob.run([photo], to: .webp, grants: [src], fallback: out) }
let tagged = src.appendingPathComponent("tagged.m4a")
do {
  let ex = AVAssetExportSession(asset: AVURLAsset(url: try await ConvertJob.run([wav], to: .m4a, grants: [src], fallback: out).outputs[0]), presetName: AVAssetExportPresetPassthrough)!
  let t = AVMutableMetadataItem(); t.keySpace = .common; t.key = AVMetadataKey.commonKeyTitle.rawValue as NSString; t.value = "Selftest" as NSString
  ex.metadata = [t]
  try await ex.export(to: tagged, as: .m4a)
}
await job("Tagged M4A → ALAC (tags kept)") {
  let r = try await ConvertJob.run([tagged], to: .alac, grants: [src], fallback: out)
  guard r.changes.contains(where: { $0.hasPrefix("Song info") && $0.contains("kept") }) else { throw ConvertError.checkFailed(r.changes) }
  return r
}
let tree = src.appendingPathComponent("Album", isDirectory: true)
try fm.createDirectory(at: tree.appendingPathComponent("Day 2"), withIntermediateDirectories: true)
try fm.copyItem(at: photo, to: tree.appendingPathComponent("a.heic")); try fm.copyItem(at: photo, to: tree.appendingPathComponent("Day 2/b.heic"))
await job("Folder → JPG mirror") {
  let r = try await ConvertJob.folder(tree, item: .convert(.jpg), grants: [src], fallback: out)
  guard fm.fileExists(atPath: r.outputs[0].appendingPathComponent("Day 2/b.jpg").path) else { throw ConvertError.checkFailed(["no mirrored subfolder"]) }
  return r
}
func check(_ label: String, _ ok: () throws -> Bool) {
  do { if try ok() { print("PASS", label) } else { failures += 1; print("FAIL", label) } } catch { failures += 1; print("FAIL", label, "→", error.localizedDescription) }
}
check("Shelf: security-scoped bookmarks survive a new store") {
  let d = UserDefaults(suiteName: "selftest-shelf")!; d.removePersistentDomain(forName: "selftest-shelf")
  let shelf = ShelfStore(defaults: d)
  shelf.add([photo, tree])
  let again = ShelfStore(defaults: d); again.load()
  return again.items.map(\.lastPathComponent) == ["photo.heic", "Album"]
}
check("Rename, Copy to, Move to") {
  let dest = src.appendingPathComponent("Dest", isDirectory: true); try fm.createDirectory(at: dest, withIntermediateDirectories: true)
  let c = try FileActions.copy([photo], into: dest)
  let r = try FileActions.rename(c[0], to: NameTemplate.render(NameTemplate.standard, NameTemplate.values(for: c[0], index: 1)))
  let m = try FileActions.move([r], into: src)
  return r.lastPathComponent == "photo-300x400.heic" && m.count == 1 && fm.fileExists(atPath: m[0].to.path)
}
check("Clipboard: picture → JPG, PDF; text → PDF") {
  let pngData = try Data(contentsOf: try await_png())
  let items = [ClipItem(type: UTType.png.identifier, data: pngData)]
  let pdfOut = try ClipboardConvert.convert(items, to: .pdf)
  let textPDF = try ClipboardConvert.convert([ClipItem(type: UTType.utf8PlainText.identifier, data: Data("sandbox".utf8))], to: .pdf)
  return try ClipboardConvert.convert(items, to: .jpg).data.count > 0 && pdfOut.data.count > 0 && textPDF.data.count > 0
}
func await_png() throws -> URL {
  let u = src.appendingPathComponent("clip.png")
  if !fm.fileExists(atPath: u.path) {
    let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, image(40, 30), nil); _ = CGImageDestinationFinalize(d)
  }
  return u
}
// FSEvents in the sandbox: our own writes are ignored (IgnoreSelf); a child process's write is seen and passes the filter.
do {
  final class Seen: @unchecked Sendable { var paths: [String] = []; var flags: [UInt32] = []; let lock = NSLock()
    func add(_ p: [String], _ f: [UInt32]) { lock.lock(); paths += p; flags += f; lock.unlock() } }
  let seen = Seen()
  let watched = src.appendingPathComponent("Watched", isDirectory: true).resolvingSymlinksInPath()
  try fm.createDirectory(at: watched, withIntermediateDirectories: true)
  let w = FolderWatcher { p, f in seen.add(p, f) }
  w.start([watched], latency: 0.2)
  try await Task.sleep(for: .milliseconds(300))
  try Data([1]).write(to: watched.appendingPathComponent("ours.png"))
  let touch = Process(); touch.executableURL = URL(fileURLWithPath: "/usr/bin/touch"); touch.arguments = [watched.appendingPathComponent("Screenshot 1.png").path]
  try touch.run(); touch.waitUntilExit()
  try await Task.sleep(for: .seconds(1.5))
  w.stop()
  seen.lock.lock(); let p = seen.paths, f = seen.flags; seen.lock.unlock()
  let picked = WatchFilter.candidates(paths: p, flags: f, folder: watched, preset: .screenshotsToJPG, produced: [], isScreenshot: WatchFilter.isScreenshot)
  let ok = !p.contains { $0.hasSuffix("ours.png") } && picked.map(\.lastPathComponent) == ["Screenshot 1.png"]
  if ok { print("PASS FSEvents in the sandbox: own write ignored, new screenshot picked") } else { failures += 1; print("FAIL FSEvents →", p) }
}

// Tools inside the sandbox: every editor's engine, the one-drop edits (Vision included), Copy Text and a recipe.
let words = src.appendingPathComponent("words.png")
do {
  let ctx = CGContext(data: nil, width: 1000, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 1000, height: 300)); ctx.textPosition = CGPoint(x: 40, y: 120)
  CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Sandbox Daisy 42", attributes: [.font: CTFontCreateWithName("Helvetica-Bold" as CFString, 80, nil)])), ctx)
  let d = CGImageDestinationCreateWithURL(words as CFURL, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(d, ctx.makeImage()!, nil); _ = CGImageDestinationFinalize(d)
}
let edits: [(String, URL, Edit, ToolID)] = [
  ("Resize 50 %", photo, .resize(.percent(50)), .resize), ("Crop", photo, .crop(NRect(x: 0.1, y: 0.1, w: 0.5, h: 0.5)), .crop),
  ("Rotate + flip", photo, .turn(quarters: 1, flipH: true, flipV: false), .turn),
  ("Redact (finds text)", words, .redact(boxes: [], faces: true, text: true, style: .black), .redact),
  ("Annotate", photo, .annotate([Mark(kind: .arrow, rect: NRect(x: 0.1, y: 0.1, w: 0.5, h: 0.5))]), .annotate),
  ("Background", words, .background(.sun, padding: 0.1), .background),
  ("PDF Organize", pdf, .pages([1, 0]), .organize), ("PDF Extract", pdf, .extract([1]), .extract),
  ("Video Trim", mp4, .trim(start: 0.1, end: 0.4), .trim), ("Video Crop", mp4, .cropVideo(NRect(x: 0, y: 0, w: 0.5, h: 0.5)), .crop),
  ("Video Speed 2×", mp4, .speed(2), .speed), ("Video Snapshot", mp4, .snapshot(at: 0.3), .snapshot),
  ("Audio Normalize −16 LUFS", wav, .normalize(lufs: -16), .normalize), ("Audio Trim", wav, .trim(start: 0.2, end: 1.5), .trim),
  ("Audio Mono", wav, .channels(mono: true), .channels),
]
for (label, file, edit, tool) in edits { await job(label) { try await ConvertJob.run([file], edit: edit, tool: tool, grants: [src], fallback: out) } }
await job("Remove Background (Vision; a plain test picture may have no subject)") {
  do { return try await ConvertJob.run([photo], edit: .removeBackground, tool: .removeBackground, grants: [src], fallback: out) }
  catch ConvertError.limit(let why) where why.contains("No clear subject") { return JobResult(sources: [photo], outputs: [], beside: true, changes: ["model ran: " + why]) }
}
check("Copy Text (Vision OCR) reads the words") { try ConvertJob.copyText([words]).contains("Daisy") }
await job("Picture → TXT") { try await ConvertJob.run([words], to: .txt, grants: [src], fallback: out) }
await job("Recipe Web JPG") { try await ConvertJob.run([photo], recipe: .webJPG, grants: [src], fallback: out) }

// Documents inside the sandbox: documents, sheets and slides (our own readers and writers).
func ooxmlRels(_ items: [(String, String, String)]) -> String {
  "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
    + items.map { "<Relationship Id=\"\($0.0)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/\($0.1)\" Target=\"\($0.2)\"/>" }.joined()
    + "</Relationships>"
}
func zipFile(_ url: URL, _ parts: [(String, Data)]) throws {
  var z = ZipWriter()
  for (name, data) in parts { try z.add(name, data: data, compress: name != "mimetype") }
  try z.finalized().write(to: url)
}
let md = src.appendingPathComponent("guide.md")
try Data("# Guide\n\nSome **bold** text and a [link](https://example.com).\n\n- one\n- two\n\n```\ncode()\n```\n".utf8).write(to: md)
let csv = src.appendingPathComponent("people.csv")
try Data("name,note,score\r\n\"Smith, John\",\"said \"\"hi\"\"\",3.5\r\nAda,\"two\nlines\",42\r\n".utf8).write(to: csv)
let sml = "http://schemas.openxmlformats.org/spreadsheetml/2006/main", rns = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
let xlsx = src.appendingPathComponent("scores.xlsx")
try zipFile(xlsx, [
  ("_rels/.rels", Data(ooxmlRels([("rId1", "officeDocument", "xl/workbook.xml")]).utf8)),
  ("xl/workbook.xml", Data("<workbook xmlns=\"\(sml)\" xmlns:r=\"\(rns)\"><sheets><sheet name=\"S\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>".utf8)),
  ("xl/_rels/workbook.xml.rels", Data(ooxmlRels([("rId1", "worksheet", "worksheets/sheet1.xml"), ("rId2", "sharedStrings", "sharedStrings.xml")]).utf8)),
  ("xl/sharedStrings.xml", Data("<sst xmlns=\"\(sml)\"><si><t>Name</t></si><si><t>Ada</t></si></sst>".utf8)),
  ("xl/worksheets/sheet1.xml", Data("<worksheet xmlns=\"\(sml)\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c></row><row r=\"2\"><c r=\"A2\" t=\"s\"><v>1</v></c><c r=\"B2\"><v>42</v></c></row></sheetData></worksheet>".utf8)),
])
let pptx = src.appendingPathComponent("deck.pptx")
let pml = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"\(rns)\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\""
let pngData = NSMutableData()
let pd = CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(pd, image(64, 48), nil); _ = CGImageDestinationFinalize(pd)
try zipFile(pptx, [
  ("_rels/.rels", Data(ooxmlRels([("rId1", "officeDocument", "ppt/presentation.xml")]).utf8)),
  ("ppt/presentation.xml", Data("<p:presentation \(pml)><p:sldIdLst><p:sldId id=\"256\" r:id=\"rId2\"/></p:sldIdLst><p:sldSz cx=\"9144000\" cy=\"5143500\"/></p:presentation>".utf8)),
  ("ppt/_rels/presentation.xml.rels", Data(ooxmlRels([("rId2", "slide", "slides/slide1.xml")]).utf8)),
  ("ppt/slides/slide1.xml", Data(("<p:sld \(pml)><p:cSld><p:spTree><p:sp><p:spPr><a:xfrm><a:off x=\"457200\" y=\"457200\"/><a:ext cx=\"8229600\" cy=\"914400\"/></a:xfrm></p:spPr>"
    + "<p:txBody><a:bodyPr/><a:p><a:r><a:rPr sz=\"3600\"/><a:t>Quarterly results</a:t></a:r></a:p></p:txBody></p:sp>"
    + "<p:pic><p:blipFill><a:blip r:embed=\"rId1\"/></p:blipFill><p:spPr><a:xfrm><a:off x=\"914400\" y=\"1828800\"/><a:ext cx=\"2438400\" cy=\"1828800\"/></a:xfrm></p:spPr></p:pic>"
    + "</p:spTree></p:cSld></p:sld>").utf8)),
  ("ppt/slides/_rels/slide1.xml.rels", Data(ooxmlRels([("rId1", "image", "../media/image1.png")]).utf8)),
  ("ppt/media/image1.png", pngData as Data),
])
let epub = src.appendingPathComponent("book.epub")
try zipFile(epub, [
  ("mimetype", Data("application/epub+zip".utf8)),
  ("META-INF/container.xml", Data("<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>".utf8)),
  ("OEBPS/content.opf", Data("<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\"><manifest><item id=\"c1\" href=\"one.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"c1\"/></spine></package>".utf8)),
  ("OEBPS/one.xhtml", Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><h1>Chapter One</h1><p>The keeper woke early and climbed the stairs.</p></body></html>".utf8)),
])
await job("Markdown → PDF") { try await ConvertJob.run([md], to: .pdf, grants: [src], fallback: out) }
await job("Markdown → EPUB") { try await ConvertJob.run([md], to: .epub, grants: [src], fallback: out) }
await job("CSV → Excel") { try await ConvertJob.run([csv], to: .xlsx, grants: [src], fallback: out) }
await job("Excel → PDF") { try await ConvertJob.run([xlsx], to: .pdf, grants: [src], fallback: out) }
await job("PowerPoint → PDF") { try await ConvertJob.run([pptx], to: .pdf, grants: [src], fallback: out) }
await job("EPUB → Word") { try await ConvertJob.run([epub], to: .docx, grants: [src], fallback: out) }

// No network: the sandbox must refuse even a localhost connect with EPERM.
// (Localhost only, so nothing could leave the Mac even if this check were wrong. ECONNREFUSED would mean "allowed".)
let sock = socket(AF_INET, SOCK_STREAM, 0)
var addr = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: in_port_t(9).bigEndian,
                       sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
let why = errno
close(sock)
if sock < 0 || (rc != 0 && (why == EPERM || why == EACCES)) { print("PASS network blocked by the sandbox (\(sock < 0 ? "no socket" : String(cString: strerror(why))))") }
else { failures += 1; print("FAIL network is NOT blocked (rc \(rc), \(String(cString: strerror(why))))") }

let caps = Capabilities.probe()
print("probe:", caps.outputs.map(\.rawValue).sorted().joined(separator: " "))
print("swept:", Output.sweepStaging(olderThan: 0))
try? fm.removeItem(at: root)
print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
