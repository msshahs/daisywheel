import AVFoundation
import Foundation

/// Audio → M4A (AAC), Apple Lossless, WAV, AIFF, FLAC, CAF through AVAudioFile (AudioToolbox underneath).
/// Reads MP3, AAC, ALAC, WAV, AIFF, FLAC, CAF and the other AudioToolbox decoders.
public enum AudioEngine {
  public struct Plan: Equatable, Sendable {
    public var settings: [String: Double] // numeric AV* keys only, so it stays Sendable + testable
    var avSettings: [String: Any] { settings.mapValues { $0 == $0.rounded() ? NSNumber(value: Int($0)) : NSNumber(value: $0) } }
    public var sampleRate: Double
    public var channels: Int
  }

  /// Bit depth of the source: kept for lossless/PCM outputs; lossy sources become 16-bit.
  static func sourceBits(_ asbd: AudioStreamBasicDescription) -> Int {
    switch asbd.mFormatID {
    case kAudioFormatLinearPCM: return [16, 24, 32].contains(Int(asbd.mBitsPerChannel)) ? Int(asbd.mBitsPerChannel) : 16
    case kAudioFormatAppleLossless, kAudioFormatFLAC:
      switch asbd.mFormatFlags { case 2: return 24; case 3: return 24; case 4: return 32; default: return 16 } // 20-bit → 24
    default: return 16
    }
  }

  /// Settings for the output file. AAC tops out at 48 kHz, so higher rates step down (88.2 → 44.1, 96 → 48).
  public static func plan(_ o: OutputID, sampleRate sr: Double, channels: Int, bits: Int, floatPCM: Bool, aacBitrate: Int) -> Plan {
    var s: [String: Double] = [AVNumberOfChannelsKey: Double(channels)]
    var rate = sr
    switch o {
    case .m4a:
      if sr > 48_000 { rate = sr.truncatingRemainder(dividingBy: 44_100) == 0 ? 44_100 : 48_000 }
      // Low rates allow far less (22.05 kHz mono tops out near 64 kbps; asking more made the writer fail).
      // A rate the encoder can't take at all steps up to 44.1 kHz.
      var range = aacBitrates(sampleRate: rate, channels: channels)
      if range == nil { rate = 44_100; range = aacBitrates(sampleRate: rate, channels: channels) }
      let wanted = channels == 1 ? aacBitrate / 2 : aacBitrate
      s[AVFormatIDKey] = Double(kAudioFormatMPEG4AAC)
      s[AVEncoderBitRateKey] = Double(range.map { min(max(wanted, $0.lowerBound), $0.upperBound) } ?? wanted)
    case .alac:
      s[AVFormatIDKey] = Double(kAudioFormatAppleLossless)
      s[AVEncoderBitDepthHintKey] = Double(min(bits, 32))
    case .flac:
      s[AVFormatIDKey] = Double(kAudioFormatFLAC)
      s[AVEncoderBitDepthHintKey] = Double(min(bits, 24))
    case .wav, .caf, .aiff:
      s[AVFormatIDKey] = Double(kAudioFormatLinearPCM)
      let f = floatPCM && bits == 32 && o != .aiff // AIFF holds integers only
      s[AVLinearPCMBitDepthKey] = Double(bits)
      s[AVLinearPCMIsFloatKey] = f ? 1 : 0
      s[AVLinearPCMIsBigEndianKey] = o == .aiff ? 1 : 0
      s[AVLinearPCMIsNonInterleaved] = 0
    default: break
    }
    s[AVSampleRateKey] = rate
    return Plan(settings: s, sampleRate: rate, channels: channels)
  }

