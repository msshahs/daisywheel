import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// Video jobs through AVFoundation (hardware H.264/HEVC). Passthrough (lossless, near-instant) whenever the
/// codecs already fit the container; re-encode only when needed.
public enum VideoEngine {
  public typealias Progress = @Sendable (Double) -> Void

  // MARK: Facts

  public static func facts(_ url: URL) async throws -> Facts {
    let asset = AVURLAsset(url: url)
    var f = Facts()
    f.duration = try await asset.load(.duration).seconds
    let tracks = try await asset.load(.tracks)
    var v = 0, a = 0, t = 0
    for track in tracks {
      switch track.mediaType {
      case .video:
        v += 1
        if f.width == nil {
          let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
          let r = CGRect(origin: .zero, size: size).applying(transform)
          f.width = Int(abs(r.width).rounded()); f.height = Int(abs(r.height).rounded())
        }
      case .audio:
        a += 1
        if f.sampleRate == nil, let desc = try await track.load(.formatDescriptions).first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
          f.sampleRate = asbd.mSampleRate; f.channels = Int(asbd.mChannelsPerFrame)
        }
      case .text, .subtitle, .closedCaption: t += 1
      default: break
      }
    }
    f.videoTracks = v; f.audioTracks = a; f.textTracks = t
    return f
  }

  static func codec(_ asset: AVAsset, _ type: AVMediaType) async throws -> FourCharCode? {
    guard let track = try await asset.loadTracks(withMediaType: type).first,
          let desc = try await track.load(.formatDescriptions).first else { return nil }
    return CMFormatDescriptionGetMediaSubType(desc)
  }

  // MARK: MP4 / HEVC / MOV

  /// Picks passthrough when the source's codecs already match the target, else the matching encoder preset.
  public static func preset(for o: OutputID, video: FourCharCode?, audio: FourCharCode?) -> String {
    let h264 = video == kCMVideoCodecType_H264, hevc = video == kCMVideoCodecType_HEVC
    let audioOK = audio == nil || audio == kAudioFormatMPEG4AAC || audio == kAudioFormatAppleLossless
    switch o {
    case .mov: return AVAssetExportPresetPassthrough
    case .mp4: return h264 && audioOK ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
    case .hevc: return hevc && audioOK ? AVAssetExportPresetPassthrough : AVAssetExportPresetHEVCHighestQuality
    default: return AVAssetExportPresetHighestQuality
    }
  }

  @discardableResult
  public static func convert(_ source: URL, to o: OutputID, at target: URL, progress: @escaping Progress = { _ in }) async throws -> [String] {
    let asset = AVURLAsset(url: source)
    let before: Facts
    do { before = try await facts(source) } catch { throw ConvertError.unreadable }
    guard (before.videoTracks ?? 0) > 0 else { throw ConvertError.noVideo }
    let fileType: AVFileType = o == .mov ? .mov : .mp4
    var preset = preset(for: o, video: try await codec(asset, .video), audio: try await codec(asset, .audio))
    if preset == AVAssetExportPresetPassthrough,
       !(await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: fileType)) {
      preset = o == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
    }
    try await export(asset, preset: preset, as: fileType, to: target, keepMetadata: true, progress: progress)
    let after = try await facts(target)
    var e = Facts(); e.duration = before.duration; e.width = before.width; e.height = before.height
    e.videoTracks = 1; e.audioTracks = min(before.audioTracks ?? 0, 1)
    let problems = OutputCheck.problems(expected: e, actual: after, sizeTolerance: 2)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    var lines = OutputCheck.changes(from: before, to: after)
    lines.insert(preset == AVAssetExportPresetPassthrough ? "Copied without re-encoding (no quality loss)"
                 : "Re-encoded as \(preset == AVAssetExportPresetHEVCHighestQuality ? "HEVC" : "H.264")", at: 0)
    return lines
  }

  /// Video → M4A: the sound track only, as AAC (passthrough when it already is AAC).
  @discardableResult
  public static func extractAudio(_ source: URL, at target: URL, progress: @escaping Progress = { _ in }) async throws -> [String] {
    let asset = AVURLAsset(url: source)
    let before: Facts
    do { before = try await facts(source) } catch { throw ConvertError.unreadable }
    guard (before.audioTracks ?? 0) > 0 else { throw ConvertError.noAudio }
    try await export(asset, preset: AVAssetExportPresetAppleM4A, as: .m4a, to: target, keepMetadata: true, progress: progress)
    let after = try await facts(target)
    var e = Facts(); e.duration = before.duration; e.audioTracks = 1
    let problems = OutputCheck.problems(expected: e, actual: after)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    return (before.audioTracks ?? 0) > 1 ? ["Only the first sound track was kept"] : []
  }

  static func export(_ asset: AVAsset, preset: String, as fileType: AVFileType, to target: URL, keepMetadata: Bool, progress: @escaping Progress,
                     metadataFrom: AVAsset? = nil, configure: (AVAssetExportSession) -> Void = { _ in }) async throws {
    guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { throw ConvertError.encodeFailed }
    if keepMetadata { session.metadata = try await (metadataFrom ?? asset).load(.metadata) }
    configure(session)
    session.shouldOptimizeForNetworkUse = fileType == .mp4
    nonisolated(unsafe) let s = session // only read for progress while export runs
    let watcher = Task {
      for await state in s.states(updateInterval: 0.1) { // 10 Hz cap
        if case .exporting(let p) = state { progress(p.fractionCompleted) }
      }
    }
    defer { watcher.cancel() }
    do { try await session.export(to: target, as: fileType) }
    catch is CancellationError { throw CancellationError() }
    catch { throw ConvertError.encodeFailed }
    progress(1)
  }

  // MARK: Compress (Tools wheel)

  /// Output size and HEVC bitrate. Smaller: same size, half the source bitrate. Share: at most 1080p
  /// (1920×1080 either way up), about 8 Mbps. Sizes stay even (the encoder needs it).
  public static func compressPlan(_ tool: ToolID, width: Int, height: Int, sourceBitrate: Double, fps: Double) -> (width: Int, height: Int, bitrate: Int) {
    let long = Double(max(width, height)), short = Double(min(width, height))
    let scale = tool == .share ? min(1, 1920 / long, 1080 / short) : 1
    let even = { (v: Double) in max(2, Int((v * scale / 2).rounded()) * 2) }
    let rate = sourceBitrate > 0 ? sourceBitrate : Double(width * height) * max(fps, 24) * 0.15
    // Share: the source's bits per pixel, scaled to the new size (at least a quarter of it), capped at 8 Mbps.
    let bitrate = tool == .share ? min(8_000_000, rate * max(scale * scale, 0.25) * 0.8) : rate * 0.5
    return (even(Double(width)), even(Double(height)), max(200_000, Int(bitrate)))
  }

  /// Re-encodes the picture as HEVC at a lower bitrate; sound is copied when the container takes it, else AAC.
  /// Rotation, metadata and length are kept. Throws `Skip.alreadySmall` when the result isn't smaller.
  @discardableResult
  public static func compress(_ source: URL, tool: ToolID, at target: URL, progress: @escaping Progress = { _ in }) async throws -> [String] {
    let asset = AVURLAsset(url: source)
    let before: Facts
    do { before = try await facts(source) } catch { throw ConvertError.unreadable }
    guard let vtrack = try await asset.loadTracks(withMediaType: .video).first else { throw ConvertError.noVideo }
    let (natural, transform, dataRate, fps) = try await vtrack.load(.naturalSize, .preferredTransform, .estimatedDataRate, .nominalFrameRate)
    let hdr = try await vtrack.load(.mediaCharacteristics).contains(.containsHDRVideo)
    let atrack = try await asset.loadTracks(withMediaType: .audio).first
    let duration = before.duration ?? 0
    let plan = compressPlan(tool, width: Int(natural.width), height: Int(natural.height), sourceBitrate: Double(dataRate), fps: Double(fps))
    let fileType: AVFileType = target.pathExtension.lowercased() == "mov" ? .mov : .mp4

    let reader: AVAssetReader, writer: AVAssetWriter
    do { reader = try AVAssetReader(asset: asset); writer = try AVAssetWriter(outputURL: target, fileType: fileType) }
    catch { throw ConvertError.encodeFailed }
    writer.metadata = try await asset.load(.metadata)
    writer.shouldOptimizeForNetworkUse = fileType == .mp4
    // 10-bit in and out for HDR, so it stays HDR (colour tags travel on the pixel buffers).
    let format = hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    let vout = AVAssetReaderTrackOutput(track: vtrack, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
    vout.alwaysCopiesSampleData = false
    // No AVVideoExpectedSourceFrameRateKey: with a 240 fps hint the encoder ignored the bitrate (16 Mbps for a 3 Mbps target).
    var compression: [String: Any] = [AVVideoAverageBitRateKey: plan.bitrate]
    if hdr { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
    let vin = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: plan.width, AVVideoHeightKey: plan.height,
      AVVideoScalingModeKey: AVVideoScalingModeResizeAspect, AVVideoCompressionPropertiesKey: compression])
    vin.transform = transform
    vin.expectsMediaDataInRealTime = false
    guard reader.canAdd(vout), writer.canAdd(vin) else { throw ConvertError.encodeFailed }
    reader.add(vout); writer.add(vin)
    var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(vout, vin)]
    var audioLine: String?
    if let atrack {
      let desc = try await atrack.load(.formatDescriptions).first
      let codec = desc.map(CMFormatDescriptionGetMediaSubType)
      let copy = fileType == .mov || codec == kAudioFormatMPEG4AAC || codec == kAudioFormatAppleLossless
      let aout = AVAssetReaderTrackOutput(track: atrack, outputSettings: copy ? nil : [AVFormatIDKey: kAudioFormatLinearPCM])
      let ain = copy ? AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: desc)
        : AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVEncoderBitRateKey: 192_000,
                                                               AVNumberOfChannelsKey: min(before.channels ?? 2, 2),
                                                               AVSampleRateKey: min(before.sampleRate ?? 48_000, 48_000)])
      ain.expectsMediaDataInRealTime = false
      if reader.canAdd(aout), writer.canAdd(ain) { reader.add(aout); writer.add(ain); pairs.append((aout, ain)) }
      audioLine = copy ? nil : "Sound re-encoded as AAC"
    }
    guard reader.startReading(), writer.startWriting() else { throw ConvertError.encodeFailed }
    writer.startSession(atSourceTime: .zero)
    try await pump(pairs, reader: reader, duration: duration, progress: progress)
    await writer.finishWriting()
    guard writer.status == .completed, reader.status == .completed else {
      try? FileManager.default.removeItem(at: target)
      try Task.checkCancellation()
      throw ConvertError.encodeFailed
    }
    progress(1)

    let after = try await facts(target)
    let r = CGRect(x: 0, y: 0, width: plan.width, height: plan.height).applying(transform)
    var e = Facts(); e.duration = before.duration; e.width = Int(abs(r.width).rounded()); e.height = Int(abs(r.height).rounded())
    e.videoTracks = 1; e.audioTracks = min(before.audioTracks ?? 0, 1)
    let problems = OutputCheck.problems(expected: e, actual: after, sizeTolerance: 2)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    let inBytes = Compress.bytes(source), outBytes = Compress.bytes(target)
    guard Double(outBytes) <= Double(inBytes) * (1 - Compress.minSaving) else {
      throw Skip.alreadySmall(Compress.alreadySmall(source.lastPathComponent, inBytes))
    }
    var lines = [Compress.sizeLine(inBytes, outBytes), String(format: "Re-encoded as HEVC, about %.1f Mbps", Double(plan.bitrate) / 1_000_000)]
    if plan.width != Int(natural.width) { lines.append("Resized to \(e.width!)×\(e.height!)") }
    if let audioLine { lines.append(audioLine) }
    if (before.audioTracks ?? 0) > 1 { lines.append("Only the first sound track was kept") }
    if (before.textTracks ?? 0) > 0 { lines.append("Subtitles not kept") }
    return lines
  }

  /// Feeds every reader output into its writer input until all are done (the writer interleaves them).
  static func pump(_ pairs: [(AVAssetReaderOutput, AVAssetWriterInput)], reader: AVAssetReader, duration: Double, progress: @escaping Progress) async throws {
    nonisolated(unsafe) let pairs = pairs, reader = reader
    try await withTaskCancellationHandler {
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        let group = DispatchGroup()
        for (i, (output, input)) in pairs.enumerated() {
          group.enter()
          nonisolated(unsafe) var finished = false
          nonisolated(unsafe) var tick = 0
          input.requestMediaDataWhenReady(on: DispatchQueue(label: "daisywheel.compress.\(i)", qos: .userInitiated)) {
            while input.isReadyForMoreMediaData, !finished {
              guard reader.status == .reading, let sample = output.copyNextSampleBuffer(), input.append(sample) else {
                finished = true
                input.markAsFinished()
                group.leave()
                return
              }
              if i == 0, duration > 0 {
                tick += 1
                if tick % 15 == 0 { progress(min(0.99, sample.presentationTimeStamp.seconds / duration)) }
              }
            }
          }
        }
        group.notify(queue: .global()) { done.resume() }
      }
      try Task.checkCancellation()
    } onCancel: { reader.cancelReading() }
  }

  // MARK: Video → GIF

  /// First 15 s at `fps`, at most `width` px wide, looping forever.
  @discardableResult
  public static func toGIF(_ source: URL, at target: URL, width: Int = 640, fps: Int = 10, progress: @escaping Progress = { _ in }) async throws -> [String] {
    let asset = AVURLAsset(url: source)
    let before: Facts
    do { before = try await facts(source) } catch { throw ConvertError.unreadable }
    guard (before.videoTracks ?? 0) > 0, let sw = before.width, let sh = before.height, sw > 0, sh > 0 else { throw ConvertError.noVideo }
    let full = before.duration ?? 0
    let length = min(full, SafetyLimits.maxGIFSeconds)
    let count = max(1, Int((length * Double(fps)).rounded(.down)))
    let scale = min(1, Double(width) / Double(sw))
    let ow = Int((Double(sw) * scale).rounded()), oh = Int((Double(sh) * scale).rounded())

    guard let dst = CGImageDestinationCreateWithURL(target as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw ConvertError.encodeFailed }
    CGImageDestinationSetProperties(dst, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / Double(fps)]] as CFDictionary

    // One sequential decode pass (AVAssetReader), keeping the frame on screen at each GIF tick. No seeking:
    // AVAssetImageGenerator failed to decode exact instants on some H.264 streams (-11821), and seeking costs more.
    let reader: AVAssetReader
    do { reader = try AVAssetReader(asset: asset) } catch { throw ConvertError.unreadable }
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    output.videoComposition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset) // applies rotation
    guard reader.canAdd(output) else { throw ConvertError.unreadable }
    reader.add(output)
    guard reader.startReading() else { throw ConvertError.unreadable }
    defer { reader.cancelReading() }
    var k = 0
    var shown: CVPixelBuffer?
    func emit(_ pb: CVPixelBuffer) throws {
      guard let frame = scaled(pb, width: ow, height: oh) else { throw ConvertError.unreadable }
      CGImageDestinationAddImage(dst, frame, frameProps)
      k += 1
      if k % 5 == 0 { progress(Double(k) / Double(count)) }
    }
    while k < count, let sample = output.copyNextSampleBuffer() {
      try Task.checkCancellation()
      guard let pb = sample.imageBuffer else { continue }
      let pts = sample.presentationTimeStamp.seconds
      while k < count, Double(k) / Double(fps) < pts - 0.000_1 { try emit(shown ?? pb) }
      shown = pb
    }
    while k < count, let pb = shown { try emit(pb) }
    guard k == count, CGImageDestinationFinalize(dst) else { throw ConvertError.encodeFailed }

    guard let out = CGImageSourceCreateWithURL(target as CFURL, nil) else { throw ConvertError.checkFailed(["The result can't be read back."]) }
    let after = Facts.image(out)
    var e = Facts(); e.frames = count; e.width = ow; e.height = oh
    let problems = OutputCheck.problems(expected: e, actual: after, sizeTolerance: 2)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    var lines: [String] = []
    if full > length + 0.05 { lines.append("Only the first \(Int(SafetyLimits.maxGIFSeconds)) s (GIF limit)") }
    if (before.audioTracks ?? 0) > 0 { lines.append("Sound removed (GIF has no sound)") }
    if scale < 1 { lines.append("Resized to \(ow)×\(oh)") }
    lines.append("Colours reduced to 256 (GIF limit)")
    return lines
  }

  // MARK: GIF → MP4 / MOV

  /// Frame delays (seconds) the way browsers play them: under 0.02 s counts as 0.1 s.
  public static func delays(_ src: CGImageSource) -> [Double] {
    (0..<CGImageSourceGetCount(src)).map { i in
      let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
      let g = p?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
      let d = (g?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (g?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
      return d < 0.02 ? 0.1 : d
    }
  }

  @discardableResult
  public static func fromGIF(_ source: URL, to o: OutputID, at target: URL, progress: @escaping Progress = { _ in }) async throws -> [String] {
    let s = try ImageEngine.open(source)
    let n = CGImageSourceGetCount(s.src)
    guard n > 1 else { throw ConvertError.notAnimated }
    guard n <= SafetyLimits.maxFrames else { throw ConvertError.tooManyFrames }
    let d = delays(s.src)
    let total = d.reduce(0, +)
    // H.264 needs even sizes: pad by one pixel at most (white).
    let w = s.width + s.width % 2, h = s.height + s.height % 2
    let writer: AVAssetWriter
    do { writer = try AVAssetWriter(outputURL: target, fileType: o == .mov ? .mov : .mp4) } catch { throw ConvertError.encodeFailed }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
    guard writer.canAdd(input) else { throw ConvertError.encodeFailed }
    writer.add(input)
    guard writer.startWriting() else { throw ConvertError.encodeFailed }
    writer.startSession(atSourceTime: .zero)
    var t = 0.0
    for i in 0..<n {
      try Task.checkCancellation()
      guard let frame = CGImageSourceCreateImageAtIndex(s.src, i, nil), let pool = adaptor.pixelBufferPool else { throw ConvertError.unreadable }
      var pb: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
      guard let pb else { throw ConvertError.encodeFailed }
      draw(frame, into: pb, width: w, height: h)
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
      guard adaptor.append(pb, withPresentationTime: CMTime(seconds: t, preferredTimescale: 600)) else { throw ConvertError.encodeFailed }
      t += d[i]
      if i % 10 == 0 { progress(Double(i) / Double(n)) }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(seconds: total, preferredTimescale: 600))
    await writer.finishWriting()
    guard writer.status == .completed else { throw ConvertError.encodeFailed }
    progress(1)

    let after = try await facts(target)
    var e = Facts(); e.duration = total; e.width = w; e.height = h; e.videoTracks = 1
    let problems = OutputCheck.problems(expected: e, actual: after)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    var lines: [String] = []
    if Facts.image(s.src).hasAlpha == true { lines.append("Transparency → white background") }
    if w != s.width || h != s.height { lines.append("Padded to \(w)×\(h) (video needs even sizes)") }
    return lines
  }

  /// A BGRA pixel buffer drawn into a `width`×`height` image (copied, so the decoder can reuse its buffer).
  static func scaled(_ pb: CVPixelBuffer, width: Int, height: Int) -> CGImage? {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard let src = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                              bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: space, bitmapInfo: info)?.makeImage(),
          let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
    else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(src, in: CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()
  }

  static func draw(_ image: CGImage, into pb: CVPixelBuffer, width: Int, height: Int) {
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.draw(image, in: CGRect(x: 0, y: height - image.height, width: image.width, height: image.height))
  }
}
