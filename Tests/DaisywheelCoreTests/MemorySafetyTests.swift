import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DaisywheelCore

/// 1.0.1: a 20-photo Compress froze an 8 GB Mac. Jobs now share one memory budget (JobGate). Peak memory per job is
/// measured out of process by scripts/memory-check.sh (Swift Testing runs suites in parallel, so in-process peaks lie).
struct MemorySafetyTests {
  static let gb: UInt64 = 1 << 30

  @Test func budgetAndSlotsFollowTheMac() {
    let air = JobGate(memory: 8 * Self.gb, cores: 8)
    #expect(air.budget == 1 << 30 && air.slots == 4)
    let small = JobGate(memory: 4 * Self.gb, cores: 4)
    #expect(small.budget == 512 << 20 && small.slots == 2)
    let pro = JobGate(memory: 36 * Self.gb, cores: 18)
    #expect(pro.budget > air.budget && pro.slots == 4)
    #expect(JobGate(memory: 1 * Self.gb, cores: 1).budget == 256 << 20) // floor
  }

  @Test func photoCostIsTwelveBytesPerPixel() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("big.jpg")
    let ctx = CGContext(data: nil, width: 4000, height: 3000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, ctx.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(d))
    #expect(JobGate.cost([url]) == 4000 * 3000 * 12)
    #expect(JobGate.cost([dir.appendingPathComponent("clip.mov")]) == 400 << 20)
    #expect(JobGate.cost([dir.appendingPathComponent("missing.heic")]) == 64 << 20) // unreadable: the floor
  }

  /// 20 jobs of 48 MP photos (~550 MB each) on an 8 GB Mac: one at a time, never over budget; small ones share.
  @Test(arguments: [(Int64(550 << 20), 1), (Int64(300 << 20), 3), (Int64(64 << 20), 4)])
  func neverOverBudget(cost: Int64, expected: Int) async {
    let gate = JobGate(memory: 8 * Self.gb, cores: 8)
    final class Peak: @unchecked Sendable {
      private var now = 0, top = 0; private let lock = NSLock()
      func enter() { lock.lock(); now += 1; top = max(top, now); lock.unlock() }
      func leave() { lock.lock(); now -= 1; lock.unlock() }
      var highest: Int { lock.lock(); defer { lock.unlock() }; return top }
    }
    let peak = Peak()
    let results = await Batch.run(count: 20, limit: 20, job: { _, _ in
      try await gate.admit(cost)
      peak.enter()
      try? await Task.sleep(for: .milliseconds(5))
      peak.leave()
      await gate.release(cost)
    }, events: { _ in })
    #expect(results.allSatisfy { (try? $0.get()) != nil })
    #expect(peak.highest == expected)
    let load = await gate.load
    #expect(load.used == 0 && load.running == 0 && load.waiting == 0)
  }

  @Test func stopCancelsWaitingJobs() async throws {
    let gate = JobGate(memory: 8 * Self.gb, cores: 8)
    try await gate.admit(1 << 30) // fills the budget
    let waiting = Task { try await gate.admit(1 << 30) }
    while await gate.load.waiting == 0 { await Task.yield() }
    waiting.cancel()
    await #expect(throws: CancellationError.self) { try await waiting.value }
    #expect(await gate.load.waiting == 0)
    await gate.release(1 << 30)
    #expect(await gate.load.running == 0)
  }

  /// A cancelled "fit under" search stops at its next attempt instead of finishing every encode.
  @Test func compressStopsWhenCancelled() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("noise.jpg")
    let w = 1600, h = 1200
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var seed: UInt64 = 7
    for i in 0..<(w * h * 4) { seed = seed &* 6364136223846793005 &+ 1442695040888963407; p[i] = UInt8(truncatingIfNeeded: seed >> 33) }
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
    #expect(CGImageDestinationFinalize(d))
    let job = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      var o = ConvertOptions(); o.fitBytes = 50_000
      return try Compress.image(url, tool: .fit1, options: o, into: dir, base: "noise (compressed)")
    }
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["noise.jpg"]) // nothing half-written
  }
}
