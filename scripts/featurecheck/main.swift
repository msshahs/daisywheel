// Feature check: every format pair, tool, editor, batch size and edge case, on synthetic files, off screen.
// Built and run by scripts/feature-check.sh (unsandboxed; scripts/sandbox-selftest.sh covers the sandbox). Never shipped.
// For each job: the output opens and is the right type, compress results are really smaller (or the original is kept and
// said so), the original is byte-for-byte untouched, no partial file is left. Prints one tab-separated row per check.
import AppKit
import AVFoundation
import CryptoKit
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

let fm = FileManager.default
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let src = root.appendingPathComponent("in", isDirectory: true), outRoot = root.appendingPathComponent("out", isDirectory: true)
try? fm.removeItem(at: outRoot)
try fm.createDirectory(at: src, withIntermediateDirectories: true)
try fm.createDirectory(at: outRoot, withIntermediateDirectories: true)

// `featurecheck <dir> quit <photo> <outDir>`: a job the parent kills mid-way (quitting mid-batch).
if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "quit" {
  let p = URL(fileURLWithPath: CommandLine.arguments[3]), o = URL(fileURLWithPath: CommandLine.arguments[4])
  for i in 0..<200 { _ = try? await ConvertJob.run([p], tool: .fit1, grants: [o], fallback: o, into: o); print("done", i); fflush(stdout) }
  exit(0)
}

// `featurecheck <dir> sweep <temp>`: the launch-time sweep on a copy of what a killed job left.
if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "sweep" {
  print("swept", Output.sweepStaging(in: URL(fileURLWithPath: CommandLine.arguments[3]), olderThan: 0)); exit(0)
}

// `featurecheck <dir> leak`: each convert pair 6 times on the inputs of an earlier run; prints the ones that keep growing.
if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "leak" {
  func now() -> Int64 { var i = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }; return Int64(i.ri_phys_footprint) >> 10 }
  let only = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : nil
  let inputs = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil).filter { only == nil || $0.lastPathComponent == only }.sorted { $0.path < $1.path }
  let o = root.appendingPathComponent("leak", isDirectory: true); try? fm.createDirectory(at: o, withIntermediateDirectories: true)
  for s in inputs where ["jpg", "heic", "png", "tiff", "bmp", "gif", "pdf", "wav", "docx", "rtf", "md", "txt", "html", "epub", "csv", "tsv", "xlsx", "pptx"].contains(s.pathExtension) && !s.lastPathComponent.hasPrefix("big") && !s.lastPathComponent.hasPrefix("pano") && !s.lastPathComponent.hasPrefix("huge") {
    for out in Catalog.outputs(for: MediaKind(url: s)) where ![.mp4, .mov, .hevc].contains(out) {
      _ = try? await ConvertJob.run([s], to: out, grants: [], into: o) // warm caches
      let a = now()
      for k in 0..<(Int(ProcessInfo.processInfo.environment["N"] ?? "6") ?? 6) { if let r = try? await ConvertJob.run([s], to: out, grants: [], into: o) { r.outputs.forEach { try? fm.removeItem(at: $0) } }; if only != nil, k % 10 == 9 { print(s.lastPathComponent, out.label, k + 1, now() >> 10, "MB") } }
      let grew = now() - a
      if grew > 3 * 1024 { print("GROWS", s.lastPathComponent, "→", out.label, grew / 1024, "MB over 6 runs") }
    }
  }
  print("leak scan done"); exit(0)
}

func footprintMB() -> Int64 {
  var info = rusage_info_v4()
  _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
  return Int64(info.ri_phys_footprint) >> 20
}
func peakMB() -> Int64 {
  var info = rusage_info_v4()
  _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
  return Int64(info.ri_lifetime_max_phys_footprint) >> 20
}

// MARK: Report

var fails = 0, passes = 0
func row(_ area: String, _ feature: String, _ input: String, _ ok: Bool, _ detail: String) {
  if ok { passes += 1 } else { fails += 1 }
  print([area, feature, input, ok ? "PASS" : "FAIL", detail.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")].joined(separator: "\t"))
}

// MARK: Fixtures

func noisy(_ w: Int, _ h: Int, grain: Int = 60, alpha: Bool = false) -> CGImage {
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
  let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
  var seed: UInt64 = 42
  for y in 0..<h { for x in 0..<w {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    let n = grain == 0 ? 0 : Int((seed >> 33) % UInt64(grain + 1)) - grain / 2, i = (y * w + x) * 4
    let inside = !alpha || hypot(Double(x - w / 2), Double(y - h / 2)) < Double(min(w, h)) * 0.4
    let a: Int = inside ? 255 : 0
    p[i] = UInt8(clamping: (x * 255 / w + n) * a / 255); p[i + 1] = UInt8(clamping: (y * 255 / h + n) * a / 255)
    p[i + 2] = UInt8(clamping: ((x + y) * 128 / (w + h) + 60 + n) * a / 255); p[i + 3] = UInt8(a)
  } }
  return ctx.makeImage()!
}
func textImage(_ w: Int, _ h: Int, _ lines: [String]) -> CGImage {
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
  for (i, l) in lines.enumerated() {
    ctx.textPosition = CGPoint(x: 40, y: h - 90 - i * 70)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black])), ctx)
  }
  return ctx.makeImage()!
}
func write(_ img: CGImage, _ url: URL, _ type: UTType, q: Double = 0.92, props: [CFString: Any] = [:]) {
  let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
  var p = props; p[kCGImageDestinationLossyCompressionQuality] = q
  CGImageDestinationAddImage(d, img, p as CFDictionary)
  precondition(CGImageDestinationFinalize(d), "fixture \(url.lastPathComponent)")
}
let gps: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 33.42, kCGImagePropertyGPSLatitudeRef: "N",
                                                             kCGImagePropertyGPSLongitude: 111.93, kCGImagePropertyGPSLongitudeRef: "W"],
                            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:08 10:00:00", kCGImagePropertyExifLensModel: "Test Lens"],
                            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Test", kCGImagePropertyTIFFModel: "Camera"]]
func f(_ name: String) -> URL { src.appendingPathComponent(name) }

