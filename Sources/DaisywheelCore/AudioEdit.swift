import AVFoundation
import Foundation

/// Audio editors: Trim, Normalize (integrated loudness, ITU-R BS.1770-4 / EBU R128), Mono ↔ Stereo.
/// Streams in chunks (a long recording never sits in memory) and writes the source's own format;
/// formats macOS can't write (MP3, Ogg…) become M4A.
public enum AudioEdit {
  /// The format to write: the source's when macOS can write it, else M4A.
  public static func output(for source: URL) -> OutputID {
    output(for: source, formatID: (try? AVAudioFile(forReading: source))?.fileFormat.streamDescription.pointee.mFormatID ?? 0)
  }
  static func output(for source: URL, formatID: AudioFormatID) -> OutputID {
    switch source.pathExtension.lowercased() {
    case "wav", "wave": .wav
    case "aif", "aiff", "aifc": .aiff
    case "caf": .caf
    case "flac": .flac
    case "m4a", "mp4", "m4b": formatID == kAudioFormatAppleLossless ? .alac : .m4a
    default: .m4a
    }
  }

  @discardableResult
  public static func apply(_ edit: Edit, _ source: URL, at target: URL) throws -> [String] {
    let input: AVAudioFile
    do { input = try AVAudioFile(forReading: source) } catch { throw ConvertError.unreadable }
    guard input.length > 0 else { throw ConvertError.unreadable }
    let rate = input.processingFormat.sampleRate, inChannels = Int(input.processingFormat.channelCount)
    let asbd = input.fileFormat.streamDescription.pointee
    let o = output(for: source, formatID: asbd.mFormatID)
    var outChannels = inChannels, first: AVAudioFramePosition = 0, last = input.length
    var gain: Float = 1
    var lines: [String] = []
    switch edit {
    case .trim(let a, let b):
      first = AVAudioFramePosition(max(0, a) * rate); last = min(input.length, AVAudioFramePosition(b * rate))
      guard last - first >= AVAudioFramePosition(rate / 10) else { throw ConvertError.limit("The part to keep is too short. Drag the handles further apart.") }
      lines = ["\(OutputCheck.secs(Double(input.length) / rate)) → \(OutputCheck.secs(Double(last - first) / rate))"]
    case .channels(let mono):
      guard mono ? inChannels > 1 : inChannels == 1 else { throw ConvertError.limit(mono ? "This is already mono." : "This is already stereo.") }
      outChannels = mono ? 1 : 2
      lines = [mono ? "Stereo → mono (both sides mixed)" : "Mono → stereo (same sound on both sides)"]
    case .normalize(let target):
      let m = try measure(source)
      guard let loud = m.lufs else { throw ConvertError.limit("This file is silent, so there's nothing to even out.") }
      // Never past −1 dBFS: a loud peak would clip. Then it ends up quieter than the target, and the pill says so.
      let wanted = target - loud, ceiling = -1 - 20 * log10(Double(max(m.peak, 1e-9)))
      let db = min(wanted, ceiling)
      gain = Float(pow(10, db / 20))
      lines = [String(format: "Loudness %.1f → %.1f LUFS", loud, loud + db)]
      if db < wanted - 0.05 { lines.append(String(format: "Kept %.1f dB quieter than %.0f LUFS so the peaks don't clip", wanted - db, target)) }
    default: throw ConvertError.unsupported("This edit")
    }
    let p = AudioEngine.plan(o, sampleRate: rate, channels: outChannels, bits: AudioEngine.sourceBits(asbd),
                             floatPCM: asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, aacBitrate: 256_000)
    guard p.sampleRate == rate else { throw ConvertError.limit("\(o.label) can't hold this file's sample rate. Convert it to WAV first.") }
    do {
      let out = try AVAudioFile(forWriting: target, settings: p.avSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
      try copy(input, from: first, to: last, into: out, gain: gain)
      out.close()
    } catch let e as ConvertError { throw e } catch { throw ConvertError.encodeFailed }
    guard let back = try? AVAudioFile(forReading: target) else { throw ConvertError.checkFailed(["The result can't be read back."]) }
    var expected = Facts()
    expected.duration = Double(last - first) / rate; expected.sampleRate = rate; expected.channels = outChannels
    let problems = OutputCheck.problems(expected: expected, actual: AudioEngine.facts(back))
    guard problems.isEmpty else { throw ConvertError.checkFailed(problems) }
    if o.ext != source.pathExtension.lowercased(), !(o == .m4a && ["m4a", "mp4"].contains(source.pathExtension.lowercased())) {
      lines.append("Saved as \(o.label) (macOS can't write \(source.pathExtension.uppercased()))")
    }
    return lines
  }

  /// Frames [first, last) of `input` → `out`, mixing or doubling channels to fit and scaling by `gain`.
  static func copy(_ input: AVAudioFile, from first: AVAudioFramePosition, to last: AVAudioFramePosition, into out: AVAudioFile, gain: Float) throws {
    let chunk: AVAudioFrameCount = 65_536
    let inF = input.processingFormat, outF = out.processingFormat
    guard let inBuf = AVAudioPCMBuffer(pcmFormat: inF, frameCapacity: chunk),
          let outBuf = AVAudioPCMBuffer(pcmFormat: outF, frameCapacity: chunk) else { throw ConvertError.encodeFailed }
    let ci = Int(inF.channelCount), co = Int(outF.channelCount)
    input.framePosition = first
    while input.framePosition < last {
      try input.read(into: inBuf, frameCount: AVAudioFrameCount(min(AVAudioFramePosition(chunk), last - input.framePosition)))
      let n = Int(inBuf.frameLength)
      if n == 0 { break }
      guard let src = inBuf.floatChannelData, let dst = outBuf.floatChannelData else { throw ConvertError.encodeFailed }
      for c in 0..<co {
        let d = dst[c]
        if co == ci { for i in 0..<n { d[i] = src[c][i] * gain } }
        else if co == 1 { for i in 0..<n { var s: Float = 0; for k in 0..<ci { s += src[k][i] }; d[i] = s / Float(ci) * gain } }
        else { let k = min(c, ci - 1); for i in 0..<n { d[i] = src[k][i] * gain } }
      }
      outBuf.frameLength = AVAudioFrameCount(n)
      try out.write(from: outBuf)
    }
  }

  // MARK: Loudness

  public struct Measure: Equatable, Sendable { public var lufs: Double?; public var peak: Float }

  /// Integrated loudness (BS.1770-4: K-weighting, 400 ms blocks every 100 ms, −70 LUFS absolute and −10 LU relative gates)
  /// and the sample peak. nil loudness = silence.
  public static func measure(_ url: URL) throws -> Measure {
    let file: AVAudioFile
    do { file = try AVAudioFile(forReading: url) } catch { throw ConvertError.unreadable }
    let f = file.processingFormat, channels = Int(f.channelCount), rate = f.sampleRate
    let step = max(1, Int(rate / 10)) // 100 ms
    var filters = (0..<channels).map { _ in KWeighting(rate: rate) }
    var segments: [Double] = [] // Σ over channels of the 100 ms mean squares (weights are 1 for L, R, C; surrounds 1.41)
    var acc = [Double](repeating: 0, count: channels), filled = 0, peak: Float = 0
    guard let buf = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 65_536) else { throw ConvertError.encodeFailed }
    while file.framePosition < file.length {
      try file.read(into: buf)
      let n = Int(buf.frameLength)
      if n == 0 { break }
      guard let data = buf.floatChannelData else { break }
      var i = 0
      while i < n {
        let take = min(n - i, step - filled)
        for c in 0..<channels {
          var s = acc[c]
          for k in i..<(i + take) { let x = data[c][k]; peak = max(peak, abs(x)); let y = filters[c].run(Double(x)); s += y * y }
          acc[c] = s
        }
        filled += take; i += take
        if filled == step {
          segments.append(acc.enumerated().reduce(0) { $0 + $1.element / Double(step) * (channels > 3 && $1.offset >= 3 ? 1.41 : 1) })
          acc = [Double](repeating: 0, count: channels); filled = 0
        }
      }
    }
    return Measure(lufs: integrated(segments), peak: peak)
  }

