import AVFoundation
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DaisywheelCore

/// Synthetic fixtures only: every file is generated here, in a temp folder.
enum Fixture {
  /// Noisy RGB image so encoders can't compress it to nothing (realistic size estimates).
  static func image(_ w: Int, _ h: Int, alpha: Bool = false, seed: UInt64 = 1) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    let px = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
    var x = seed
    for i in 0..<(w * h) {
      x = x &* 6364136223846793005 &+ 1442695040888963407
      let n = UInt8(truncatingIfNeeded: x >> 56) / 4
      px[i * 4] = UInt8((i % w) * 255 / max(w - 1, 1)) &+ n
      px[i * 4 + 1] = UInt8((i / w) * 255 / max(h - 1, 1)) &+ n
      px[i * 4 + 2] = 128 &+ n
      px[i * 4 + 3] = alpha ? (i % w < w / 2 ? 0 : 255) : 255
      if alpha && i % w < w / 2 { px[i * 4] = 0; px[i * 4 + 1] = 0; px[i * 4 + 2] = 0 }
    }
    return ctx.makeImage()!
  }

  static func write(_ image: CGImage, to url: URL, type: UTType, props: [CFString: Any] = [:]) throws {
    let dst = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dst, image, props as CFDictionary)
    #expect(CGImageDestinationFinalize(dst))
  }

  /// PNG signature + IHDR only (8-bit RGBA), with a valid CRC.
  static func pngHeader(width: UInt32, height: UInt32) -> Data {
    func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    func crc(_ bytes: [UInt8]) -> UInt32 {
      var c: UInt32 = 0xffff_ffff
      for b in bytes { c ^= UInt32(b); for _ in 0..<8 { c = c & 1 != 0 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 } }
      return ~c
    }
    let body = Array("IHDR".utf8) + be(width) + be(height) + [8, 6, 0, 0, 0]
    let idat = Array("IDAT".utf8) + [0x78, 0x9c, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01], iend = Array("IEND".utf8)
    return Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a] + be(13) + body + be(crc(body))
                + be(8) + idat + be(crc(idat)) + be(0) + iend + be(crc(iend)))
  }

  static var cameraProps: [CFString: Any] { [
    kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 33.4, kCGImagePropertyGPSLatitudeRef: "N",
                                    kCGImagePropertyGPSLongitude: 111.9, kCGImagePropertyGPSLongitudeRef: "W"],
    kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2020:01:01 12:00:00"],
    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TestCam", kCGImagePropertyTIFFModel: "One"],
  ] }

  static func gif(_ url: URL, frames: Int, delay: Double, size: Int = 31) throws {
    let dst = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil))
    CGImageDestinationSetProperties(dst, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for i in 0..<frames {
      CGImageDestinationAddImage(dst, image(size, size, seed: UInt64(i + 1)), [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
    }
    #expect(CGImageDestinationFinalize(dst))
  }

  /// A PDF with `pages` letter-size pages, each with one line of real text.
  static func pdf(_ url: URL, pages: Int, text: Bool = true) throws {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    for i in 1...pages {
      ctx.beginPage(mediaBox: &box)
      if text {
        let attr = NSAttributedString(string: "Daisywheel page \(i)", attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 24, nil)])
        ctx.textPosition = CGPoint(x: 72, y: 700)
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
      } else {
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 72, y: 72, width: 200, height: 200))
      }
      ctx.endPage()
    }
    ctx.closePDF()
  }

  /// A sine tone as 16-bit PCM WAV.
  static func wav(_ url: URL, seconds: Double = 1, rate: Double = 48_000, channels: Int = 2) throws {
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let frames = AVAudioFrameCount(seconds * rate)
    let buf = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
    buf.frameLength = frames
    for c in 0..<channels { for i in 0..<Int(frames) { buf.floatChannelData![c][i] = 0.3 * sin(Float(i) * 2 * .pi * 440 / Float(rate)) } }
    try file.write(from: buf)
    file.close()
  }

  /// A short H.264 movie (optionally with AAC sound). Built with AVAssetWriter, then muxed with the tone.
  static func movie(_ url: URL, seconds: Int = 1, width: Int = 128, height: Int = 96, sound: Bool = false, bitrate: Int? = nil) async throws {
    let silent = sound ? url.deletingLastPathComponent().appendingPathComponent("v-\(UUID().uuidString).mov") : url
    let writer = try AVAssetWriter(outputURL: silent, fileType: .mov)
    var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height]
    if let bitrate { settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: bitrate] } // like a camera's high-rate file
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let fps = 10
    for f in 0..<(seconds * fps) {
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
      var pb: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
      VideoEngine.draw(image(width, height, seed: UInt64(f + 1)), into: pb!, width: width, height: height)
      #expect(adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps))))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
    await writer.finishWriting()
    #expect(writer.status == .completed)
    guard sound else { return }
    let tone = url.deletingLastPathComponent().appendingPathComponent("t-\(UUID().uuidString).wav")
    try wav(tone, seconds: Double(seconds))
    let comp = AVMutableComposition()
    let range = CMTimeRange(start: .zero, duration: CMTime(value: CMTimeValue(seconds), timescale: 1))
    let va = AVURLAsset(url: silent), aa = AVURLAsset(url: tone) // tracks only hold their asset weakly: keep both alive
    let v = try await va.loadTracks(withMediaType: .video)[0]
    let a = try await aa.loadTracks(withMediaType: .audio)[0]
    try comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(range, of: v, at: .zero)
    try comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(range, of: a, at: .zero)
    let s = try #require(AVAssetExportSession(asset: comp, presetName: bitrate == nil ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough))
    try await s.export(to: url, as: .mov)
    withExtendedLifetime((va, aa)) {}
  }
}