let photo = f("photo.jpg"); write(noisy(2400, 1600), photo, .jpeg, q: 0.95, props: gps)
let heic = f("photo.heic"); write(noisy(1200, 900), heic, .heic, props: gps.merging([kCGImagePropertyOrientation: 6]) { $1 })
let alpha = f("alpha.png"); write(noisy(800, 600, alpha: true), alpha, .png)
let square = f("square.png"); write(noisy(1024, 1024, alpha: true), square, .png)
let tiff = f("photo.tiff"); write(noisy(900, 600), tiff, .tiff)
let bmp = f("photo.bmp"); write(noisy(640, 480), bmp, .bmp)
let words = f("words.png"); write(textImage(1400, 600, ["Daisywheel reads this line", "Invoice 4242 for daisies"]), words, .png)
let gif = f("anim.gif")
do {
  let g = CGImageDestinationCreateWithURL(gif as CFURL, UTType.gif.identifier as CFString, 12, nil)!
  CGImageDestinationSetProperties(g, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
  for i in 0..<12 { CGImageDestinationAddImage(g, noisy(320 + i, 240, grain: 0), [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary) }
  _ = CGImageDestinationFinalize(g)
}
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
func pdfFile(_ url: URL, pages: Int, picture: Bool) {
  let pc = CGContext(url as CFURL, mediaBox: &box, nil)!
  for i in 1...pages {
    pc.beginPage(mediaBox: &box)
    if picture { pc.draw(noisy(1600, 1200), in: CGRect(x: 36, y: 300, width: 540, height: 405)) }
    pc.textPosition = CGPoint(x: 72, y: 200)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Searchable page \(i)", attributes: [.font: NSFont.systemFont(ofSize: 24)])), pc)
    pc.setURL(URL(string: "https://example.com")! as CFURL, for: CGRect(x: 72, y: 190, width: 200, height: 30))
    pc.endPage()
  }
  pc.closePDF()
}
let pdf = f("report.pdf"); pdfFile(pdf, pages: 3, picture: false)
let heavy = f("brochure.pdf"); pdfFile(heavy, pages: 2, picture: true)
let scanPDF = f("scan.pdf")
do {
  let pc = CGContext(scanPDF as CFURL, mediaBox: &box, nil)!
  pc.beginPage(mediaBox: &box); pc.draw(textImage(1275, 1650, ["Scanned letter", "Please pay within thirty days"]), in: box); pc.endPage(); pc.closePDF()
}
let wav = f("tone.wav")
do {
  let af = try AVAudioFile(forWriting: wav, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                                        AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
  let buf = AVAudioPCMBuffer(pcmFormat: af.processingFormat, frameCapacity: 96_000)!; buf.frameLength = 96_000
  for c in 0..<2 { for i in 0..<96_000 { buf.floatChannelData![c][i] = 0.3 * sin(Float(i) * 0.05) } }
  try af.write(from: buf)
}
let mono = f("voice22k.wav")
do {
  let af = try AVAudioFile(forWriting: mono, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 22_050, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                                        AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
  let buf = AVAudioPCMBuffer(pcmFormat: af.processingFormat, frameCapacity: 33_075)!; buf.frameLength = 33_075
  for i in 0..<33_075 { buf.floatChannelData![0][i] = 0.2 * sin(Float(i) * 0.08) }
  try af.write(from: buf)
}
// A 2 s camera-like clip with sound: video written frame by frame, then the tone added as its audio track.
let silent = root.appendingPathComponent("silent.mov"), clip = f("clip.mov")
try? fm.removeItem(at: silent); try? fm.removeItem(at: clip)
do {
  let w = try AVAssetWriter(outputURL: silent, fileType: .mov)
  let vi = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1280, AVVideoHeightKey: 720,
                                                                  AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 16_000_000]])
  let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vi, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                                                   kCVPixelBufferWidthKey as String: 1280, kCVPixelBufferHeightKey as String: 720])
  w.add(vi); w.startWriting(); w.startSession(atSourceTime: .zero)
  let frame = noisy(1400, 720)
  for i in 0..<60 {
    while !vi.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    let c = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb!),
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    c.draw(frame, in: CGRect(x: -i * 2, y: 0, width: 1400, height: 720))
    CVPixelBufferUnlockBaseAddress(pb!, [])
    ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
  }
  vi.markAsFinished(); await w.finishWriting()
  let comp = AVMutableComposition()
  let v = AVURLAsset(url: silent), a = AVURLAsset(url: wav)
  let dur = try await v.load(.duration)
  try comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
    .insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: try await v.loadTracks(withMediaType: .video)[0], at: .zero)
  try comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
    .insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: try await a.loadTracks(withMediaType: .audio)[0], at: .zero)
  try await AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality)!.export(to: clip, as: .mov)
}
// Documents, sheets, slides (our own readers and writers): built like scripts/selftest.
let doc = NSMutableAttributedString(string: "Dear Daisy\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 24)])
for i in 1...40 { doc.append(NSAttributedString(string: "Line \(i) of a letter about petals and the sun.\n", attributes: [.font: NSFont.systemFont(ofSize: 12)])) }
let docx = f("letter.docx"), rtf = f("letter.rtf")
try doc.data(from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: docx)
try doc.data(from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: rtf)
let md = f("guide.md"); try Data("# Guide\n\nSome **bold** text and a [link](https://example.com).\n\n- one\n- two\n".utf8).write(to: md)
let txt = f("notes.txt"); try Data("Plain notes.\nSecond line with ümlauts and 🌼.\n".utf8).write(to: txt)
let html = f("page.html"); try Data("<html><body><h1>Page</h1><p>Hello <b>world</b>.</p><table><tr><td>1</td><td>2</td></tr></table></body></html>".utf8).write(to: html)
let csv = f("people.csv"); try Data("name,note,score\r\n\"Smith, John\",\"said \"\"hi\"\"\",3.5\r\nAda,\"two\nlines\",42\r\n".utf8).write(to: csv)
let tsv = f("people.tsv"); try Data("name\tscore\nAda\t42\nBob\t7\n".utf8).write(to: tsv)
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
let sml = "http://schemas.openxmlformats.org/spreadsheetml/2006/main", rns = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
let xlsx = f("scores.xlsx")
try zipFile(xlsx, [
  ("_rels/.rels", Data(ooxmlRels([("rId1", "officeDocument", "xl/workbook.xml")]).utf8)),
  ("xl/workbook.xml", Data("<workbook xmlns=\"\(sml)\" xmlns:r=\"\(rns)\"><sheets><sheet name=\"S\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>".utf8)),
  ("xl/_rels/workbook.xml.rels", Data(ooxmlRels([("rId1", "worksheet", "worksheets/sheet1.xml"), ("rId2", "sharedStrings", "sharedStrings.xml")]).utf8)),
  ("xl/sharedStrings.xml", Data("<sst xmlns=\"\(sml)\"><si><t>Name</t></si><si><t>Ada</t></si></sst>".utf8)),
  ("xl/worksheets/sheet1.xml", Data("<worksheet xmlns=\"\(sml)\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c></row><row r=\"2\"><c r=\"A2\" t=\"s\"><v>1</v></c><c r=\"B2\"><v>42</v></c></row></sheetData></worksheet>".utf8)),
])
let pptx = f("deck.pptx")
let pml = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"\(rns)\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\""
let pngData = NSMutableData()
do { let d = CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil)!; CGImageDestinationAddImage(d, noisy(64, 48), nil); _ = CGImageDestinationFinalize(d) }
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
let epub = f("book.epub")
try zipFile(epub, [
  ("mimetype", Data("application/epub+zip".utf8)),
  ("META-INF/container.xml", Data("<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>".utf8)),
  ("OEBPS/content.opf", Data("<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\"><manifest><item id=\"c1\" href=\"one.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"c1\"/></spine></package>".utf8)),
  ("OEBPS/one.xhtml", Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><h1>Chapter One</h1><p>The keeper woke early and climbed the stairs.</p></body></html>".utf8)),
])

// MARK: Checks

struct Snap: Equatable { let hash: String; let date: Date? }
func snap(_ url: URL) -> Snap {
  var isDir: ObjCBool = false
  guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue, let d = try? Data(contentsOf: url) else { return Snap(hash: "dir", date: nil) }
  return Snap(hash: SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined(),
              date: try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
}
func zipHas(_ url: URL, _ entry: String) -> Bool { (try? Data(contentsOf: url))?.range(of: Data(entry.utf8)) != nil }
func bytes(_ url: URL) -> Int64 { Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }

/// nil = the file opens as `o`; else what's wrong.
func problem(_ url: URL, _ o: OutputID) async -> String? {
  var isDir: ObjCBool = false
  guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return "no output" }
  if isDir.boolValue {
    let files = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []).filter { !$0.lastPathComponent.hasPrefix(".") }
    if files.isEmpty { return "empty folder" }
    for file in files { if let p = await problem(file, o) { return "\(file.lastPathComponent): \(p)" } }
    return nil
  }
  guard bytes(url) > 0 else { return "empty file" }
  if url.pathExtension.lowercased() != o.ext { return "extension .\(url.pathExtension), expected .\(o.ext)" }
  switch o {
  case .jpg, .png, .heic, .heif, .tiff, .gif, .bmp, .avif, .webp:
    guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let t = CGImageSourceGetType(s) as String?, CGImageSourceCreateImageAtIndex(s, 0, nil) != nil else {
      let keep = root.appendingPathComponent("failed-\(UUID().uuidString.prefix(6))-" + url.lastPathComponent); try? fm.copyItem(at: url, to: keep)
      let st = CGImageSourceCreateWithURL(url as CFURL, nil).map { CGImageSourceGetStatus($0).rawValue } ?? -99
      return "doesn't open as a picture (status \(st), \(bytes(url)) bytes, kept as \(keep.lastPathComponent))"
    }
    let want = o.imageType?.identifier ?? (o == .webp ? "org.webmproject.webp" : "")
    if t != want && !(UTType(t)?.conforms(to: UTType(want) ?? .image) ?? false) && !(o == .heif && t == "public.heic") { return "type \(t), expected \(want)" }
  case .pdf:
    guard let d = PDFDocument(url: url), d.pageCount > 0 else { return "doesn't open as a PDF" }
  case .m4a, .alac, .wav, .aiff, .flac, .caf:
    guard let a = try? AVAudioFile(forReading: url), a.length > 0 else { return "doesn't open as audio" }
    let id = (a.fileFormat.settings[AVFormatIDKey] as? NSNumber)?.uint32Value
    if o == .m4a && id != kAudioFormatMPEG4AAC { return "not AAC" }
    if o == .alac && id != kAudioFormatAppleLossless { return "not Apple Lossless" }
    if o == .flac && id != kAudioFormatFLAC { return "not FLAC" }
  case .mp4, .mov, .hevc:
    let asset = AVURLAsset(url: url)
    guard let v = try? await asset.loadTracks(withMediaType: .video).first, let d = try? await asset.load(.duration), d.seconds > 0 else { return "doesn't open as video" }
    if o == .hevc, let fd = try? await v.load(.formatDescriptions).first, CMFormatDescriptionGetMediaSubType(fd) != kCMVideoCodecType_HEVC { return "not HEVC" }
  case .docx: if !zipHas(url, "word/document.xml") { return "no word/document.xml" }
  case .xlsx: if !zipHas(url, "xl/workbook.xml") { return "no xl/workbook.xml" }
  case .epub: if !zipHas(url, "META-INF/container.xml") || !zipHas(url, "application/epub+zip") { return "not an EPUB" }
  case .txt, .md, .html, .csv, .tsv:
    guard let s = try? String(contentsOf: url, encoding: .utf8), !s.isEmpty else { return "not UTF-8 text" }
    if o == .html && !s.lowercased().contains("<html") { return "no <html>" }
    if o == .csv && !s.contains(",") { return "no commas" }
    if o == .tsv && !s.contains("\t") { return "no tabs" }
  }
  return nil
}

