import CoreGraphics
import Foundation
import Testing
@testable import DaisywheelCore

struct FlipTests {
  func open() -> DragStateMachine {
    var m = DragStateMachine()
    _ = m.handle(.mouseDown(changeCount: 1, keys: Keys(), at: 0))
    _ = m.handle(.mouseDragged(changeCount: 2, hasFiles: true, at: 0.1))
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0.2)) == [.showWheel, .watchScroll])
    return m
  }

  @Test func tabFlipsOncePerPressAndShiftTabGoesBack() {
    var m = open()
    #expect(m.handle(.poll(buttonDown: true, keys: Keys(tab: true), at: 0.3)) == [.flip(1)])
    #expect(m.handle(.poll(buttonDown: true, keys: Keys(tab: true), at: 0.35)).isEmpty) // still held
    #expect(m.handle(.poll(buttonDown: true, keys: Keys(), at: 0.4)).isEmpty)
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift], tab: true), at: 0.5)) == [.flip(-1)])
  }

  @Test func scrollAccumulatesAndCoolsDown() {
    var m = open()
    #expect(m.handle(.scroll(delta: -0.4, at: 1.0)).isEmpty)
    #expect(m.handle(.scroll(delta: -0.7, at: 1.05)) == [.flip(1)])  // down = next
    #expect(m.handle(.scroll(delta: -3, at: 1.1)).isEmpty)           // momentum inside the cooldown
    #expect(m.handle(.scroll(delta: 2, at: 1.5)) == [.flip(-1)])     // up = previous
  }

  @Test func scrollIgnoredWhenWheelClosed() {
    var m = DragStateMachine()
    #expect(m.handle(.scroll(delta: -5, at: 0)).isEmpty)
  }

  @Test func pointerAwayHidesAndTriggerReopens() {
    var m = open()
    #expect(m.handle(.pointerAway) == [.hideWheel])
    #expect(m.state == .fileDrag)
    _ = m.handle(.poll(buttonDown: true, keys: Keys(), at: 0.6))
    #expect(m.handle(.poll(buttonDown: true, keys: Keys([.shift]), at: 0.7)) == [.showWheel, .watchScroll])
  }

  @Test func awayIsEightyPointsPastTheRim() {
    let g = WheelGeometry(count: 8, inner: 52, outer: 150)
    #expect(!g.isAway(CGPoint(x: 0, y: 229)))
    #expect(g.isAway(CGPoint(x: 0, y: 231)))
  }
}

struct CatalogTests {
  @Test func kindsFromExtensions() {
    let k = { (e: String) in MediaKind(url: URL(fileURLWithPath: "/x/a." + e)) }
    #expect(k("heic") == .image)
    #expect(k("JPG") == .image)
    #expect(k("dng") == .image)
    #expect(k("webp") == .image)
    #expect(k("gif") == .gif)
    #expect(k("pdf") == .pdf)
    #expect(k("mp3") == .audio)
    #expect(k("flac") == .audio)
    #expect(k("m4a") == .audio)
    #expect(k("mov") == .video)
    #expect(k("mp4") == .video)
    #expect(k("svg") == .other)   // needs a renderer (not supported yet)
    #expect(k("mkv") == .other)   // needs ffmpeg (not supported yet)
    #expect(k("txt") == .document)  // plain text converts like a document
    #expect(MediaKind(url: URL(fileURLWithPath: "/x/folder", isDirectory: true)) == .folder)
  }

  @Test func everyListedOutputHasAnOp() {
    for kind in MediaKind.allCases {
      for o in Catalog.outputs(for: kind) { #expect(Catalog.op(o, for: kind) != nil, "\(kind) → \(o)") }
    }
    #expect(Catalog.op(.mp4, for: .image) == nil)
    #expect(Catalog.op(.pdf, for: .image) == .imagesToPDF)
    #expect(Catalog.op(.png, for: .pdf) == .pdfToImages(.png))
    #expect(Catalog.op(.mp4, for: .gif) == .gifToVideo(.mp4))
    #expect(Catalog.op(.gif, for: .video) == .videoToGIF)
    #expect(Catalog.op(.m4a, for: .video) == .extractAudio)
    #expect(Catalog.op(.m4a, for: .audio) == .audio(.m4a))
  }
}

struct PlannerTests {
  let caps = Capabilities.all

