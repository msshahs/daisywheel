// Memory self-check (1.0.1, after a 20-photo Compress froze an 8 GB Mac). Built and run by scripts/memory-check.sh;
// never shipped. `memcheck make <dir>` writes synthetic photos; `memcheck job <file> <tool>` runs one Compress and
// prints its peak; `memcheck batch <file> <tool> <n> <ramGB>` runs n copies through a JobGate sized for that Mac.
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

func peakMB() -> Int64 {
  var info = rusage_info_v4()
  _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
  return Int64(info.ri_lifetime_max_phys_footprint) >> 20
}

/// A photo-like gradient with grain, so encoders work as hard as on a real photo.
func photo(_ url: URL, _ w: Int, _ h: Int, _ type: UTType, grain: Int) {
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
  var seed: UInt64 = 42
  for y in 0..<h { for x in 0..<w {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    let n = Int((seed >> 33) % UInt64(grain + 1)) - grain / 2, i = (y * w + x) * 4
    p[i] = UInt8(clamping: x * 255 / w + n); p[i + 1] = UInt8(clamping: y * 255 / h + n); p[i + 2] = UInt8(clamping: (x + y) * 128 / (w + h) + 60 + n)
  } }
  let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(d, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
  _ = CGImageDestinationFinalize(d)
}

let a = CommandLine.arguments
let out = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("memcheck-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: out) }

switch a[1] {
case "make":
  let dir = URL(fileURLWithPath: a[2])
  photo(dir.appendingPathComponent("photo24.jpg"), 6000, 4000, .jpeg, grain: 90)   // 24 MP, ~17 MB
  photo(dir.appendingPathComponent("photo48.jpg"), 8064, 6048, .jpeg, grain: 12)   // 48 MP, ~15 MB
  photo(dir.appendingPathComponent("photo48.heic"), 8064, 6048, .heic, grain: 60)  // 48 MP, ~30 MB
case "job", "batch":
  let file = URL(fileURLWithPath: a[2]), tool = ToolID(rawValue: a[3])!
  let n = a[1] == "job" ? 1 : Int(a[4])!
  let gate = JobGate(memory: UInt64(a[1] == "job" ? 64 : Int(a[5])!) << 30, cores: 8)
  let done = DispatchSemaphore(value: 0)
  nonisolated(unsafe) var failed = 0
  Task.detached {
    let cost = JobGate.cost([file])
    let r = await Batch.run(count: n, limit: n, job: { i, p in
      try await gate.admit(cost)
      defer { Task { await gate.release(cost) } }
      let dir = out.appendingPathComponent("\(i)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      return try await ConvertJob.run([file], tool: tool, grants: [dir], into: dir, progress: p)
    }, events: { _ in })
    failed = r.filter { if case .failure = $0 { true } else { false } }.count
    done.signal()
  }
  done.wait()
  print("peak=\(peakMB()) cost=\(JobGate.cost([file]) >> 20) budget=\(gate.budget >> 20) failed=\(failed)")
default: print("usage: memcheck make <dir> | job <file> <tool> | batch <file> <tool> <n> <ramGB>"); exit(2)
}