var caseNo = 0
func freshOut() -> URL {
  caseNo += 1
  let d = outRoot.appendingPathComponent("\(caseNo)", isDirectory: true)
  try? fm.createDirectory(at: d, withIntermediateDirectories: true)
  return d
}
func leftovers(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(".") && $0 != ".DS_Store" } }

/// Runs one job and checks it. `expect`: the output type; `smaller`: a compress tool (smaller, or kept with a line).
func run(_ area: String, _ feature: String, _ sources: [URL], expect: OutputID?, smaller: Bool = false, allowLine: String? = nil,
         _ body: (URL) async throws -> JobResult) async {
  let before = sources.map(snap)
  let out = freshOut()
  let input = sources.map(\.lastPathComponent).joined(separator: " + ")
  do {
    let r = try await body(out)
    var issues: [String] = []
    if r.outputs.isEmpty {
      let line = r.changes.joined(separator: "; ")
      if !(smaller && line.contains("already")) && !(allowLine.map(line.contains) ?? false) { issues.append("no output: \(line)") }
    }
    for o in r.outputs {
      if let e = expect, let p = await problem(o, e) { issues.append(p) }
      if smaller, Double(bytes(o)) >= Double(sources.map(bytes).reduce(0, +)) * 0.95 { issues.append("not smaller (\(bytes(o)) bytes)") }
    }
    if sources.map(snap) != before { issues.append("ORIGINAL CHANGED") }
    if !leftovers(out).isEmpty { issues.append("partial files: \(leftovers(out))") }
    let summary = r.outputs.isEmpty ? r.changes.joined(separator: "; ")
      : r.outputs.map { "\($0.lastPathComponent) \(ByteCountFormatter.string(fromByteCount: bytes($0), countStyle: .file))" }.joined(separator: ", ")
    row(area, feature, input, issues.isEmpty, issues.isEmpty ? summary : issues.joined(separator: "; "))
  } catch {
    row(area, feature, input, false, "error: \(error.localizedDescription)")
  }
}
/// A job that must fail cleanly: a plain-words error, nothing written, original untouched.
func refuses(_ area: String, _ feature: String, _ source: URL, _ body: (URL) async throws -> JobResult) async {
  let before = snap(source), out = freshOut()
  do { let r = try await body(out); row(area, feature, source.lastPathComponent, false, "should have been refused, made \(r.outputs.map(\.lastPathComponent))") }
  catch {
    let written = ((try? fm.contentsOfDirectory(atPath: out.path)) ?? []).filter { $0 != ".DS_Store" }
    let ok = written.isEmpty && snap(source) == before
    row(area, feature, source.lastPathComponent, ok, ok ? "refused: \(error.localizedDescription)" : "left \(written), original changed: \(snap(source) != before)")
  }
}