struct ImageEngineTests {
  @Test func orientationIsBakedIn() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("o.jpg"), out = dir.appendingPathComponent("o.png")
    try Fixture.write(Fixture.image(40, 20), to: src, type: .jpeg, props: [kCGImagePropertyOrientation: 6]) // 90° CW
    try ImageEngine.convert(src, to: .png, at: out)
    let p = try #require(CGImageSourceCreateWithURL(out as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] })
    #expect(p[kCGImagePropertyPixelWidth] as? Int == 20)
    #expect(p[kCGImagePropertyPixelHeight] as? Int == 40)
    #expect((p[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
  }

  @Test func metadataTravelsAndLocationCanBeRemoved() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("c.jpg")
    try Fixture.write(Fixture.image(32, 32), to: src, type: .jpeg, props: Fixture.cameraProps)
    let kept = dir.appendingPathComponent("k.heic")
    let lines = try ImageEngine.convert(src, to: .heic, at: kept)
    let k = try #require(CGImageSourceCreateWithURL(kept as CFURL, nil).map(Facts.image))
    #expect(k.hasGPS == true && k.hasEXIF == true)
    #expect(!lines.contains { $0.contains("Location") })

    var opts = ConvertOptions(); opts.stripLocation = true
    let stripped = dir.appendingPathComponent("s.jpg")
    let l2 = try ImageEngine.convert(src, to: .jpg, at: stripped, options: opts)
    let s = try #require(CGImageSourceCreateWithURL(stripped as CFURL, nil).map(Facts.image))
    #expect(s.hasGPS == false && s.hasEXIF == true)
    #expect(l2.contains("Location removed"))
  }

  @Test func alphaToJpegFlattensAndSaysSo() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("a.png"), out = dir.appendingPathComponent("a.jpg")
    try ImageConverterTests().makePNG(at: src, alpha: true) // fully transparent
    let lines = try ImageEngine.convert(src, to: .jpg, at: out)
    #expect(lines.contains("Transparency → white background"))
    #expect(try ImageConverterTests().firstPixel(out).prefix(3).allSatisfy { $0 > 240 })
  }

  @Test func opaqueImageWithAlphaChannelSaysNothingAboutTransparency() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("o.png"), out = dir.appendingPathComponent("o.jpg")
    let ctx = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(red: 0, green: 0.5, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    try Fixture.write(try #require(ctx.makeImage()), to: src, type: .png)
    #expect(!(try ImageEngine.convert(src, to: .jpg, at: out)).contains("Transparency → white background"))
  }

  @Test func animatedGifToStillSaysFirstFrame() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("g.gif"), out = dir.appendingPathComponent("g.png")
    try Fixture.gif(src, frames: 3, delay: 0.1)
    #expect(try ImageEngine.convert(src, to: .png, at: out).contains("Animation → first frame only"))
  }

  @Test func tooLargeIsRefusedBeforeDecoding() throws {
    // A PNG header that claims 20000×20000 (400 MP) with no pixel data: refused from the header alone.
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("big.png")
    try Fixture.pngHeader(width: 20_000, height: 20_000).write(to: src)
    // ImageIO itself already declines the header at this size (so we say "unreadable"); our 150 MP guard covers the rest.
    let e = #expect(throws: ConvertError.self) { try ImageEngine.convert(src, to: .jpg, at: dir.appendingPathComponent("o.jpg")) }
    #expect(e == .tooLarge || e == .unreadable)
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("o.jpg").path))
  }

  @Test func stripLocationKeepsEverythingElse() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("c.jpg"), out = dir.appendingPathComponent("c-no-location.jpg")
    try Fixture.write(Fixture.image(32, 16), to: src, type: .jpeg, props: Fixture.cameraProps.merging([kCGImagePropertyOrientation: 6]) { $1 })
    let lines = try ImageEngine.strip(.stripLocation, src, at: out)
    let f = try #require(CGImageSourceCreateWithURL(out as CFURL, nil).map(Facts.image))
    #expect(f.hasGPS == false && f.hasEXIF == true)
    #expect(f.width == 16 && f.height == 32) // orientation kept, so it still displays upright
    #expect(lines == ["Location removed"])
  }

  @Test func stripMetadataRemovesCameraInfoButKeepsOrientation() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("c.jpg"), out = dir.appendingPathComponent("c-no-metadata.jpg")
    try Fixture.write(Fixture.image(32, 16), to: src, type: .jpeg, props: Fixture.cameraProps.merging([kCGImagePropertyOrientation: 6]) { $1 })
    try ImageEngine.strip(.stripMetadata, src, at: out)
    let f = try #require(CGImageSourceCreateWithURL(out as CFURL, nil).map(Facts.image))
    #expect(f.hasGPS == false && f.hasEXIF == false)
    #expect(f.width == 16 && f.height == 32)
  }

  @Test func sizeEstimateIsInTheRightBallpark() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("e.png")
    try Fixture.write(Fixture.image(1200, 800), to: src, type: .png)
    let est = SizeEstimator.estimate(src, outputs: [.jpg, .heic, .bmp, .pdf], quality: 0.9)
    #expect(est[.pdf] == nil)
    #expect(est[.bmp] == Int64(1200 * 800 * 4 + 138))
    for o in [OutputID.jpg, .heic] {
      let out = dir.appendingPathComponent("e." + o.ext)
      try ImageEngine.convert(src, to: o, at: out)
      let real = Double(try FileManager.default.attributesOfItem(atPath: out.path)[.size] as! Int)
      let guess = Double(try #require(est[o]))
      #expect(guess > real / 3 && guess < real * 3, "\(o): guess \(guess) vs real \(real)")
    }
  }
}