  /// 400 ms blocks = 4 consecutive 100 ms segments (75 % overlap), then the two gates.
  static func integrated(_ seg: [Double]) -> Double? {
    guard seg.count >= 4 else { return nil }
    let blocks = (0...(seg.count - 4)).map { (seg[$0] + seg[$0 + 1] + seg[$0 + 2] + seg[$0 + 3]) / 4 }
    func lufs(_ z: Double) -> Double { -0.691 + 10 * log10(z) }
    let loud = blocks.filter { $0 > 0 && lufs($0) > -70 }
    guard !loud.isEmpty else { return nil }
    let gate = lufs(loud.reduce(0, +) / Double(loud.count)) - 10
    let kept = loud.filter { lufs($0) > gate }
    return lufs(kept.reduce(0, +) / Double(kept.count))
  }

  /// The two K-weighting biquads (high shelf + high pass) for any sample rate (libebur128's formulas).
  struct KWeighting {
    var b: [Double], a: [Double], b2: [Double], a2: [Double]
    var z = [Double](repeating: 0, count: 4)
    init(rate: Double) {
      var f0 = 1681.974450955533, q = 0.7071752369554196
      var k = tan(.pi * f0 / rate)
      let vh = pow(10, 3.999843853973347 / 20), vb = pow(vh, 0.4996667741545416), a0 = 1 + k / q + k * k
      b = [(vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0]
      a = [2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
      f0 = 38.13547087602444; q = 0.5003270373238773; k = tan(.pi * f0 / rate)
      let d = 1 + k / q + k * k
      b2 = [1, -2, 1]; a2 = [2 * (k * k - 1) / d, (1 - k / q + k * k) / d]
    }
    mutating func run(_ x: Double) -> Double {
      // Direct form II transposed, two stages.
      let y1 = b[0] * x + z[0]; z[0] = b[1] * x - a[0] * y1 + z[1]; z[1] = b[2] * x - a[1] * y1
      let y2 = b2[0] * y1 + z[2]; z[2] = b2[1] * y1 - a2[0] * y2 + z[3]; z[3] = b2[2] * y1 - a2[1] * y2
      return y2
    }
  }

  /// Peaks for the Trim editor's waveform: `count` values 0…1.
  public static func peaks(_ url: URL, count: Int) throws -> (peaks: [Float], seconds: Double) {
    let file: AVAudioFile
    do { file = try AVAudioFile(forReading: url) } catch { throw ConvertError.unreadable }
    let per = max(1, Int(file.length) / max(count, 1))
    guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(per)) else { throw ConvertError.encodeFailed }
    var out: [Float] = []
    while file.framePosition < file.length, out.count < count {
      try file.read(into: buf, frameCount: AVAudioFrameCount(per))
      guard let d = buf.floatChannelData, buf.frameLength > 0 else { break }
      var m: Float = 0
      for c in 0..<Int(buf.format.channelCount) { for i in stride(from: 0, to: Int(buf.frameLength), by: 4) { m = max(m, abs(d[c][i])) } }
      out.append(min(1, m))
    }
    return (out, Double(file.length) / file.processingFormat.sampleRate)
  }
}