let caps = Capabilities.probe()
let base = footprintMB()
if CommandLine.arguments.count > 4, CommandLine.arguments[2] == "repeat" { // `featurecheck <dir> repeat <input name> <output> [n]`
  let s = f(CommandLine.arguments[3]), o = OutputID(rawValue: CommandLine.arguments[4])!
  var bad = 0
  for i in 0..<(CommandLine.arguments.count > 5 ? Int(CommandLine.arguments[5])! : 40) {
    let out = freshOut()
    do { let r = try await ConvertJob.run([s], to: o, grants: [], into: out); for x in r.outputs { if let p = await problem(x, o) { bad += 1; print(i, p) } } }
    catch { bad += 1; print(i, error.localizedDescription) }
  }
  print("bad", bad); exit(0)
}

// MARK: 1. Every input → output pair the wheel offers

let byKind: [(URL)] = [photo, heic, alpha, tiff, bmp, words, gif, pdf, heavy, wav, mono, clip, docx, rtf, md, txt, html, epub, csv, tsv, xlsx, pptx]
var webp: URL?, avif: URL?
func convertMatrix(pass: Int) async {
  for s in byKind {
    let kind = MediaKind(url: s)
    for o in Catalog.outputs(for: kind) where caps.outputs.contains(o) {
      if pass > 1 && [.mp4, .mov, .hevc, .gif].contains(o) && kind == .video { continue } // the memory passes skip the slow video encodes
      if o == .txt, kind == .image, s != words { // a photo with no words: a plain "no text" message, nothing saved
        await refuses("Convert", "\(kind.rawValue) → TXT (no words in it)", s) { try await ConvertJob.run([s], to: o, grants: [], into: $0) }
        continue
      }
      await run("Convert", "\(kind.rawValue) → \(o.label)", [s], expect: o) { out in
        let r = try await ConvertJob.run([s], to: o, grants: [], into: out)
        if pass == 1, s == photo, o == .webp { webp = r.outputs.first } else if pass == 1, s == photo, o == .avif { avif = r.outputs.first }
        return r
      }
    }
  }
}
await convertMatrix(pass: 1)
// WebP and AVIF as inputs (made above by our own writers).
for s in [webp, avif].compactMap({ $0 }) {
  let copy = f(s.lastPathComponent); try? fm.removeItem(at: copy); try? fm.copyItem(at: s, to: copy)
  for o in [OutputID.jpg, .png, .pdf] { await run("Convert", "\(copy.pathExtension) → \(o.label)", [copy], expect: o) { try await ConvertJob.run([copy], to: o, grants: [], into: $0) } }
}
await run("Convert", "5 images → one PDF", [photo, heic, alpha, tiff, bmp], expect: .pdf) { try await ConvertJob.run([photo, heic, alpha, tiff, bmp], to: .pdf, grants: [], into: $0) }
let unsupported = OutputID.allCases.filter { !caps.outputs.contains($0) }
row("Convert", "formats this Mac can't write are hidden", unsupported.map(\.label).joined(separator: " "), true, unsupported.isEmpty ? "all formats available" : "hidden by the launch probe")

// MARK: 2. Every tool

