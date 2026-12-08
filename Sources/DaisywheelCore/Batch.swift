import Foundation
import ImageIO

/// Batch drops: every file is its own job, one failure never stops the rest,
/// results come back in drop order.
public enum Batch {
  /// How many jobs run at once: one at a time for video or under Low Power /
  /// serious thermal pressure; otherwise min(4, cores / 2) for images and audio.
  public static func limit(hasVideo: Bool, cores: Int, lowPower: Bool, thermalSerious: Bool) -> Int {
    if hasVideo || lowPower || thermalSerious { return 1 }
    return max(1, min(4, cores / 2))
  }

  public enum Event: Sendable, Equatable {
    case started(Int)
    case progress(Int, Double)
    case finished(Int)
    case failed(Int, String)
  }

  /// Runs `count` jobs with at most `limit` in flight. `job(i)` gets a progress callback for job i.
  public static func run<R: Sendable>(count: Int, limit: Int,
                                      job: @escaping @Sendable (Int, @escaping @Sendable (Double) -> Void) async throws -> R,
                                      events: @escaping @Sendable (Event) -> Void) async -> [Result<R, Error>] {
    var results = [Result<R, Error>?](repeating: nil, count: count)
    await withTaskGroup(of: (Int, Result<R, Error>).self) { group in
      var next = 0
      func launch() {
        let i = next; next += 1
        group.addTask {
          events(.started(i))
          do {
            let r = try await job(i) { events(.progress(i, $0)) }
            events(.finished(i))
            return (i, .success(r))
          } catch {
            events(.failed(i, error.localizedDescription))
            return (i, .failure(error))
          }
        }
      }
      while next < min(limit, count) { launch() }
      for await (i, r) in group {
        results[i] = r
        if Task.isCancelled { group.cancelAll() } else if next < count { launch() }
      }
    }
    return results.map { $0 ?? .failure(CancellationError()) }
  }
}

/// One memory budget for every file job in the app (wheel, Shelf, Services, Shortcuts, Watch Folders, folder mirrors):
/// a job starts only when its estimated peak memory fits beside the jobs already running. 1.0.0 let each drop run
/// min(4, cores / 2) full-size image jobs with no shared cap, so a 20-photo Compress on an 8 GB Mac could swap it to a halt.
public actor JobGate {
  public static let shared = JobGate(memory: ProcessInfo.processInfo.physicalMemory, cores: ProcessInfo.processInfo.activeProcessorCount)

  /// An eighth of the Mac's memory (8 GB → 1 GB, 16 GB → 2 GB); at most min(4, cores / 2) jobs at once.
  public nonisolated let budget: Int64, slots: Int
  private var used: Int64 = 0, running = 0
  private var queue: [(id: Int, cost: Int64, go: CheckedContinuation<Void, Error>)] = []
  private var nextID = 0

  public init(memory: UInt64, cores: Int) {
    budget = max(256 << 20, Int64(memory / 8))
    slots = max(1, min(4, cores / 2))
  }

  /// Measured peak for a still image is up to ~12 bytes per pixel (full-size decode + scaled copy + encoder),
  /// e.g. 48 MP ≈ 550 MB. Video and documents stream: a flat estimate. The largest file of a group counts.
  public static func cost(_ urls: [URL]) -> Int64 {
    urls.map { url -> Int64 in
      switch MediaKind(url: url) {
      case .image, .gif:
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return 64 << 20 }
        return max(64 << 20, Int64(w) * Int64(h) * 12)
      case .video: return 400 << 20
      default: return 128 << 20
      }
    }.max() ?? (64 << 20)
  }

  /// Waits until there is room. A job bigger than the whole budget runs alone. Cancelling a waiting job throws.
  public func admit(_ cost: Int64) async throws {
    try Task.checkCancellation()
    let c = min(cost, budget)
    let id = nextID; nextID += 1
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (go: CheckedContinuation<Void, Error>) in
        queue.append((id, c, go))
        drain()
      }
    } onCancel: { Task { await self.drop(id) } }
  }

  public func release(_ cost: Int64) {
    used -= min(cost, budget); running -= 1
    drain()
  }

  public var load: (used: Int64, running: Int, waiting: Int) { (used, running, queue.count) }

  private func drop(_ id: Int) {
    guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
    queue.remove(at: i).go.resume(throwing: CancellationError())
  }

  /// First come, first served: the head waits for room rather than being overtaken by smaller jobs.
  private func drain() {
    while let head = queue.first, running == 0 || (running < slots && used + head.cost <= budget) {
      queue.removeFirst()
      used += head.cost; running += 1
      head.go.resume()
    }
  }

  /// Every ConvertJob entry point wraps its work in this: wait for room, run, give the room back.
  public static func run<T>(_ sources: [URL], _ body: () async throws -> T) async throws -> T {
    let c = cost(sources)
    try await shared.admit(c)
    do { let r = try await body(); await shared.release(c); return r } catch { await shared.release(c); throw error }
  }
}