struct PDFEngineTests {
  @Test func imagesBecomeOnePdfInDropOrder() throws {
    let dir = try tempFolder()
    let a = dir.appendingPathComponent("a.png"), b = dir.appendingPathComponent("b.jpg"), out = dir.appendingPathComponent("a.pdf")
    try Fixture.write(Fixture.image(100, 50), to: a, type: .png)
    try Fixture.write(Fixture.image(30, 60), to: b, type: .jpeg, props: [kCGImagePropertyOrientation: 6])
    try PDFEngine.imagesToPDF([a, b], at: out)
    let doc = try #require(CGPDFDocument(out as CFURL))
    #expect(doc.numberOfPages == 2)
    #expect(doc.page(at: 1)!.getBoxRect(.mediaBox).size == CGSize(width: 100, height: 50))
    #expect(doc.page(at: 2)!.getBoxRect(.mediaBox).size == CGSize(width: 60, height: 30)) // upright
  }

  @Test func pdfPagesBecomeImages() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("r.pdf")
    try Fixture.pdf(src, pages: 3)
    let files = try PDFEngine.pdfToImages(src, to: .png, in: dir, base: "r")
    #expect(files.map(\.lastPathComponent) == ["r 1.png", "r 2.png", "r 3.png"])
    let f = try #require(CGImageSourceCreateWithURL(files[0] as CFURL, nil).map(Facts.image))
    #expect(f.width == 1224 && f.height == 1584) // letter at 2×
  }

  @Test func pdfTextAndScans() throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("t.pdf"), out = dir.appendingPathComponent("t.txt")
    try Fixture.pdf(src, pages: 2)
    try PDFEngine.pdfToText(src, at: out)
    let text = try String(contentsOf: out, encoding: .utf8)
    #expect(text.contains("Daisywheel page 1") && text.contains("Daisywheel page 2"))
    let scan = dir.appendingPathComponent("s.pdf")
    try Fixture.pdf(scan, pages: 1, text: false)
    #expect(throws: ConvertError.noText) { try PDFEngine.pdfToText(scan, at: dir.appendingPathComponent("s.txt")) }
  }

  @Test func notAPdfIsUnreadable() throws {
    let dir = try tempFolder()
    let bad = dir.appendingPathComponent("x.pdf")
    try write("nope", to: bad)
    #expect(throws: ConvertError.unreadable) { try PDFEngine.pdfToImages(bad, to: .png, in: dir, base: "x") }
  }
}