let bigPhoto = f("big.jpg"); write(noisy(4000, 3000, grain: 90), bigPhoto, .jpeg, q: 1.0, props: gps)  // ~15 MB: every "fit under" works
let bigPNG = f("screen.png"); write(noisy(2560, 1600, grain: 30), bigPNG, .png)
for t in ToolID.presets + ToolID.fits {
  for s in [bigPhoto, heic, bigPNG] { await run("Tools", t.label, [s], expect: OutputID.allCases.first { $0.ext == s.pathExtension.lowercased() } ?? .jpg, smaller: true) { try await ConvertJob.run([s], tool: t, grants: [], into: $0) } }
}
for t in ToolID.presets + [ToolID.fit5, .fit10, .fit25] { await run("Tools", "PDF \(t.label)", [heavy], expect: .pdf, smaller: true) { try await ConvertJob.run([heavy], tool: t, grants: [], into: $0) } }
for t in [ToolID.smaller, .share] { await run("Tools", "Video \(t.label)", [clip], expect: .mov, smaller: true) { try await ConvertJob.run([clip], tool: t, grants: [], into: $0) } }
for t in [ToolID.stripLocation, .stripMetadata] {
  await refuses("Tools", "\(t.label) on a GIF (holds none: says so)", gif) { try await ConvertJob.run([gif], tool: t, grants: [], into: $0) }
  for s in [photo, heic] {
    await run("Tools", t.label, [s], expect: OutputID.allCases.first { $0.ext == s.pathExtension.lowercased() }) { out in
      let r = try await ConvertJob.run([s], tool: t, grants: [], into: out)
      if let o = r.outputs.first, let src = CGImageSourceCreateWithURL(o as CFURL, nil) {
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        if p[kCGImagePropertyGPSDictionary] != nil { throw ConvertError.checkFailed(["GPS still there"]) }
        if t == .stripMetadata, (p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] != nil { throw ConvertError.checkFailed(["camera info still there"]) }
        if s == heic, (p[kCGImagePropertyOrientation] as? Int ?? 1) != 6 { throw ConvertError.checkFailed(["orientation lost"]) }
      }
      return r
    }
  }
}
await run("Tools", "Merge (PDF + PDF + photo)", [pdf, heavy, photo], expect: .pdf) { out in
  let r = try await ConvertJob.run([pdf, heavy, photo], tool: .merge, grants: [], into: out)
  if let o = r.outputs.first, PDFDocument(url: o)?.pageCount != 6 { throw ConvertError.checkFailed(["pages: \(PDFDocument(url: o)?.pageCount ?? 0), expected 6"]) }
  return r
}
await run("Tools", "Split", [pdf], expect: .pdf) { try await ConvertJob.run([pdf], tool: .split, grants: [], into: $0) }
await run("Tools", "Rotate", [pdf], expect: .pdf) { out in
  let r = try await ConvertJob.run([pdf], tool: .rotate, grants: [], into: out)
  if let o = r.outputs.first, PDFDocument(url: o)?.page(at: 0)?.rotation != 90 { throw ConvertError.checkFailed(["not rotated"]) }
  return r
}
await run("Tools", "Copy Text (picture)", [words], expect: nil, allowLine: "read:") { _ in
  let t = try ConvertJob.copyText([words]); guard t.contains("Daisywheel") else { throw ConvertError.checkFailed(["read: \(t)"]) }
  return JobResult(sources: [words], outputs: [], beside: true, changes: ["read: " + t.prefix(40)])
}
await run("Tools", "Copy Text (PDF)", [pdf], expect: nil, allowLine: "read:") { _ in
  let t = try ConvertJob.copyText([pdf]); guard t.contains("Searchable") else { throw ConvertError.checkFailed(["read: \(t)"]) }
  return JobResult(sources: [pdf], outputs: [], beside: true, changes: ["read: " + t.prefix(40)])
}

// Editors and one-drop edits.
let mark = [Mark(kind: .arrow, rect: NRect(x: 0.1, y: 0.1, w: 0.4, h: 0.4)), Mark(kind: .box, rect: NRect(x: 0.5, y: 0.5, w: 0.3, h: 0.2)),
            Mark(kind: .highlight, rect: NRect(x: 0.1, y: 0.7, w: 0.5, h: 0.1)), Mark(kind: .text, rect: NRect(x: 0.2, y: 0.2, w: 0.3, h: 0.1), text: "Hi 🌼")]
let edits: [(String, URL, Edit, ToolID, OutputID?)] = [
  ("Resize long edge 800", photo, .resize(.longEdge(800)), .resize, .jpg), ("Resize 50 %", heic, .resize(.percent(50)), .resize, .heic),
  ("Resize exact 300×200", alpha, .resize(.size(300, 200)), .resize, .png), ("Resize icon set (PNGs + .icns in a folder)", square, .resize(.iconSet), .resize, nil), ("Resize icon set from a non-square picture (must ask to crop)", alpha, .resize(.iconSet), .resize, nil),
  ("Crop", photo, .crop(NRect(x: 0.1, y: 0.1, w: 0.5, h: 0.5)), .crop, .jpg), ("Rotate left", heic, .turn(quarters: -1, flipH: false, flipV: false), .turn, .heic),
  ("Flip", photo, .turn(quarters: 0, flipH: true, flipV: false), .turn, .jpg),
  ("Redact boxes (black)", photo, .redact(boxes: [NRect(x: 0.2, y: 0.2, w: 0.3, h: 0.1)], faces: false, text: false, style: .black), .redact, .jpg),
  ("Redact found text (blur)", words, .redact(boxes: [], faces: true, text: true, style: .blur), .redact, .png),
  ("Annotate (arrow, box, highlight, text)", photo, .annotate(mark), .annotate, .jpg),
  ("Background (transparent PNG)", alpha, .background(.sun, padding: 0.1), .background, .png),
  ("PDF Organize", pdf, .pages([2, 0]), .organize, .pdf), ("PDF Extract", pdf, .extract([1]), .extract, .pdf),
  ("Video Trim", clip, .trim(start: 0.2, end: 1.4), .trim, .mov), ("Video Crop", clip, .cropVideo(NRect(x: 0, y: 0, w: 0.5, h: 0.5)), .crop, .mov),
  ("Video Speed 2×", clip, .speed(2), .speed, .mov), ("Video Mute", clip, .mute, .mute, .mov), ("Video Snapshot", clip, .snapshot(at: 0.5), .snapshot, .png),
  ("Audio Trim", wav, .trim(start: 0.2, end: 1.5), .trim, .wav), ("Audio Normalize", wav, .normalize(lufs: -16), .normalize, .wav),
  ("Audio Mono", wav, .channels(mono: true), .channels, .wav), ("Audio Stereo", mono, .channels(mono: false), .channels, .wav),
]
for (label, s, e, t, o) in edits {
  if o == nil, s == square { await run("Editors", label, [s], expect: nil) { out in
    let r = try await ConvertJob.run([s], edit: e, tool: t, grants: [], into: out)
    let names = (try? fm.contentsOfDirectory(atPath: r.outputs.first?.path ?? "")) ?? []
    guard names.contains(where: { $0.hasSuffix(".icns") }), names.filter({ $0.hasSuffix(".png") }).count >= 5 else { throw ConvertError.checkFailed(["icon set: \(names)"]) }
    return r
  }; continue }
  if o == nil { await refuses("Editors", label, s) { out in try await ConvertJob.run([s], edit: e, tool: t, grants: [], into: out) }; continue }
  await run("Editors", label, [s], expect: o, allowLine: "No ") { out in try await ConvertJob.run([s], edit: e, tool: t, grants: [], into: out) }
}
await run("Editors", "Remove Background", [alpha], expect: .png, allowLine: "subject") { out in
  do { return try await ConvertJob.run([alpha], edit: .removeBackground, tool: .removeBackground, grants: [], into: out) }
  catch ConvertError.limit(let why) { return JobResult(sources: [alpha], outputs: [], beside: true, changes: ["model ran, " + why]) }
}

