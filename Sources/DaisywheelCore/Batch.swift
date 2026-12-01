import Foundation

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
