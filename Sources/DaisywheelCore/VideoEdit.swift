import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Video editors: Trim, Crop, Speed, Mute, Snapshot. Lossless (passthrough) where the edit allows it: Trim and Mute
/// copy the streams; Crop and Speed re-encode (H.264, or HEVC for HEVC sources).
public enum VideoEdit {
  static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

  static func fileType(_ url: URL) -> AVFileType { url.pathExtension.lowercased() == "mov" ? .mov : .mp4 }

  /// Video + sound tracks of `asset` (or only video when `video`), cut to `range`, in a composition that keeps rotation.
  static func composition(_ asset: AVAsset, range: CMTimeRange, video only: Bool = false) async throws -> AVMutableComposition {
    let comp = AVMutableComposition()
    for track in try await asset.load(.tracks) where track.mediaType == .video || (!only && track.mediaType == .audio) {
      guard let t = comp.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw ConvertError.encodeFailed }
      try t.insertTimeRange(range, of: track, at: .zero)
      t.preferredTransform = try await track.load(.preferredTransform)
    }
    return comp
  }

  @discardableResult
  public static func apply(_ edit: Edit, _ source: URL, at target: URL, progress: @escaping VideoEngine.Progress = { _ in }) async throws -> [String] {
    let asset = AVURLAsset(url: source)
    let before: Facts
    do { before = try await VideoEngine.facts(source) } catch { throw ConvertError.unreadable }
    guard (before.videoTracks ?? 0) > 0, let length = before.duration, length > 0 else { throw ConvertError.noVideo }
    let type = fileType(target)
    var expected = Facts(); expected.videoTracks = 1; expected.width = before.width; expected.height = before.height
    expected.audioTracks = min(before.audioTracks ?? 0, 1)
    var lines: [String] = []
    let hevc = try await VideoEngine.codec(asset, .video) == kCMVideoCodecType_HEVC
    let encoder = hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality

    switch edit {
    case .trim(let a, let b):
      let start = max(0, min(a, length)), end = min(length, max(b, start))
      guard end - start >= 0.1 else { throw ConvertError.limit("The part to keep is too short. Drag the handles further apart.") }
      let range = CMTimeRange(start: time(start), end: time(end))
      try await VideoEngine.export(try await composition(asset, range: range), preset: AVAssetExportPresetPassthrough, as: type, to: target,
                                   keepMetadata: true, progress: progress, metadataFrom: asset)
      expected.duration = end - start
      lines = ["\(OutputCheck.secs(length)) → \(OutputCheck.secs(end - start))", "Copied without re-encoding (no quality loss)"]
    case .mute:
      guard (before.audioTracks ?? 0) > 0 else { throw ConvertError.limit("This video has no sound to remove.") }
      let comp = try await composition(asset, range: CMTimeRange(start: .zero, duration: try await asset.load(.duration)), video: true)
      try await VideoEngine.export(comp, preset: AVAssetExportPresetPassthrough, as: type, to: target, keepMetadata: true, progress: progress, metadataFrom: asset)
      expected.audioTracks = 0; expected.duration = length
      lines = ["Sound removed", "Copied without re-encoding (no quality loss)"]
    case .speed(let x):
      guard x >= 0.25, x <= 4, abs(x - 1) > 0.01 else { throw ConvertError.limit("Pick a speed other than 1×.") }
      let full = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
      let comp = try await composition(asset, range: full)
      comp.scaleTimeRange(CMTimeRange(start: .zero, duration: full.duration), toDuration: CMTimeMultiplyByFloat64(full.duration, multiplier: 1 / x))
      try await VideoEngine.export(comp, preset: encoder, as: type, to: target, keepMetadata: true, progress: progress, metadataFrom: asset) {
        $0.audioTimePitchAlgorithm = .spectral // sound keeps its pitch
      }
      expected.duration = length / x
      lines = ["\(x.formatted())× speed: \(OutputCheck.secs(length)) → \(OutputCheck.secs(length / x))", "Sound keeps its pitch", "Re-encoded as \(hevc ? "HEVC" : "H.264")"]
    case .cropVideo(let r):
      guard let track = try await asset.loadTracks(withMediaType: .video).first, let w = before.width, let h = before.height else { throw ConvertError.noVideo }
      let (natural, transform, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
      let shown = CGRect(origin: .zero, size: natural).applying(transform)
      let upright = transform.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
      let n = r.standard
      // Even sizes (the encoder needs them), at least 16 px.
      let cw = max(16, Int(n.w * Double(w)) / 2 * 2), ch = max(16, Int(n.h * Double(h)) / 2 * 2)
      let cx = min(Double(w - cw), max(0, (n.x * Double(w)).rounded())), cy = min(Double(h - ch), max(0, (n.y * Double(h)).rounded()))
      let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
      layer.setTransform(upright.concatenating(CGAffineTransform(translationX: -cx, y: -cy)), at: .zero)
      let instruction = AVMutableVideoCompositionInstruction()
      instruction.timeRange = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
      instruction.layerInstructions = [layer]
      let video = AVMutableVideoComposition()
      video.renderSize = CGSize(width: cw, height: ch)
      video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, (fps > 0 ? fps : 30).rounded())))
      video.instructions = [instruction]
      try await VideoEngine.export(asset, preset: encoder, as: type, to: target, keepMetadata: true, progress: progress) { $0.videoComposition = video }
      expected.width = cw; expected.height = ch; expected.duration = length
      lines = ["\(w) × \(h) → \(cw) × \(ch)", "Re-encoded as \(hevc ? "HEVC" : "H.264")"]
    default:
      throw ConvertError.unsupported("This edit")
    }
    let after = try await VideoEngine.facts(target)
    let problems = OutputCheck.problems(expected: expected, actual: after, sizeTolerance: 2, durationTolerance: 0.15)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    return lines
  }

  /// One frame, upright, at `seconds` (exact frame; falls back to the nearest one if the decoder can't seek exactly).
  public static func frame(_ url: URL, at seconds: Double, maxSize: CGFloat? = nil) async throws -> CGImage {
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    gen.appliesPreferredTrackTransform = true
    if let maxSize { gen.maximumSize = CGSize(width: maxSize, height: maxSize) }
    gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
    if let img = try? await gen.image(at: time(seconds)).image { return img }
    gen.requestedTimeToleranceBefore = time(0.5); gen.requestedTimeToleranceAfter = time(0.5)
    do { return try await gen.image(at: time(seconds)).image } catch { throw ConvertError.unreadable }
  }

  /// Snapshot: the frame at `seconds` as a PNG at full size.
  @discardableResult
  public static func snapshot(_ source: URL, at seconds: Double, to target: URL) async throws -> [String] {
    let img = try await frame(source, at: seconds)
    guard let d = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw ConvertError.encodeFailed }
    CGImageDestinationAddImage(d, img, nil)
    guard CGImageDestinationFinalize(d), let back = CGImageSourceCreateWithURL(target as CFURL, nil),
          Facts.image(back).width == img.width else { throw ConvertError.checkFailed(["The picture can't be read back."]) }
    return ["Frame at \(OutputCheck.secs(seconds)) · \(img.width) × \(img.height)"]
  }

  /// Evenly spaced small frames for the editors' film strip.
  public static func strip(_ url: URL, count: Int, height: CGFloat = 60) async -> [CGImage] {
    let asset = AVURLAsset(url: url)
    guard let d = try? await asset.load(.duration).seconds, d > 0 else { return [] }
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.maximumSize = CGSize(width: height * 2, height: height)
    gen.requestedTimeToleranceBefore = time(0.5); gen.requestedTimeToleranceAfter = time(0.5)
    var out: [CGImage] = []
    for i in 0..<count {
      if let img = try? await gen.image(at: time(d * (Double(i) + 0.5) / Double(count))).image { out.append(img) }
    }
    return out
  }
}