  @Test func imageWheelHasSevenPlusMoreAndOverflowWithBack() {
    let pages = WheelPlanner.pages(kinds: [.image], own: [.heic], caps: caps)
    #expect(pages.map(\.kind) == [.convert, .tools, .actions])
    let convert = pages[0]
    #expect(convert.items.count == 8)
    #expect(convert.items.last == .more)
    #expect(convert.items.first == .convert(.jpg))
    #expect(convert.overflow.last == .back)
    #expect(convert.overflow.count == 5) // 11 outputs (incl. TXT): 7 + 4 more, then Back
    #expect(convert.dimmed == [.heic])
  }

  @Test func shortListsNeedNoMore() {
    let audio = WheelPlanner.pages(kinds: [.audio], own: [.wav], caps: caps)
    #expect(audio.map(\.kind) == [.convert, .tools, .actions]) // Tools: Trim, Normalize, Channels
    #expect(audio[0].items.count == 6 && audio[0].overflow.isEmpty)
  }

  @Test func capabilitiesRemovePetals() {
    var c = caps
    c.outputs.remove(.webp); c.outputs.remove(.avif)
    let outs = WheelPlanner.sharedOutputs(kinds: [.image], caps: c)
    #expect(!outs.contains(.webp) && !outs.contains(.avif))
  }

  @Test func hiddenFormatsAreLeftOut() {
    let outs = WheelPlanner.sharedOutputs(kinds: [.image], caps: caps, hidden: [.bmp, .gif])
    #expect(!outs.contains(.bmp) && !outs.contains(.gif))
  }

  @Test func smartOrderPutsMostUsedFirstAndKeepsTiesInDefaultOrder() {
    var u = UsageCounts()
    for _ in 0..<3 { u.record(.image, .webp) }
    u.record(.image, .png)
    let outs = WheelPlanner.sharedOutputs(kinds: [.image], caps: caps, usage: u)
    #expect(Array(outs.prefix(4)) == [.webp, .png, .jpg, .heic])
    // Other kinds are unaffected.
    #expect(WheelPlanner.sharedOutputs(kinds: [.audio], caps: caps, usage: u).first == .m4a)
  }

  @Test func mixedImagesShareFormatsAndKeepOwnUndimmed() {
    let pages = WheelPlanner.pages(kinds: [.image, .image], own: [.png, .jpg], caps: caps)
    #expect(pages[0].kind == .convert && pages[0].dimmed.isEmpty)
    let same = WheelPlanner.pages(kinds: [.image, .image], own: [.png, .png], caps: caps)
    #expect(same[0].dimmed == [.png])
  }

  @Test func imagePlusGifShareStillFormats() {
    let outs = WheelPlanner.sharedOutputs(kinds: [.image, .gif], caps: caps)
    #expect(outs.contains(.png) && outs.contains(.pdf) && !outs.contains(.mp4))
  }

  @Test func mixWithNothingSharedOpensOnActionsNeverEmpty() {
    let pages = WheelPlanner.pages(kinds: [.audio, .image], own: [.wav, .png], caps: caps)
    #expect(pages.map(\.kind) == [.actions])
    #expect(pages[0].items.map(\.label) == ["Zip", "Shelf", "Copy Path", "Copy", "Show", "AirDrop", "Move to…", "More…"])
    #expect(pages[0].overflow.map(\.label) == ["Copy to…", "Rename", "Terminal", "Back"])
    let folder = WheelPlanner.pages(kinds: [.folder], own: [nil], caps: caps)
    #expect(folder.map(\.kind) == [.actions])
    let other = WheelPlanner.pages(kinds: [.other], own: [nil], caps: caps)
    #expect(other.map(\.kind) == [.actions])
  }

  @Test func videoAndPdfWheels() {
    let v = WheelPlanner.pages(kinds: [.video], own: [.mov], caps: caps)
    #expect(v[0].items == [.convert(.mp4), .convert(.mov), .convert(.hevc), .convert(.gif), .convert(.m4a)])
    #expect(v[0].dimmed == [.mov])
    let p = WheelPlanner.pages(kinds: [.pdf], own: [.pdf], caps: caps)
    #expect(p[0].items.first == .convert(.png))
    #expect(p[0].items.contains(.convert(.docx)))
    #expect(p.map(\.kind) == [.convert, .tools, .actions])
    #expect(p[1].items == [.tool(.smaller), .tool(.fit5), .tool(.split), .tool(.rotate), .tool(.organize), .tool(.extract), .more])
    #expect(p[1].overflow == [.tool(.smallest), .tool(.fit10), .tool(.fit25), .back])
    #expect(v[1].items == [.tool(.smaller), .tool(.share), .tool(.trim), .tool(.crop), .tool(.speed), .tool(.mute), .tool(.snapshot)])
  }