struct AudioEngineTests {
  @Test(arguments: [OutputID.m4a, .alac, .flac, .aiff, .caf, .wav])
  func wavConvertsAndPassesTheCheck(_ o: OutputID) async throws {
    try #require(AudioEngine.probe(o, in: try tempFolder())) // every audio output works on macOS 26
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("tone.wav"), out = dir.appendingPathComponent("out." + o.ext)
    try Fixture.wav(src)
    try await AudioEngine.convert(src, to: o, at: out)
    let back = try AVAudioFile(forReading: out)
    #expect(abs(Double(back.length) / back.fileFormat.sampleRate - 1) <= 0.1)
    #expect(back.fileFormat.channelCount == 2)
  }

  @Test func aacStepsDownHighSampleRatesAndSaysSo() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("hi.wav"), out = dir.appendingPathComponent("hi.m4a")
    try Fixture.wav(src, seconds: 0.5, rate: 96_000)
    let lines = try await AudioEngine.convert(src, to: .m4a, at: out)
    #expect(try AVAudioFile(forReading: out).fileFormat.sampleRate == 48_000)
    #expect(lines.contains("Sample rate 96 kHz → 48 kHz"))
  }

  /// Regression: voice.wav (22.05 kHz mono) → M4A failed because the AAC bit rate was above what the encoder takes at that rate.
  @Test(arguments: [8_000.0, 16_000, 22_050, 32_000, 44_100, 48_000], [1, 2])
  func lowRateSourcesBecomeM4A(_ rate: Double, _ channels: Int) async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("voice.wav"), out = dir.appendingPathComponent("voice.m4a")
    try Fixture.wav(src, seconds: 1, rate: rate, channels: channels)
    try await AudioEngine.convert(src, to: .m4a, at: out, options: { var o = ConvertOptions(); o.aacBitrate = 320_000; return o }())
    let back = try AVAudioFile(forReading: out)
    #expect(back.fileFormat.channelCount == AVAudioChannelCount(channels))
    #expect(abs(Double(back.length) / back.fileFormat.sampleRate - 1) <= 0.1)
    let p = AudioEngine.plan(.m4a, sampleRate: rate, channels: channels, bits: 16, floatPCM: false, aacBitrate: 320_000)
    let range = try #require(AudioEngine.aacBitrates(sampleRate: p.sampleRate, channels: channels))
    #expect(range.contains(Int(p.settings[AVEncoderBitRateKey]!)))
  }

  @Test func probeTriesALowRateMonoFileToo() throws {
    #expect(AudioEngine.probe(.m4a, in: try tempFolder(), sampleRate: 22_050, channels: 1))
    #expect(AudioEngine.aacBitrates(sampleRate: 22_050, channels: 1)!.upperBound < 128_000) // why the old plan failed
  }

  @Test func planKeepsBitDepthForLossless() {
    let p = AudioEngine.plan(.flac, sampleRate: 96_000, channels: 2, bits: 24, floatPCM: false, aacBitrate: 256_000)
    #expect(p.sampleRate == 96_000 && p.settings[AVEncoderBitDepthHintKey] == 24)
    let a = AudioEngine.plan(.m4a, sampleRate: 88_200, channels: 1, bits: 16, floatPCM: false, aacBitrate: 256_000)
    #expect(a.sampleRate == 44_100 && a.settings[AVEncoderBitRateKey] == 128_000)
    let aiff = AudioEngine.plan(.aiff, sampleRate: 44_100, channels: 2, bits: 32, floatPCM: true, aacBitrate: 0)
    #expect(aiff.settings[AVLinearPCMIsFloatKey] == 0 && aiff.settings[AVLinearPCMIsBigEndianKey] == 1)
  }

  @Test func garbageIsUnreadable() async throws {
    let dir = try tempFolder()
    let bad = dir.appendingPathComponent("x.mp3")
    try write("not audio", to: bad)
    await #expect(throws: ConvertError.unreadable) { try await AudioEngine.convert(bad, to: .wav, at: dir.appendingPathComponent("x.wav")) }
  }
}

