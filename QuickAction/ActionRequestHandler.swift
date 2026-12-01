import AppKit
import UniformTypeIdentifiers
import os

/// Finder › right-click › Quick Actions › Daisywheel (and the preview pane's button). Extensions must be sandboxed,
/// so this one converts nothing: it opens the chosen files with Daisywheel, which shows the wheel at the pointer
/// (click a petal, or arrows / 1–8 / Return). Pattern from Swivel's QuickAction (MIT, THIRD_PARTY.md).
@objc(ActionRequestHandler)
final class ActionRequestHandler: NSObject, NSExtensionRequestHandling {
  private static let log = Logger(subsystem: "app.daisywheel.Daisywheel.QuickAction", category: "request")

  func beginRequest(with context: NSExtensionContext) {
    nonisolated(unsafe) let context = context // used only by this request
    Task { @MainActor in
      await Self.waitForShareKitOptions(context)
      let providers = context.inputItems.compactMap { $0 as? NSExtensionItem }.flatMap { $0.attachments ?? [] }
      var urls: [URL] = []
      for p in providers { if let url = await Self.url(p) { urls.append(url) } }
      Self.log.notice("\(providers.count, privacy: .public) items, \(urls.count, privacy: .public) files, types \(providers.map(\.registeredTypeIdentifiers).description, privacy: .public)")
      // Daisywheel.app/Contents/PlugIns/DaisywheelQuickAction.appex → Daisywheel.app
      let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      guard !urls.isEmpty, app.pathExtension == "app" else {
        return context.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [
          NSLocalizedDescriptionKey: "Daisywheel didn't receive these files from Finder. Try dragging them instead."]))
      }
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      do {
        _ = try await NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: config)
        context.completeRequest(returningItems: nil)
      } catch {
        Self.log.error("open failed: \(error.localizedDescription, privacy: .public)")
        context.cancelRequest(withError: error)
      }
    }
  }

  /// Finder (ShareKit) starts the request, then sends a second message with the options and the files' sandbox access.
  /// Finishing before it arrives crashed us ("Extension Context does not have a Principal Object") and would
  /// hand the app files it can't read, so wait for it: up to 2 s, normally ~10 ms. Other hosts have no such message.
  @MainActor private static func waitForShareKitOptions(_ context: NSExtensionContext) async {
    guard context.responds(to: NSSelectorFromString("options")) else { return }
    for _ in 0..<100 where context.value(forKey: "options") == nil { try? await Task.sleep(for: .milliseconds(20)) }
    try? await Task.sleep(for: .milliseconds(20)) // the access is taken right after the options are stored
  }

  /// A file URL from Finder's item: a file-url item, or (what Finder may send) only an in-place file representation.
  @MainActor private static func url(_ p: NSItemProvider) async -> URL? {
    if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      let url: URL? = await withCheckedContinuation { c in
        p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
          switch item {
          case let url as URL: c.resume(returning: url.isFileURL ? url : nil)
          case let data as Data: c.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
          default: c.resume(returning: nil)
          }
        }
      }
      if let url { return url }
    }
    guard let type = p.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .item) ?? false }) else { return nil }
    return await withCheckedContinuation { c in
      // Only an in-place URL is the original; a copy would be deleted when this handler returns.
      _ = p.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, inPlace, _ in c.resume(returning: inPlace ? url : nil) }
    }
  }
}