  @Test func toolsPerKindAndDefaults() {
    let img = WheelPlanner.pages(kinds: [.image], own: [.heic], caps: caps)[1]
    #expect(img.items == [.tool(.smaller), .tool(.fit5), .tool(.removeBackground), .tool(.copyText), .tool(.resize), .tool(.crop), .tool(.redact), .more])
    #expect(img.overflow == [.tool(.turn), .tool(.annotate), .tool(.background), .tool(.stripLocation), .tool(.stripMetadata), .tool(.smallest), .more, .back])
    #expect(img.deeper == [[.tool(.fit1), .tool(.fit2), .tool(.fit10), .tool(.fit25), .back]])
    // The user's chosen defaults move to the first ring.
    let mine = WheelPlanner.tools(kinds: [.image], compress: .smallest, fit: .fit25)
    #expect(mine.main.prefix(2) == [.smallest, .fit25])
    // PDFs have no 1 MB target: the next one up is used.
    #expect(WheelPlanner.tools(kinds: [.pdf], fit: .fit1).main.contains(.fit5))
    // Merge needs 2+ files and a PDF. GIFs get no tools: a GIF holds no camera info or location to remove (1.0.1).
    #expect(WheelPlanner.tools(kinds: [.pdf, .image]).main == [.smaller, .fit5, .merge])
    #expect(WheelPlanner.tools(kinds: [.pdf, .pdf]).main.contains(.merge))
    #expect(!WheelPlanner.tools(kinds: [.image, .image]).main.contains(.merge))
    #expect(WheelPlanner.tools(kinds: [.gif]).main.isEmpty)
    #expect(WheelPlanner.tools(kinds: [.image, .video]).main == [.smaller])
    #expect(WheelPlanner.tools(kinds: [.document]).main.isEmpty)
    for t in ToolID.allCases { #expect(t.label.count <= 11, "\(t) label fits a petal") }
  }

  @Test func zipFilesGetUnzipAndDocumentsGetPDF() {
    let z = WheelPlanner.pages(kinds: [.archive], own: [nil], caps: caps)
    #expect(z.map(\.kind) == [.actions] && z[0].items[0] == .action(.unzip) && !z[0].items.contains(.action(.zip)))
    let mixed = WheelPlanner.pages(kinds: [.archive, .image], own: [nil, .png], caps: caps)
    #expect(mixed.last?.items[0] == .action(.zip))
    let d = WheelPlanner.pages(kinds: [.document], own: [nil], caps: caps)
    #expect(d[0].items == [.convert(.pdf), .convert(.docx), .convert(.txt), .convert(.html), .convert(.md), .convert(.epub)])
    let k = { (e: String) in MediaKind(url: URL(fileURLWithPath: "/x/a.\(e)")) }
    #expect(k("docx") == .document && k("doc") == .document && k("rtf") == .document && k("zip") == .archive)
  }
}

struct PreferencesTests {
  func prefs() throws -> (Preferences, () -> Void) {
    let suite = "dw-tests-\(UUID().uuidString)"
    let d = try #require(UserDefaults(suiteName: suite))
    return (Preferences(d), { d.removePersistentDomain(forName: suite) })
  }

  @Test func defaultsMatchTheBrief() throws {
    let (p, done) = try prefs(); defer { done() }
    #expect(p.trigger == .shift)
    #expect(p.quality == 0.9)
    #expect(!p.stripLocation && !p.haptics && !p.sound && !p.onboarded)
    #expect(p.aacBitrate == 256_000 && p.gifWidth == 640)
    #expect(p.hiddenOutputs.isEmpty)
  }