@Suite(.serialized) struct VideoEngineTests {
  @Test func passthroughPresetChoice() {
    #expect(VideoEngine.preset(for: .mp4, video: kCMVideoCodecType_H264, audio: kAudioFormatMPEG4AAC) == AVAssetExportPresetPassthrough)
    #expect(VideoEngine.preset(for: .mp4, video: kCMVideoCodecType_HEVC, audio: nil) == AVAssetExportPresetHighestQuality)
    #expect(VideoEngine.preset(for: .hevc, video: kCMVideoCodecType_H264, audio: nil) == AVAssetExportPresetHEVCHighestQuality)
    #expect(VideoEngine.preset(for: .hevc, video: kCMVideoCodecType_HEVC, audio: kAudioFormatMPEG4AAC) == AVAssetExportPresetPassthrough)
    #expect(VideoEngine.preset(for: .mov, video: kCMVideoCodecType_HEVC, audio: kAudioFormatLinearPCM) == AVAssetExportPresetPassthrough)
    #expect(VideoEngine.preset(for: .mp4, video: kCMVideoCodecType_H264, audio: kAudioFormatLinearPCM) == AVAssetExportPresetHighestQuality)
  }

  @Test func movToMp4IsLosslessAndChecked() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("clip.mov"), out = dir.appendingPathComponent("clip.mp4")
    try await Fixture.movie(src, seconds: 2, sound: true)
    let lines = try await VideoEngine.convert(src, to: .mp4, at: out)
    #expect(lines.first == "Copied without re-encoding (no quality loss)")
    let f = try await VideoEngine.facts(out)
    #expect(f.videoTracks == 1 && f.audioTracks == 1 && f.width == 128 && f.height == 96)
    #expect(abs((f.duration ?? 0) - 2) <= 0.1)
  }

  @Test func toHevcReencodes() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("clip.mov"), out = dir.appendingPathComponent("clip.mp4")
    try await Fixture.movie(src, seconds: 1, width: 128, height: 96)
    let lines = try await VideoEngine.convert(src, to: .hevc, at: out)
    #expect(lines.first == "Re-encoded as HEVC")
    let codec = try await VideoEngine.codec(AVURLAsset(url: out), .video)
    #expect(codec == kCMVideoCodecType_HEVC)
  }

  @Test func videoToGifAndBack() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("clip.mov"), gif = dir.appendingPathComponent("clip.gif"), back = dir.appendingPathComponent("back.mp4")
    try await Fixture.movie(src, seconds: 1, sound: true)
    let lines = try await VideoEngine.toGIF(src, at: gif, width: 640, fps: 10)
    #expect(lines.contains("Sound removed (GIF has no sound)"))
    let g = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
    #expect(CGImageSourceGetCount(g) == 10)
    #expect(abs(VideoEngine.delays(g).reduce(0, +) - 1) < 0.05)
    try await VideoEngine.fromGIF(gif, to: .mp4, at: back)
    let f = try await VideoEngine.facts(back)
    #expect(abs((f.duration ?? 0) - 1) <= 0.1 && f.width == 128)
  }

  @Test func gifFrameRateHigherThanTheClip() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("clip.mov"), gif = dir.appendingPathComponent("clip.gif")
    try await Fixture.movie(src, seconds: 1) // 10 fps source
    try await VideoEngine.toGIF(src, at: gif, width: 640, fps: 15)
    #expect(CGImageSourceGetCount(try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))) == 15)
  }

  @Test func oddSizedGifIsPaddedToEven() async throws {
    let dir = try tempFolder()
    let gif = dir.appendingPathComponent("odd.gif"), out = dir.appendingPathComponent("odd.mov")
    try Fixture.gif(gif, frames: 4, delay: 0.25, size: 31)
    let lines = try await VideoEngine.fromGIF(gif, to: .mov, at: out)
    #expect(lines.contains("Padded to 32×32 (video needs even sizes)"))
    #expect(abs((try await VideoEngine.facts(out).duration ?? 0) - 1) <= 0.1)
  }

  @Test func stillGifIsRefused() async throws {
    let dir = try tempFolder()
    let gif = dir.appendingPathComponent("one.gif")
    try Fixture.gif(gif, frames: 1, delay: 0.1)
    await #expect(throws: ConvertError.notAnimated) { try await VideoEngine.fromGIF(gif, to: .mp4, at: dir.appendingPathComponent("o.mp4")) }
  }

  @Test func extractAudioAndNoSound() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("clip.mov"), out = dir.appendingPathComponent("clip.m4a")
    try await Fixture.movie(src, seconds: 1, sound: true)
    try await VideoEngine.extractAudio(src, at: out)
    #expect(abs(Double(try AVAudioFile(forReading: out).length) / 48_000 - 1) <= 0.1)
    let mute = dir.appendingPathComponent("mute.mov")
    try await Fixture.movie(mute, seconds: 1)
    await #expect(throws: ConvertError.noAudio) { try await VideoEngine.extractAudio(mute, at: dir.appendingPathComponent("m.m4a")) }
  }
}