  /// The bit rates Apple's AAC encoder accepts for this sample rate and channel count (kAudioConverterApplicableEncodeBitRates).
  static func aacBitrates(sampleRate: Double, channels: Int) -> ClosedRange<Int>? {
    var pcm = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                          mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(4 * channels),
                                          mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels), mChannelsPerFrame: UInt32(channels),
                                          mBitsPerChannel: 32, mReserved: 0)
    var aac = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
                                          mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
    var conv: AudioConverterRef?
    guard AudioConverterNew(&pcm, &aac, &conv) == noErr, let conv else { return nil }
    defer { AudioConverterDispose(conv) }
    var size: UInt32 = 0
    guard AudioConverterGetPropertyInfo(conv, kAudioConverterApplicableEncodeBitRates, &size, nil) == noErr, size > 0 else { return nil }
    var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
    guard AudioConverterGetProperty(conv, kAudioConverterApplicableEncodeBitRates, &size, &ranges) == noErr,
          let lo = ranges.map(\.mMinimum).min(), let hi = ranges.map(\.mMaximum).max(), hi > 0 else { return nil }
    return Int(lo)...Int(hi)
  }

  static func facts(_ file: AVAudioFile) -> Facts {
    var f = Facts()
    f.sampleRate = file.fileFormat.sampleRate
    f.channels = Int(file.fileFormat.channelCount)
    f.duration = Double(file.length) / file.fileFormat.sampleRate
    f.audioTracks = 1
    return f
  }

  @discardableResult
  public static func convert(_ source: URL, to o: OutputID, at target: URL, options: ConvertOptions = .init()) async throws -> [String] {
    let tags = await songTags(source)
    // M4A/ALAC take tags + artwork through a passthrough export, so the audio is written beside the target first.
    let tagged = !tags.isEmpty && (o == .m4a || o == .alac)
    let written = tagged ? target.deletingLastPathComponent().appendingPathComponent(".untagged-" + target.lastPathComponent) : target
    defer { if tagged { try? FileManager.default.removeItem(at: written) } }
    let input: AVAudioFile
    do { input = try AVAudioFile(forReading: source) } catch { throw ConvertError.unreadable }
    guard input.length > 0 else { throw ConvertError.unreadable }
    let asbd = input.fileFormat.streamDescription.pointee
    let p = plan(o, sampleRate: input.fileFormat.sampleRate, channels: Int(input.fileFormat.channelCount),
                 bits: sourceBits(asbd), floatPCM: asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, aacBitrate: options.aacBitrate)
    let before = facts(input)
    do {
      let output = try AVAudioFile(forWriting: written, settings: p.avSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
      try pump(input, into: output)
      output.close()
    } catch {
      // Not the format: macOS's encoder refused these settings for this file, so say that instead of blaming the format.
      let khz = (p.sampleRate / 1000).formatted(.number.precision(.fractionLength(0...2)))
      throw ConvertError.limit("macOS's \(o.label) encoder couldn't take this file's audio (\(khz) kHz, \(p.channels == 1 ? "mono" : "\(p.channels) channels")). Try WAV or ALAC.")
    }
    if tagged {
      guard let ex = AVAssetExportSession(asset: AVURLAsset(url: written), presetName: AVAssetExportPresetPassthrough) else { throw ConvertError.encodeFailed }
      ex.metadata = tags
      do { try await ex.export(to: target, as: .m4a) } catch { throw ConvertError.encodeFailed }
    } else if o == .caf, !tags.isEmpty {
      writeInfo(tags, to: target)
    }

    guard let back = try? AVAudioFile(forReading: target) else { throw ConvertError.checkFailed(["The result can't be read back."]) }
    let after = facts(back)
    var expected = Facts()
    expected.duration = before.duration; expected.sampleRate = p.sampleRate; expected.channels = p.channels
    let problems = OutputCheck.problems(expected: expected, actual: after)
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    var lines = OutputCheck.changes(from: before, to: after, output: o)
    if !tags.isEmpty { lines.append(tagLine(o, artwork: tags.contains { $0.commonKey == .commonKeyArtwork })) }
    return lines
  }

  /// What happened to the song info, in plain words.
  public static func tagLine(_ o: OutputID, artwork: Bool) -> String {
    switch o {
    case .m4a, .alac: artwork ? "Song info and artwork kept" : "Song info kept"
    case .caf: artwork ? "Song info kept; artwork isn't (CAF has no place for it)" : "Song info kept"
    default: "Song info not kept: macOS can't write tags into \(o.label)"
    }
  }

  /// The source's tags (ID3, iTunes, QuickTime…) as common-key items, which the M4A writer maps to its own keys.
  static func songTags(_ url: URL) async -> [AVMetadataItem] {
    guard let items = try? await AVURLAsset(url: url).load(.commonMetadata) else { return [] }
    var seen = Set<AVMetadataKey>()
    var out: [AVMetadataItem] = []
    for item in items {
      guard let key = item.commonKey, seen.insert(key).inserted, let value = try? await item.load(.value) else { continue }
      let m = AVMutableMetadataItem()
      m.keySpace = .common; m.key = key.rawValue as NSString; m.value = value
      out.append(m)
    }
    return out
  }

  /// CAF: title, artist, album and friends through the AudioToolbox info dictionary (the only format it writes them to).
  static func writeInfo(_ tags: [AVMetadataItem], to url: URL) {
    let map: [AVMetadataKey: String] = [.commonKeyTitle: kAFInfoDictionary_Title, .commonKeyArtist: kAFInfoDictionary_Artist,
                                        .commonKeyAlbumName: kAFInfoDictionary_Album, .commonKeyCreator: kAFInfoDictionary_Composer,
                                        .commonKeyCopyrights: kAFInfoDictionary_Copyright, .commonKeyDescription: kAFInfoDictionary_Comments]
    var info: [String: String] = [:]
    for t in tags { if let k = t.commonKey.flatMap({ map[$0] }), let v = t.stringValue { info[k] = v } }
    var id: AudioFileID?
    guard !info.isEmpty, AudioFileOpenURL(url as CFURL, .readWritePermission, 0, &id) == noErr, let id else { return }
    var dict = info as CFDictionary
    AudioFileSetProperty(id, kAudioFilePropertyInfoDictionary, UInt32(MemoryLayout<CFDictionary>.size), &dict)
    AudioFileClose(id)
  }

  /// Reads in 64k-frame chunks; converts the sample rate only when the plan changed it.
  static func pump(_ input: AVAudioFile, into output: AVAudioFile) throws {
    let chunk: AVAudioFrameCount = 65_536
    let inFormat = input.processingFormat, outFormat = output.processingFormat
    guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk) else { throw ConvertError.encodeFailed }
    if inFormat == outFormat {
      while input.framePosition < input.length {
        try input.read(into: inBuf, frameCount: chunk)
        if inBuf.frameLength == 0 { break }
        try output.write(from: inBuf)
      }
      return
    }
    guard let conv = AVAudioConverter(from: inFormat, to: outFormat),
          let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: chunk) else { throw ConvertError.encodeFailed }
    var done = false
    while true {
      var err: NSError?
      let status = conv.convert(to: outBuf, error: &err) { _, outStatus in
        if done { outStatus.pointee = .endOfStream; return nil }
        do { try input.read(into: inBuf, frameCount: chunk) } catch { done = true; outStatus.pointee = .endOfStream; return nil }
        if inBuf.frameLength == 0 { done = true; outStatus.pointee = .endOfStream; return nil }
        outStatus.pointee = .haveData
        return inBuf
      }
      if status == .error { throw ConvertError.encodeFailed }
      if outBuf.frameLength > 0 { try output.write(from: outBuf) }
      if status == .endOfStream || (status == .inputRanDry && done) { break }
    }
  }

  /// Capability probe: write 1 s of silence and read it back (FLAC can't read back less than one 4,608-frame packet),
  /// through the same plan a conversion uses, for CD stereo and a low-rate mono voice memo (44.1 kHz stereo alone missed failures).
  static func probe(_ o: OutputID, in dir: URL) -> Bool {
    probe(o, in: dir, sampleRate: 44_100, channels: 2) && probe(o, in: dir, sampleRate: 22_050, channels: 1)
  }

  static func probe(_ o: OutputID, in dir: URL, sampleRate: Double, channels: Int) -> Bool {
    let url = dir.appendingPathComponent("probe-\(o.rawValue)-\(Int(sampleRate))-\(channels).\(o.ext)")
    let p = plan(o, sampleRate: sampleRate, channels: channels, bits: 16, floatPCM: false, aacBitrate: 256_000)
    guard let out = try? AVAudioFile(forWriting: url, settings: p.avSettings, commonFormat: .pcmFormatFloat32, interleaved: false),
          let buf = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: 44_100) else { return false }
    buf.frameLength = 44_100 // ≥ 1 s at the probe's rates, ≥ one FLAC packet
    guard (try? out.write(from: buf)) != nil else { return false }
    out.close()
    return ((try? AVAudioFile(forReading: url))?.length ?? 0) > 0
  }
}