  @Test func valuesRoundTrip() throws {
    let (p, done) = try prefs(); defer { done() }
    p.trigger = .option; p.quality = 0.6; p.stripLocation = true; p.hiddenOutputs = [.bmp, .caf]
    var u = p.usage; u.record(.image, .png); p.usage = u
    #expect(p.trigger == .option && p.quality == 0.6 && p.options.stripLocation)
    #expect(p.hiddenOutputs == [.bmp, .caf])
    #expect(p.usage.count(.image, .png) == 1)
    p.resetUsage()
    #expect(p.usage.count(.image, .png) == 0)
  }

  @Test func conflictWarnings() {
    #expect(TriggerConflicts.warnings(running: ["Finder", "Safari"], trigger: .shift).isEmpty)
    let w = TriggerConflicts.warnings(running: ["Tangerine", "Dropover", "Yoink"], trigger: .shift)
    #expect(w.count == 3)
    #expect(w[0].contains("Tangerine") && w[0].contains("⇧"))
    let opt = TriggerConflicts.warnings(running: ["Tangerine", "Dropover"], trigger: .option)
    #expect(opt.isEmpty) // neither uses ⌥
  }
}

struct BatchTests {
  actor Gauge {
    var now = 0, peak = 0
    func enter() { now += 1; peak = max(peak, now) }
    func leave() { now -= 1 }
  }

  final class Log: @unchecked Sendable {
    private let lock = NSLock(); private var items: [Batch.Event] = []
    func add(_ e: Batch.Event) { lock.lock(); items.append(e); lock.unlock() }
    var all: [Batch.Event] { lock.lock(); defer { lock.unlock() }; return items }
  }

  @Test func oneFailureNeverStopsTheRestAndLimitHolds() async {
    let gauge = Gauge(), log = Log()
    let results = await Batch.run(count: 6, limit: 2, job: { i, progress in
      await gauge.enter()
      try? await Task.sleep(for: .milliseconds(20))
      progress(0.5)
      await gauge.leave()
      if i == 2 { throw ConvertError.unreadable }
      return i * 10
    }, events: { log.add($0) })
    #expect(results.count == 6)
    #expect(results.compactMap { try? $0.get() } == [0, 10, 30, 40, 50]) // drop order kept
    if case .failure(let e) = results[2] { #expect(e as? ConvertError == .unreadable) } else { Issue.record("job 2 should fail") }
    #expect(await gauge.peak <= 2)
    #expect(log.all.contains(.failed(2, ConvertError.unreadable.localizedDescription)))
    #expect(log.all.filter { if case .finished = $0 { true } else { false } }.count == 5)
  }

  @Test func concurrencyRule() {
    #expect(Batch.limit(hasVideo: false, cores: 10, lowPower: false, thermalSerious: false) == 4)
    #expect(Batch.limit(hasVideo: false, cores: 4, lowPower: false, thermalSerious: false) == 2)
    #expect(Batch.limit(hasVideo: false, cores: 1, lowPower: false, thermalSerious: false) == 1)
    #expect(Batch.limit(hasVideo: true, cores: 10, lowPower: false, thermalSerious: false) == 1)
    #expect(Batch.limit(hasVideo: false, cores: 10, lowPower: true, thermalSerious: false) == 1)
    #expect(Batch.limit(hasVideo: false, cores: 10, lowPower: false, thermalSerious: true) == 1)
  }
}

struct OutputCheckTests {
  @Test func matchingFactsPass() {
    var e = Facts(); e.width = 10; e.height = 20; e.duration = 5; e.sampleRate = 48_000; e.channels = 2
    #expect(OutputCheck.problems(expected: e, actual: e).isEmpty)
    var a = e; a.duration = 5.09
    #expect(OutputCheck.problems(expected: e, actual: a).isEmpty) // within ±0.1 s
  }

  @Test func mismatchesFailInPlainWords() {
    var e = Facts(); e.width = 40; e.height = 20; e.duration = 10; e.audioTracks = 1; e.videoTracks = 1; e.sampleRate = 96_000; e.channels = 2; e.pages = 3
    var a = Facts(); a.width = 20; a.height = 40; a.duration = 8.2; a.audioTracks = 0; a.videoTracks = 1; a.sampleRate = 44_100; a.channels = 1; a.pages = 2
    let p = OutputCheck.problems(expected: e, actual: a)
    #expect(p.contains("Size changed: 40×20 → 20×40 (turned sideways)."))
    #expect(p.contains("Length changed: 10.0 s → 8.2 s."))
    #expect(p.contains("The sound is missing."))
    #expect(p.contains("Sample rate changed: 96 kHz → 44.1 kHz."))
    #expect(p.contains("Channels changed: 2 → 1."))
    #expect(p.contains("Pages: 3 → 2."))
    #expect(!p.contains("The picture is missing."))
  }