struct JobTests {
  @Test func pdfWithManyPagesPublishesOneFolder() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("report.pdf")
    try Fixture.pdf(src, pages: 2)
    let r = try await ConvertJob.run([src], to: .jpg, grants: [dir], fallback: dir)
    #expect(r.outputs.map(\.lastPathComponent) == ["report pages"])
    let pages = try FileManager.default.contentsOfDirectory(atPath: r.outputs[0].path).sorted()
    #expect(pages == ["report 1.jpg", "report 2.jpg"])
    let again = try await ConvertJob.run([src], to: .jpg, grants: [dir], fallback: dir)
    #expect(again.outputs[0].lastPathComponent == "report pages 2") // never overwrites a folder either
  }

  @Test func onePagePdfPublishesOneFile() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("one.pdf")
    try Fixture.pdf(src, pages: 1)
    let r = try await ConvertJob.run([src], to: .png, grants: [dir], fallback: dir)
    #expect(r.outputs.map(\.lastPathComponent) == ["one.png"])
  }

  @Test func toolOutputGetsSuffixAndKeepsTags() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("trip.jpg")
    try Fixture.write(Fixture.image(16, 16), to: src, type: .jpeg, props: Fixture.cameraProps)
    try (src as NSURL).setResourceValue(["Green"], forKey: .tagNamesKey)
    let r = try await ConvertJob.run([src], tool: .stripLocation, grants: [dir], fallback: dir)
    #expect(r.outputs[0].lastPathComponent == "trip-no-location.jpg")
    #expect(try r.outputs[0].resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Green"])
  }

  @Test func failedCheckLeavesNothingBehind() async throws {
    let dir = try tempFolder(), out = try tempFolder()
    let bad = dir.appendingPathComponent("bad.wav")
    try write("not audio", to: bad)
    await #expect(throws: ConvertError.unreadable) { try await ConvertJob.run([bad], to: .m4a, grants: [], fallback: out) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
  }

  @Test func unsupportedPairThrows() async throws {
    let dir = try tempFolder()
    let src = dir.appendingPathComponent("a.png")
    try Fixture.write(Fixture.image(8, 8), to: src, type: .png)
    await #expect(throws: ConvertError.unsupported("MP4")) { try await ConvertJob.run([src], to: .mp4, grants: [dir], fallback: dir) }
  }
}

struct CapabilityTests {
  @Test func probeFindsTheBasicsOnThisMac() {
    let c = Capabilities.probe()
    for o in [OutputID.jpg, .png, .heic, .tiff, .gif, .bmp, .pdf, .txt, .docx, .wav, .aiff, .caf, .m4a, .alac, .flac, .mp4, .mov, .hevc] {
      #expect(c.available(o), "\(o) should be available on macOS 26")
    }
    #expect(c.available(.webp)) // our libwebp encoder (ImageIO itself still can't write WebP)
    #expect(!c.available(.heif)) // no public.heif encoder; HEIC is the same container
  }
}
