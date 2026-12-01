// Synthetic media for manual testing (run by scripts/make-fixtures.sh, never by the app):
// anim.gif (12 frames), clip.mov (3 s H.264 + AAC tone, rotated portrait), report.pdf (3 pages of text), scan.pdf (a letter as a picture, no text layer),
// brochure.pdf (3 pages, each a big photo + a line of text + a link), letter.docx (2 pages of Word text with a heading), notes.md, budget.csv.
import AppKit
import AVFoundation
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func frame(_ w: Int, _ h: Int, _ t: Double) -> CGImage {
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  ctx.setFillColor(CGColor(red: 0.95, green: 0.9, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
  ctx.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.1, alpha: 1))
  let r = CGFloat(min(w, h)) / 5
  ctx.fillEllipse(in: CGRect(x: (CGFloat(w) - 2 * r) * (0.5 + 0.5 * sin(t * 2)), y: CGFloat(h) / 2 - r, width: 2 * r, height: 2 * r))
  return ctx.makeImage()!
}
// GIF
let g = CGImageDestinationCreateWithURL(dir.appendingPathComponent("anim.gif") as CFURL, UTType.gif.identifier as CFString, 12, nil)!
CGImageDestinationSetProperties(g, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
for i in 0..<12 { CGImageDestinationAddImage(g, frame(320, 240, Double(i) / 2), [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary) }
_ = CGImageDestinationFinalize(g)
// scan.pdf: a letter photographed as one 150 dpi picture (no text layer), slightly tilted, grey ink on off-white paper.
// Tests/DaisywheelCoreTests/ToolsTests.swift (ToolFixture.scanPage) draws the same page; keep the two in step.
let scanLines = ["Daisywheel Scanned Letter", "Invoice 2026 for twelve boxes of fresh daisies.",
                 "Delivered to the flower market on Tuesday morning.", "Please pay within thirty days. Thank you."]
func scanPage(_ lines: [String]) -> CGImage {
  let w = 1275, h = 1650
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  ctx.setFillColor(CGColor(red: 0.96, green: 0.95, blue: 0.91, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
  ctx.rotate(by: 0.006)
  for (i, line) in lines.enumerated() {
    let font = CTFontCreateWithName((i == 0 ? "Times-Bold" : "Times-Roman") as CFString, i == 0 ? 44 : 30, nil)
    ctx.textPosition = CGPoint(x: 150, y: 1400 - i * 70)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.2, alpha: 1)])), ctx)
  }
  return ctx.makeImage()!
}
// PDFs
for (name, text) in [("report.pdf", true), ("scan.pdf", false)] {
  var box = CGRect(x: 0, y: 0, width: 612, height: 792)
  let c = CGContext(dir.appendingPathComponent(name) as CFURL, mediaBox: &box, nil)!
  for p in 1...(text ? 3 : 1) {
    c.beginPage(mediaBox: &box)
    if text {
      c.textPosition = CGPoint(x: 72, y: 700)
      CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Daisywheel test report, page \(p)", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 24, nil)])), c)
    } else { c.draw(scanPage(scanLines), in: box) }
    c.endPage()
  }
  c.closePDF()
}
// brochure.pdf: image-heavy, so Compress has something to do. letter.docx: for Word → PDF.
do {
  let photo = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(dir.appendingPathComponent("big.jpg") as CFURL, nil)!, 0, nil)!
  var box = CGRect(x: 0, y: 0, width: 612, height: 792)
  let c = CGContext(dir.appendingPathComponent("brochure.pdf") as CFURL, mediaBox: &box, nil)!
  for p in 1...3 {
    c.beginPage(mediaBox: &box); c.draw(photo, in: CGRect(x: 36, y: 216, width: 540, height: 540))
    c.textPosition = CGPoint(x: 72, y: 150)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Brochure page \(p): select me", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 24, nil)])), c)
    c.setURL(URL(string: "https://www.apple.com")! as CFURL, for: CGRect(x: 72, y: 140, width: 300, height: 30))
    c.endPage()
  }
  c.closePDF()
  let doc = NSMutableAttributedString(string: "Daisywheel letter\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 26)])
  for i in 1...45 { doc.append(NSAttributedString(string: "Paragraph \(i). Daisies turn towards the sun, and this sentence is long enough to wrap onto a second line.\n", attributes: [.font: NSFont(name: "Georgia", size: 13)!])) }
  try doc.data(from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: dir.appendingPathComponent("letter.docx"))
}
// Movie: 3 s, 640×360 at 30 fps, rotated to portrait with a track transform, plus the spoken tone from voice.aiff.
let silent = dir.appendingPathComponent(".silent.mov")
try? FileManager.default.removeItem(at: silent)
let w = try AVAssetWriter(outputURL: silent, fileType: .mov)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
input.transform = CGAffineTransform(rotationAngle: .pi / 2)
let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                                                   kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
w.add(input); w.startWriting(); w.startSession(atSourceTime: .zero)
for f in 0..<90 {
  while !input.isReadyForMoreMediaData { usleep(2_000) }
  var pb: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb)
  CVPixelBufferLockBaseAddress(pb!, [])
  let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb!),
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
  ctx.draw(frame(640, 360, Double(f) / 30), in: CGRect(x: 0, y: 0, width: 640, height: 360))
  CVPixelBufferUnlockBaseAddress(pb!, [])
  _ = ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30))
}
input.markAsFinished(); w.endSession(atSourceTime: CMTime(value: 3, timescale: 1))
await w.finishWriting()
let va = AVURLAsset(url: silent), aa = AVURLAsset(url: dir.appendingPathComponent("voice.aiff"))
let comp = AVMutableComposition()
let v = try await va.loadTracks(withMediaType: .video)[0], a = try await aa.loadTracks(withMediaType: .audio)[0]
let vt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
let range = CMTimeRange(start: .zero, duration: min(try await v.load(.timeRange).duration, try await a.load(.timeRange).duration))
try vt.insertTimeRange(range, of: v, at: .zero)
vt.preferredTransform = try await v.load(.preferredTransform)
try comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(range, of: a, at: .zero)
let out = dir.appendingPathComponent("clip.mov")
try? FileManager.default.removeItem(at: out)
let s = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality)!
try await s.export(to: out, as: .mov)
try? FileManager.default.removeItem(at: silent)
withExtendedLifetime((va, aa)) {}
// Documents: a Markdown note and a CSV with quotes and commas inside cells.
try Data("# Daisy notes\n\nSome **bold** words, a [link](https://example.com) and a list:\n\n- one\n- two\n".utf8).write(to: dir.appendingPathComponent("notes.md"))
try Data("item,note,price\r\nDaisies,\"fresh, white\",12.5\r\nVase,\"the \"\"tall\"\" one\",30\r\n".utf8).write(to: dir.appendingPathComponent("budget.csv"))
print("fixtures written to \(dir.path)")