  @Test func sizeToleranceForScaledOutputs() {
    var e = Facts(); e.width = 640; e.height = 361
    var a = Facts(); a.width = 640; a.height = 360
    #expect(!OutputCheck.problems(expected: e, actual: a).isEmpty)
    #expect(OutputCheck.problems(expected: e, actual: a, sizeTolerance: 2).isEmpty)
  }

  @Test func whatChangedLines() {
    var s = Facts(); s.hasAlpha = true; s.hasGPS = true; s.hasEXIF = true; s.hasGainMap = true; s.profile = "Display P3"; s.frames = 4
    var o = Facts(); o.hasAlpha = false; o.hasGPS = false; o.hasEXIF = false; o.hasGainMap = false; o.profile = "sRGB IEC61966-2.1"; o.frames = 1
    let c = OutputCheck.changes(from: s, to: o, output: .bmp)
    #expect(c.contains("Transparency → white background"))
    #expect(c.contains("Animation → first frame only"))
    #expect(c.contains("Location not kept"))
    #expect(c.contains("Photo info (camera, date) not kept — BMP can't store it"))
    #expect(c.contains("HDR brightness boost not kept"))
    #expect(c.contains("Colour profile Display P3 → sRGB IEC61966-2.1"))
    #expect(OutputCheck.changes(from: s, to: o, locationRemoved: true).contains("Location removed"))
    #expect(OutputCheck.changes(from: s, to: s).isEmpty)
    var v = Facts(); v.audioTracks = 2; v.textTracks = 2; v.sampleRate = 96_000
    var w = Facts(); w.audioTracks = 1; w.textTracks = 0; w.sampleRate = 48_000
    #expect(OutputCheck.changes(from: v, to: w) == ["Sound tracks 2 → 1", "Subtitles 2 → 0", "Sample rate 96 kHz → 48 kHz"])
  }

  @Test func errorsReadAsPlainWords() {
    #expect(ConvertError.locked.localizedDescription.contains("password-protected"))
    #expect(ConvertError.checkFailed(["Length changed."]).localizedDescription.hasSuffix("wasn't saved. Length changed."))
  }
}

struct SizeEstimatorTests {
  @Test func extrapolationScalesByPixels() {
    #expect(SizeEstimator.extrapolate(sampleBytes: 1_600, samplePixels: 100, fullPixels: 400) == 4_600)
    #expect(SizeEstimator.extrapolate(sampleBytes: 100, samplePixels: 100, fullPixels: 400) == 600) // overhead floor
    #expect(SizeEstimator.extrapolate(sampleBytes: 100, samplePixels: 0, fullPixels: 400) == 0)
    #expect(SizeEstimator.label(1_234_567).hasPrefix("≈ 1.2"))
  }
}

struct StagingSweepTests {
  @Test func removesOnlyOldStagingFolders() throws {
    let tmp = try tempFolder()
    let fm = FileManager.default
    let old = tmp.appendingPathComponent(UUID().uuidString), fresh = tmp.appendingPathComponent(UUID().uuidString)
    // A folder named "TemporaryItems" is privacy-protected outside its real place, so test the NSIRD name at the root.
    let ird = tmp.appendingPathComponent("NSIRD_Daisywheel_abc", isDirectory: true)
    let keep = tmp.appendingPathComponent("not-ours")
    for d in [old, fresh, ird, keep] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
    let past = Date(timeIntervalSinceNow: -3_600)
    for d in [old, ird, keep] { try fm.setAttributes([.modificationDate: past], ofItemAtPath: d.path) }
    let swept = Output.sweepStaging(in: tmp)
    #expect(swept == 2, "swept \(swept)")
    #expect(!fm.fileExists(atPath: old.path))
    #expect(!fm.fileExists(atPath: ird.path))
    #expect(fm.fileExists(atPath: fresh.path) && fm.fileExists(atPath: keep.path))
  }

  @Test func folderNamesHaveNoDot() {
    #expect(Output.name(base: "report pages", ext: "", attempt: 1) == "report pages")
    #expect(Output.name(base: "report pages", ext: "", attempt: 2) == "report pages 2")
  }
}