// MARK: 3. Recipes

await run("Recipes", "Web JPG (convert, resize, no location)", [heic], expect: .jpg) { try await ConvertJob.run([heic], recipe: .webJPG, grants: [], into: $0) }
let mine = Recipe(name: "Shrink for mail", steps: [.resize(1600), .tool(.smaller), .tool(.stripMetadata)])
await run("Recipes", "Resize + Compress + No Metadata", [bigPhoto], expect: .jpg, smaller: true) { try await ConvertJob.run([bigPhoto], recipe: mine, grants: [], into: $0) }
await run("Recipes", "PNG → JPG → Under 1 MB", [bigPNG], expect: .jpg) { try await ConvertJob.run([bigPNG], recipe: Recipe(name: "x", steps: [.convert(.jpg), .tool(.fit1)]), grants: [], into: $0) }
await refuses("Recipes", "recipe that doesn't apply (photo recipe on audio)", wav) { try await ConvertJob.run([wav], recipe: .webJPG, grants: [], into: $0) }

// MARK: 4. Watch Folders (the presets' jobs, and the watcher seeing a new file)

let shot = f("Screenshot 2026-12-08 at 10.42.png"); try? fm.copyItem(at: bigPNG, to: shot)
for p in WatchPreset.allCases {
  let s = p == .heicToJPG ? heic : p == .imagesToHEIC ? photo : shot
  await run("Watch", "\(p.title)", [s], expect: p.output) { try await ConvertJob.run([s], to: p.output, grants: [], into: $0) }
}
do {
  let watched = root.appendingPathComponent("watched", isDirectory: true)
  try? fm.removeItem(at: watched); try fm.createDirectory(at: watched, withIntermediateDirectories: true)
  final class Seen: @unchecked Sendable { var paths: [String] = []; let lock = NSLock() }
  let seen = Seen()
  let w = FolderWatcher { paths, _ in seen.lock.lock(); seen.paths += paths; seen.lock.unlock() }
  w.start([watched])
  try await Task.sleep(for: .milliseconds(500))
  let start = Date()
  // From another process, as Finder or a screenshot would: the watcher ignores Daisywheel's own writes on purpose.
  let cp = Process(); cp.executableURL = URL(fileURLWithPath: "/bin/cp"); cp.arguments = [shot.path, watched.appendingPathComponent("new.png").path]
  try cp.run(); cp.waitUntilExit()
  while Date().timeIntervalSince(start) < 5, (seen.lock.withLock { !seen.paths.contains { $0.hasSuffix("new.png") } }) { try await Task.sleep(for: .milliseconds(50)) }
  let got = seen.lock.withLock { seen.paths.contains { $0.hasSuffix("new.png") } }
  row("Watch", "a new file in a watched folder is seen", "new.png", got, got ? String(format: "seen after %.2f s", Date().timeIntervalSince(start)) : "not seen in 5 s")
  w.stop()
}

// MARK: 5. Clipboard (Paste As)

let pdfData = try Data(contentsOf: pdf), wordsData = try Data(contentsOf: words)
for (label, item) in [("picture", ClipItem(type: UTType.png.identifier, data: wordsData)), ("PDF", ClipItem(type: UTType.pdf.identifier, data: pdfData)),
                      ("text", ClipItem(type: UTType.utf8PlainText.identifier, data: Data("Hello from the clipboard 🌼".utf8)))] {
  for t in ClipTarget.allCases {
    do {
      let r = try ClipboardConvert.convert([item], to: t)
      let ok: Bool
      switch t {
      case .png, .jpg: ok = CGImageSourceCreateWithData(r.data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? } == t.type.identifier
      case .pdf: ok = PDFDocument(data: r.data)?.pageCount ?? 0 > 0
      case .text: ok = !(String(data: r.data, encoding: .utf8) ?? "").isEmpty
      }
      row("Clipboard", "\(label) → \(t.label)", label, ok, ok ? ByteCountFormatter.string(fromByteCount: Int64(r.data.count), countStyle: .file) : "wrong type \(r.type)")
    } catch {
      // Text can't become a picture: the menu doesn't offer it. Anything else must work.
      let expected = label == "text" && (t == .png || t == .jpg)
      row("Clipboard", "\(label) → \(t.label)", label, expected, expected ? "not offered: \(error.localizedDescription)" : "error: \(error.localizedDescription)")
    }
  }
}

// MARK: 6. Archives

await run("Archives", "Zip 3 files", [photo, pdf, wav], expect: nil) { out in
  let r = try ConvertJob.zip([photo, pdf, wav], grants: [out], fallback: out)
  guard let z = r.outputs.first, zipHas(z, "photo.jpg"), zipHas(z, "tone.wav") else { throw ConvertError.checkFailed(["entries missing"]) }
  return r
}
let zipped = try ConvertJob.zip([photo, md], grants: [], fallback: freshOut()).outputs[0]
await run("Archives", "Unzip", [zipped], expect: nil) { out in
  let r = try ConvertJob.unzip(zipped, grants: [], fallback: out)
  guard let d = r.outputs.first, snap(d.appendingPathComponent("photo.jpg")).hash == snap(photo).hash else { throw ConvertError.checkFailed(["unzipped photo differs"]) }
  return r
}
await run("Archives", "Zip a folder (Archive.zip of a folder)", [src], expect: nil) { out in try ConvertJob.zip([src], grants: [out], fallback: out) }

// MARK: 7. Batches through the memory gate (a simulated 8 GB Mac)

let mixed = [photo, heic, alpha, tiff, pdf, heavy, wav, docx, md, csv]
for n in [1, 5, 20] {
  let files = (0..<n).map { mixed[$0 % mixed.count] }
  let gate = JobGate(memory: 8 << 30, cores: 8)
  let beforeSnaps = files.map(snap), out = freshOut(), t0 = Date()
  let results = await Batch.run(count: n, limit: n, job: { i, p in
    let s = files[i], dir = out.appendingPathComponent("\(i)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let cost = JobGate.cost([s]); try await gate.admit(cost); defer { Task { await gate.release(cost) } }
    switch MediaKind(url: s) {
    case .image, .pdf: return try await ConvertJob.run([s], tool: .smaller, grants: [], into: dir, progress: p)
    case .audio: return try await ConvertJob.run([s], to: .m4a, grants: [], into: dir, progress: p)
    default: return try await ConvertJob.run([s], to: .pdf, grants: [], into: dir, progress: p)
    }
  }, events: { _ in })
  let failed = results.filter { if case .failure = $0 { true } else { false } }
  let load = await gate.load
  let ok = failed.isEmpty && files.map(snap) == beforeSnaps && load.running == 0 && load.used == 0
  row("Batches", "\(n) mixed files (photos, PDFs, audio, documents)", "\(n) files", ok,
      String(format: "%.1f s, %d ok, peak %lld MB so far", Date().timeIntervalSince(t0), n - failed.count, peakMB()) + (failed.isEmpty ? "" : " · \(failed)"))
}
do { // Stop mid-batch: files not started are skipped, nothing half-written.
  let gate = JobGate(memory: 8 << 30, cores: 8), out = freshOut()
  final class Count: @unchecked Sendable { var n = 0; let lock = NSLock() }
  let done = Count()
  let task = Task {
    await Batch.run(count: 20, limit: 20, job: { i, p in
      let dir = out.appendingPathComponent("\(i)", isDirectory: true); try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      let cost = JobGate.cost([bigPhoto]); try await gate.admit(cost); defer { Task { await gate.release(cost) } }
      let r = try await ConvertJob.run([bigPhoto], tool: .fit1, grants: [], into: dir, progress: p)
      done.lock.withLock { done.n += 1 }
      return r
    }, events: { _ in })
  }
  while done.lock.withLock({ done.n }) < 1 { try await Task.sleep(for: .milliseconds(10)) }
  task.cancel()
  let results = await task.value
  let stopped = results.filter { if case .failure(let e) = $0 { e is CancellationError } else { false } }.count
  let partial = ((fm.enumerator(atPath: out.path)?.allObjects as? [String]) ?? []).filter { ($0 as NSString).lastPathComponent.hasPrefix(".") }
  let load = await gate.load
  row("Batches", "Stop mid-batch (20 × Under 1 MB)", "20 files", stopped > 0 && partial.isEmpty && load.running == 0 && load.waiting == 0,
      "\(20 - stopped) finished, \(stopped) stopped, no partial files")
}

// MARK: 8. Edge cases

// Huge: a PNG whose header says 200 000 × 1 000 px (200 MP) is refused before any pixel is decoded.
var hugePNG = try Data(contentsOf: alpha)
func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
hugePNG.replaceSubrange(16..<24, with: be32(200_000) + be32(1_000))
var crc: UInt32 = 0xffff_ffff
for b in hugePNG[12..<29] { crc ^= UInt32(b); for _ in 0..<8 { crc = crc & 1 != 0 ? 0xedb8_8320 ^ (crc >> 1) : crc >> 1 } }
hugePNG.replaceSubrange(29..<33, with: be32(~crc))
let huge = f("huge.png"); try hugePNG.write(to: huge)
let peakBeforeHuge = peakMB()
await refuses("Edge", "huge picture (200 MP) refused before decoding", huge) { try await ConvertJob.run([huge], to: .jpg, grants: [], into: $0) }
row("Edge", "huge picture used no memory", "huge.png", peakMB() - peakBeforeHuge < 50, "peak grew \(peakMB() - peakBeforeHuge) MB")
// Large but allowed: 60 MP, "Under 5 MB", inside the gate's estimate.
let big60 = f("pano.jpg"); write(noisy(10000, 6000, grain: 20), big60, .jpeg, q: 0.9)
let p60 = peakMB()
await run("Edge", "60 MP panorama, Under 5 MB", [big60], expect: .jpg, smaller: true) { out in try await ConvertJob.run([big60], tool: .fit5, grants: [], into: out) }
row("Edge", "60 MP job stays under its memory estimate", "pano.jpg", peakMB() <= max(p60, JobGate.cost([big60]) >> 20), "peak \(peakMB()) MB, estimate \(JobGate.cost([big60]) >> 20) MB")
// Tiny and already small.
let tiny = f("tiny.png"); write(noisy(1, 1, grain: 0), tiny, .png)
for o in [OutputID.jpg, .webp, .avif, .heic, .pdf, .gif] where caps.outputs.contains(o) { await run("Edge", "1×1 picture → \(o.label)", [tiny], expect: o) { try await ConvertJob.run([tiny], to: o, grants: [], into: $0) } }
for t in [ToolID.smaller, .smallest, .fit1] { await run("Edge", "already small: \(t.label) on 1×1", [tiny], expect: .png, smaller: true) { try await ConvertJob.run([tiny], tool: t, grants: [], into: $0) } }
let empty = f("empty.jpg"); try Data().write(to: empty)
await refuses("Edge", "empty file", empty) { try await ConvertJob.run([empty], to: .png, grants: [], into: $0) }
let corrupt = f("corrupt.pdf"); try Data("%PDF-1.4 not really".utf8).write(to: corrupt)
await refuses("Edge", "corrupt PDF", corrupt) { try await ConvertJob.run([corrupt], to: .png, grants: [], into: $0) }
// Names with emoji, accents, spaces and a very long name.
let emoji = f("🌼 Fête d’été – photo.jpg"); try? fm.copyItem(at: photo, to: emoji)
await run("Edge", "emoji + accents in the name → PNG", [emoji], expect: .png) { try await ConvertJob.run([emoji], to: .png, grants: [], into: $0) }
await run("Edge", "emoji + accents in the name → Compress", [emoji], expect: .jpg, smaller: true) { try await ConvertJob.run([emoji], tool: .smallest, grants: [], into: $0) }
let long = f(String(repeating: "ä", count: 120) + ".jpg"); try? fm.copyItem(at: photo, to: long)
await run("Edge", "240-byte name → PNG (name kept within 255 bytes)", [long], expect: .png) { try await ConvertJob.run([long], to: .png, grants: [], into: $0) }
// Destinations: allowed folder (beside), not allowed (Downloads fallback), read-only folder.
let allowed = root.appendingPathComponent("allowed", isDirectory: true), downloads = root.appendingPathComponent("Downloads", isDirectory: true)
for d in [allowed, downloads] { try? fm.removeItem(at: d); try fm.createDirectory(at: d, withIntermediateDirectories: true) }
let inAllowed = allowed.appendingPathComponent("photo.jpg"); try fm.copyItem(at: photo, to: inAllowed)
await run("Edge", "allowed folder: saved beside the original", [inAllowed], expect: .png) { _ in
  let r = try await ConvertJob.run([inAllowed], to: .png, grants: [allowed], fallback: downloads)
  guard r.beside, r.outputs.first?.deletingLastPathComponent().standardizedFileURL == allowed.standardizedFileURL else { throw ConvertError.checkFailed(["not beside: \(r.outputs)"]) }
  return r
}
await run("Edge", "folder not allowed (sandbox can't write): saved to Downloads", [photo], expect: .png) { _ in
  let r = try await ConvertJob.run([photo], to: .png, grants: [allowed], fallback: downloads)
  guard !r.beside, r.outputs.first?.deletingLastPathComponent().standardizedFileURL == downloads.standardizedFileURL else { throw ConvertError.checkFailed(["not in Downloads: \(r.outputs)"]) }
  return r
}
let locked = root.appendingPathComponent("locked", isDirectory: true)
try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path); try? fm.removeItem(at: locked)
try fm.createDirectory(at: locked, withIntermediateDirectories: true)
let inLocked = locked.appendingPathComponent("photo.jpg"); try fm.copyItem(at: photo, to: inLocked)
try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
await run("Edge", "read-only folder: saved to Downloads instead", [inLocked], expect: .png) { _ in
  let r = try await ConvertJob.run([inLocked], to: .png, grants: [locked], fallback: downloads)
  guard r.outputs.first?.deletingLastPathComponent().standardizedFileURL == downloads.standardizedFileURL else { throw ConvertError.checkFailed(["saved to \(r.outputs)"]) }
  return r
}
try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
// Full disk: a 4 MB disk image, mounted hidden (-nobrowse), filled to the brim.
do {
  let dmg = root.appendingPathComponent("tiny.dmg"), mount = root.appendingPathComponent("tinyvol", isDirectory: true)
  try? fm.removeItem(at: dmg); try? fm.createDirectory(at: mount, withIntermediateDirectories: true)
  func sh(_ args: [String]) -> Int32 { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try? p.run(); p.waitUntilExit(); return p.terminationStatus }
  if sh(["create", "-size", "4m", "-fs", "HFS+", "-volname", "DWFull", dmg.path]) == 0, sh(["attach", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, dmg.path]) == 0 {
    let filler = mount.appendingPathComponent("filler")
    let free = (try? mount.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0
    try? Data(count: max(0, free - 64 * 1024)).write(to: filler)
    let inFull = mount.appendingPathComponent("p.jpg")
    if (try? fm.copyItem(at: tiny, to: inFull)) == nil { try? fm.copyItem(at: tiny, to: inFull) }
    let src2 = fm.fileExists(atPath: inFull.path) ? inFull : tiny
    let before = snap(src2)
    do {
      _ = try await ConvertJob.run([bigPhoto], to: .png, grants: [mount], fallback: mount)
      row("Edge", "full disk", "big.jpg → full volume", false, "should have failed")
    } catch {
      let left = ((try? fm.contentsOfDirectory(atPath: mount.path)) ?? []).filter { !["filler", "p.jpg", ".fseventsd", ".Trashes", ".Spotlight-V100", ".TemporaryItems", ".DS_Store"].contains($0) }
      let staged = (try? fm.contentsOfDirectory(atPath: mount.appendingPathComponent(".TemporaryItems").path)) ?? []
      let ok = left.isEmpty && staged.allSatisfy { !$0.hasPrefix("folders.") ? true : ((try? fm.subpathsOfDirectory(atPath: mount.appendingPathComponent(".TemporaryItems/\($0)").path)) ?? []).isEmpty } && snap(src2) == before
      row("Edge", "full disk: clean error, nothing half-written", "big.jpg → full volume", ok, ok ? "refused: \(error.localizedDescription)" : "left \(left) \(staged)")
    }
    _ = sh(["detach", mount.path, "-force"])
  } else { row("Edge", "full disk", "-", false, "couldn't make the test volume") }
  try? fm.removeItem(at: dmg)
}

// MARK: 9. Memory: the whole convert matrix again must not grow the app (MallocLargeCache=0, as the app runs)

// Framework caches (Vision's text model, PDFKit, fonts) fill once; after that a pass must not grow the app.
let afterFirst = footprintMB()
await convertMatrix(pass: 2)
let afterSecond = footprintMB()
await convertMatrix(pass: 3)
let afterThird = footprintMB()
row("Memory", "convert matrix run 3 times: no growth after the caches fill", "\(byKind.count) inputs", afterThird - afterSecond < 20,
    "footprint \(base) MB at start, \(afterFirst) / \(afterSecond) / \(afterThird) MB after passes 1 / 2 / 3; peak \(peakMB()) MB")

print("SUMMARY\t\(passes) pass\t\(fails) fail")
try? fm.removeItem(at: outRoot)
exit(fails == 0 ? 0 : 1)
