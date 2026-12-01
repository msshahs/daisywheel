import AVFoundation
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import DaisywheelCore

/// The Tools wheel's editors and one-drop edits, recipes. Synthetic files only.
enum EditFixture {
  /// A white picture with a line of big black words (for Copy Text and Redact's text finder).
  static func words(_ text: String, w: Int = 1200, h: Int = 400) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.textPosition = CGPoint(x: 60, y: h / 2 - 30)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 90, nil)])), ctx)
    return ctx.makeImage()!
  }

  static func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height)) // (x, y) from the top-left
    let p = ctx.data!.bindMemory(to: UInt8.self, capacity: 4)
    return (p[0], p[1], p[2], p[3])
  }

  static func size(_ url: URL) -> (Int, Int) {
    let f = Facts.image(CGImageSourceCreateWithURL(url as CFURL, nil)!)
    return (f.width ?? 0, f.height ?? 0)
  }

  static func sine(_ url: URL, seconds: Double, amplitude: Float, rate: Double = 48_000, channels: Int = 1, hz: Float = 1000) throws {
    let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                                                           AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false],
                               commonFormat: .pcmFormatFloat32, interleaved: false)
    let n = AVAudioFrameCount(seconds * rate)
    let buf = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n))
    buf.frameLength = n
    for c in 0..<channels { for i in 0..<Int(n) { buf.floatChannelData![c][i] = amplitude * sin(Float(i) * 2 * .pi * hz / Float(rate)) } }
    try file.write(from: buf)
  }
}

struct ToolsPlannerTests {
  @Test func imageToolsFillThreeRings() {
    let p = WheelPlanner.pages(kinds: [.image], own: [.jpg], caps: .all, recipes: [.webJPG])
    let tools = p[1]
    #expect(tools.items == [.tool(.smaller), .tool(.fit5), .tool(.removeBackground), .tool(.copyText), .tool(.resize), .tool(.crop), .tool(.redact), .more])
    #expect(tools.overflow.first == .recipe(.webJPG)) // recipes open the second ring
    #expect(tools.overflow.suffix(2) == [.more, .back] && tools.overflow.count == 8)
    #expect(tools.deeper.count == 1 && tools.deeper[0].last == .back)
    #expect(tools.all.count == 18) // 17 tools + the recipe, every one reachable
    #expect((0..<tools.rings).allSatisfy { tools.ring($0).count <= WheelPlanner.maxPetals })
  }

  @Test func audioVideoAndBatchRules() {
    #expect(WheelPlanner.tools(kinds: [.audio]).main == [.trim, .normalize, .channels])
    #expect(WheelPlanner.tools(kinds: [.video]).main == [.smaller, .share, .trim, .crop, .speed, .mute, .snapshot])
    // Trim and Snapshot work on one file; editors never open for a mix of kinds.
    #expect(!WheelPlanner.tools(kinds: [.video, .video]).main.contains(.trim))
    #expect(WheelPlanner.tools(kinds: [.video, .video]).main.contains(.crop))
    let mixed = WheelPlanner.tools(kinds: [.image, .video])
    #expect(!(mixed.main + mixed.more).contains { $0.opensEditor })
    let pdfs = WheelPlanner.tools(kinds: [.pdf])
    #expect(pdfs.main == [.smaller, .fit5, .split, .rotate, .organize, .extract])
  }

  @Test func recipesApplyByKind() {
    #expect(Recipe.webJPG.applies(.image))
    #expect(!Recipe.webJPG.applies(.audio) && !Recipe.webJPG.applies(.pdf))
    let podcast = Recipe(name: "Podcast", steps: [.tool(.normalize), .convert(.m4a)])
    #expect(podcast.applies(.audio) && !podcast.applies(.image))
    #expect(!Recipe(name: "Bad", steps: [.convert(.mp4), .resize(1600)]).applies(.video)) // resize is for pictures
    #expect(!Recipe(name: "Empty", steps: []).applies(.image))
    // Audio has tools, so a recipe sits behind More…; documents have none, so it is on the first ring.
    let doc = Recipe(name: "Book", steps: [.convert(.epub)])
    let pages = WheelPlanner.pages(kinds: [.document], own: [.docx], caps: .all, recipes: [doc, podcast])
    #expect(pages.first { $0.kind == .tools }?.items == [.recipe(doc)])
  }

  @Test func recipesAndEditsRoundTrip() throws {
    let defaults = UserDefaults(suiteName: "m3-\(UUID().uuidString)")!
    let prefs = Preferences(defaults)
    #expect(prefs.recipes == [.webJPG]) // the example until the user changes the list
    let mine = Recipe(name: "Tiny", steps: [.convert(.heic), .tool(.fit1)])
    prefs.recipes = [mine]
    #expect(prefs.recipes == [mine])
    prefs.recipes = []
    #expect(prefs.recipes.isEmpty)
    let edits: [Edit] = [.crop(NRect(x: 0.1, y: 0.2, w: 0.5, h: 0.5)), .annotate([Mark(kind: .text, rect: .full, text: "Hi")]), .trim(start: 1, end: 2)]
    #expect(try JSONDecoder().decode([Edit].self, from: JSONEncoder().encode(edits)) == edits)
  }
}

struct ImageEditTests {
  func run(_ edit: Edit, _ tool: ToolID, _ src: URL) async throws -> JobResult {
    try await ConvertJob.run([src], edit: edit, tool: tool, grants: [src.deletingLastPathComponent()])
  }

  @Test func resizePresetsKeepInfoAndNeverEnlarge() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("photo.jpg")
    try Fixture.write(Fixture.image(3200, 2000), to: src, type: .jpeg,
                      props: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Daisy 50mm"], kCGImagePropertyOrientation: 1])
    let r = try await run(.resize(.longEdge(1600)), .resize, src)
    #expect(r.outputs.map(\.lastPathComponent) == ["photo (edited).jpg"])
    #expect(EditFixture.size(r.outputs[0]) == (1600, 1000))
    #expect(r.changes.contains("3200 × 2000 → 1600 × 1000"))
    #expect(Facts.image(CGImageSourceCreateWithURL(r.outputs[0] as CFURL, nil)!).hasEXIF == true) // photo info travels
    #expect(EditFixture.size(try await run(.resize(.percent(25)), .resize, src).outputs[0]) == (800, 500))
    #expect(EditFixture.size(try await run(.resize(.size(300, 300)), .resize, src).outputs[0]) == (300, 300))
    let big = try await run(.resize(.longEdge(3840)), .resize, src)
    #expect(big.outputs.isEmpty && big.changes.first?.contains("nothing to shrink") == true)
  }

  @Test func iconSetNeedsASquare() async throws {
    let dir = try tempFolder(), sq = dir.appendingPathComponent("logo.png"), wide = dir.appendingPathComponent("wide.png")
    try Fixture.write(Fixture.image(600, 600), to: sq, type: .png)
    try Fixture.write(Fixture.image(600, 300), to: wide, type: .png)
    let r = try await run(.resize(.iconSet), .resize, sq)
    let files = try FileManager.default.contentsOfDirectory(atPath: r.outputs[0].path)
    #expect(r.outputs[0].lastPathComponent == "logo (edited) icons")
    #expect(files.filter { $0.hasSuffix(".png") }.count == 7 && files.contains("icon_1024x1024.png"))
    await #expect(throws: ConvertError.self) { try await run(.resize(.iconSet), .resize, wide) }
  }

  @Test func cropAndTurnWorkOnTheUprightPicture() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("turned.jpg")
    try Fixture.write(Fixture.image(400, 300), to: src, type: .jpeg, props: [kCGImagePropertyOrientation: 6]) // shown 300 × 400
    let crop = try await run(.crop(NRect(x: 0, y: 0, w: 0.5, h: 0.25)), .crop, src)
    #expect(EditFixture.size(crop.outputs[0]) == (150, 100))
    let turned = try await run(.turn(quarters: 1, flipH: false, flipV: false), .turn, src)
    #expect(EditFixture.size(turned.outputs[0]) == (400, 300))
    // Flip: the left edge's colour moves to the right edge.
    let img = Fixture.image(64, 32)
    let flipped = try EditEngine.render(.turn(quarters: 0, flipH: true, flipV: false), img)
    let a = EditFixture.pixel(img, 0, 16), b = EditFixture.pixel(flipped, 63, 16)
    #expect(abs(Int(a.r) - Int(b.r)) < 8 && abs(Int(a.g) - Int(b.g)) < 8)
    await #expect(throws: ConvertError.self) { try await run(.crop(NRect(x: 0.5, y: 0.5, w: 0, h: 0)), .crop, src) }
  }

  @Test func redactCoversBoxesAndFindsText() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("card.png")
    try Fixture.write(EditFixture.words("SECRET 4242"), to: src, type: .png)
    let found = try EditEngine.detect(try EditEngine.upright(src), faces: true, text: true)
    #expect(!found.isEmpty) // the words
    let r = try await run(.redact(boxes: [NRect(x: 0, y: 0, w: 0.25, h: 0.25)], faces: false, text: true, style: .black), .redact, src)
    let out = try EditEngine.upright(r.outputs[0])
    #expect(EditFixture.pixel(out, 10, 10).r < 10)                  // the manual box
    #expect(EditFixture.pixel(out, out.width - 5, out.height - 5).r > 240) // untouched white corner
    #expect(throws: ConvertError.self) { try ClipboardConvert.ocr(out) } // no words left to read
    #expect(r.changes.contains { $0.contains("solid black") })
    let blur = try EditEngine.render(.redact(boxes: [.full], faces: false, text: false, style: .blur), EditFixture.words("SECRET 4242"))
    #expect(throws: ConvertError.self) { try ClipboardConvert.ocr(blur) }
  }

  @Test func copyTextAndConvertToTXT() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("note.png")
    try Fixture.write(EditFixture.words("Hello Daisy"), to: src, type: .png)
    #expect(try ConvertJob.copyText([src]).contains("Hello Daisy"))
    let r = try await ConvertJob.run([src], to: .txt, grants: [dir])
    #expect(r.outputs[0].lastPathComponent == "note.txt")
    #expect(try String(contentsOf: r.outputs[0], encoding: .utf8).contains("Hello"))
    let pdf = dir.appendingPathComponent("doc.pdf")
    try Fixture.pdf(pdf, pages: 2)
    #expect(!(try ConvertJob.copyText([pdf])).isEmpty) // a PDF's text layer, no OCR needed
  }

  @Test func annotateAndBackground() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("cut.png")
    try Fixture.write(Fixture.image(200, 100, alpha: true), to: src, type: .png) // left half transparent
    let marks = [Mark(kind: .box, rect: NRect(x: 0.6, y: 0.1, w: 0.3, h: 0.8), color: .red), Mark(kind: .text, rect: NRect(x: 0.05, y: 0.4, w: 0.4, h: 0.2), text: "Hi")]
    let a = try await run(.annotate(marks), .annotate, src)
    let out = try EditEngine.upright(a.outputs[0])
    let edge = EditFixture.pixel(out, 121, 50)
    #expect(edge.r > 200 && edge.g < 80) // the red box's left side
    #expect(a.changes.contains("2 marks drawn"))
    let b = try await run(.background(.white, padding: 0.1), .background, src)
    #expect(EditFixture.size(b.outputs[0]) == (240, 140))
    let bg = try EditEngine.upright(b.outputs[0])
    let corner = EditFixture.pixel(bg, 1, 1), inside = EditFixture.pixel(bg, 40, 70)
    #expect(corner.a == 255 && corner.r > 250 && inside.a == 255 && inside.r > 250) // transparent → white
  }

  @Test func removeBackgroundCutsOutOrSaysWhy() async throws {
    // A subject Vision knows: a dark disc on a light floor with a shadow is often enough; plain shapes may not be.
    let dir = try tempFolder(), src = dir.appendingPathComponent("ball.jpg")
    let ctx = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.85, green: 0.9, blue: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
    ctx.setFillColor(CGColor(red: 0.9, green: 0.3, blue: 0.1, alpha: 1)); ctx.fillEllipse(in: CGRect(x: 200, y: 100, width: 200, height: 200))
    try Fixture.write(ctx.makeImage()!, to: src, type: .jpeg)
    do {
      let r = try await run(.removeBackground, .removeBackground, src)
      #expect(r.outputs[0].lastPathComponent == "ball (no background).png") // JPG can't be transparent
      let out = try EditEngine.upright(r.outputs[0])
      #expect(EditFixture.pixel(out, 5, 5).a == 0)           // the background is gone
      #expect(EditFixture.pixel(out, 300, 200).a == 255)     // the subject stays
    } catch let e as ConvertError {
      #expect(e.localizedDescription.contains("No clear subject"))
    }
  }
}

struct PDFPageEditTests {
  @Test func organizeAndExtract() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("report.pdf")
    try Fixture.pdf(src, pages: 3)
    let words = { (u: URL, i: Int) in PDFDocument(url: u)!.page(at: i)!.string ?? "" }
    let org = try await ConvertJob.run([src], edit: .pages([2, 0]), tool: .organize, grants: [dir])
    #expect(org.outputs[0].lastPathComponent == "report (edited).pdf")
    #expect(PDFDocument(url: org.outputs[0])?.pageCount == 2)
    #expect(words(org.outputs[0], 0) == words(src, 2) && words(org.outputs[0], 1) == words(src, 0))
    #expect(org.changes == ["1 page removed", "Pages reordered"])
    let ex = try await ConvertJob.run([src], edit: .extract([1, 2]), tool: .extract, grants: [dir])
    #expect(ex.outputs[0].lastPathComponent == "report (pages 2, 3).pdf")
    #expect(PDFDocument(url: ex.outputs[0])?.pageCount == 2)
    await #expect(throws: ConvertError.self) { try await ConvertJob.run([src], edit: .extract([]), tool: .extract, grants: [dir]) }
    #expect(try EditEngine.thumbnails(src).count == 3)
  }
}

struct VideoEditTests {
  func movie() async throws -> (URL, URL) {
    let dir = try tempFolder(), src = dir.appendingPathComponent("clip.mov")
    try await Fixture.movie(src, seconds: 4, width: 160, height: 120, sound: true)
    return (dir, src)
  }

  @Test func trimMuteSpeedCrop() async throws {
    let (dir, src) = try await movie()
    let trim = try await ConvertJob.run([src], edit: .trim(start: 1, end: 3), tool: .trim, grants: [dir])
    let t = try await VideoEngine.facts(trim.outputs[0])
    #expect(trim.outputs[0].lastPathComponent == "clip (edited).mov")
    #expect(abs((t.duration ?? 0) - 2) < 0.15 && t.audioTracks == 1)
    let mute = try await ConvertJob.run([src], edit: .mute, tool: .mute, grants: [dir])
    let m = try await VideoEngine.facts(mute.outputs[0])
    #expect(m.audioTracks == 0 && m.videoTracks == 1 && abs((m.duration ?? 0) - 4) < 0.15)
    let fast = try await ConvertJob.run([src], edit: .speed(2), tool: .speed, grants: [dir])
    #expect(abs((try await VideoEngine.facts(fast.outputs[0]).duration ?? 0) - 2) < 0.15)
    let crop = try await ConvertJob.run([src], edit: .cropVideo(NRect(x: 0.25, y: 0, w: 0.5, h: 1)), tool: .crop, grants: [dir])
    let c = try await VideoEngine.facts(crop.outputs[0])
    #expect(c.width == 80 && c.height == 120)
    await #expect(throws: ConvertError.self) { try await ConvertJob.run([src], edit: .trim(start: 2, end: 2.05), tool: .trim, grants: [dir]) }
  }

  @Test func snapshotIsAFullSizePNG() async throws {
    let (dir, src) = try await movie()
    let r = try await ConvertJob.run([src], edit: .snapshot(at: 1.5), tool: .snapshot, grants: [dir])
    #expect(r.outputs[0].lastPathComponent == "clip (frame).png")
    #expect(EditFixture.size(r.outputs[0]) == (160, 120))
    #expect(await VideoEdit.strip(src, count: 4).count == 4)
  }
}

struct AudioEditTests {
  @Test func loudnessMatchesTheStandard() throws {
    // BS.1770: a 1 kHz sine at −20 dBFS on one channel reads −23.0 LUFS (−3.01 at full scale).
    let dir = try tempFolder(), url = dir.appendingPathComponent("tone.wav")
    try EditFixture.sine(url, seconds: 5, amplitude: 0.1)
    let m = try AudioEdit.measure(url)
    #expect(abs((m.lufs ?? 0) + 23.01) < 0.15)
    let quiet = dir.appendingPathComponent("silence.wav")
    try EditFixture.sine(quiet, seconds: 2, amplitude: 0)
    #expect(try AudioEdit.measure(quiet).lufs == nil)
    #expect(abs((try AudioEdit.measure(url.deletingLastPathComponent().appendingPathComponent("tone.wav")).peak) - 0.1) < 0.001)
  }

  @Test func normalizeTrimAndChannels() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("voice.wav")
    try EditFixture.sine(src, seconds: 4, amplitude: 0.05, channels: 2, hz: 440)
    let n = try await ConvertJob.run([src], edit: .normalize(lufs: -16), tool: .normalize, grants: [dir])
    #expect(n.outputs[0].lastPathComponent == "voice (edited).wav")
    #expect(abs((try AudioEdit.measure(n.outputs[0]).lufs ?? 0) + 16) < 0.3)
    // A loud file is held back at −1 dBFS instead of clipping, and the pill says so.
    let loud = dir.appendingPathComponent("loud.wav")
    try EditFixture.sine(loud, seconds: 2, amplitude: 0.9, hz: 440)
    let held = try await ConvertJob.run([loud], edit: .normalize(lufs: -1), tool: .normalize, grants: [dir])
    #expect(try AudioEdit.measure(held.outputs[0]).peak <= 0.892) // −1 dBFS
    #expect(held.changes.contains { $0.contains("don't clip") })

    let trim = try await ConvertJob.run([src], edit: .trim(start: 1, end: 2.5), tool: .trim, grants: [dir])
    let t = try AVAudioFile(forReading: trim.outputs[0])
    #expect(abs(Double(t.length) / t.fileFormat.sampleRate - 1.5) < 0.01)
    let mono = try await ConvertJob.run([src], edit: .instant(.channels, channels: 2)!, tool: .channels, grants: [dir])
    #expect(try AVAudioFile(forReading: mono.outputs[0]).fileFormat.channelCount == 1)
    let back = try await ConvertJob.run([mono.outputs[0]], edit: .instant(.channels, channels: 1)!, tool: .channels, grants: [dir])
    #expect(try AVAudioFile(forReading: back.outputs[0]).fileFormat.channelCount == 2)
    // M4A stays M4A.
    let aac = try await ConvertJob.run([src], to: .m4a, grants: [dir])
    let a = try await ConvertJob.run([aac.outputs[0]], edit: .trim(start: 0, end: 2), tool: .trim, grants: [dir])
    #expect(a.outputs[0].pathExtension == "m4a")
    #expect(try AudioEdit.peaks(src, count: 50).peaks.count == 50)
  }
}

struct RecipeJobTests {
  @Test func webJPGChainsThreeSteps() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("trip.heic")
    let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 33.4, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 111.9, kCGImagePropertyGPSLongitudeRef: "W"]
    try Fixture.write(Fixture.image(3000, 2000), to: src, type: .heic, props: [kCGImagePropertyGPSDictionary: gps])
    let r = try await ConvertJob.run([src], recipe: .webJPG, grants: [dir])
    #expect(r.outputs.map(\.lastPathComponent) == ["trip (Web JPG).jpg"])
    let f = Facts.image(CGImageSourceCreateWithURL(r.outputs[0] as CFURL, nil)!)
    #expect(f.width == 1600 && f.height == 1067 && f.hasGPS == false)
    #expect(r.changes.first == "JPG · 1600 px · No Location")
    // A small picture skips the resize and still gets the other steps.
    let small = dir.appendingPathComponent("icon.png")
    try Fixture.write(Fixture.image(400, 300), to: small, type: .png)
    let s = try await ConvertJob.run([small], recipe: .webJPG, grants: [dir])
    #expect(EditFixture.size(s.outputs[0]) == (400, 300) && s.outputs[0].pathExtension == "jpg")
    #expect(s.changes.contains { $0.contains("nothing to shrink") })
    let wav = dir.appendingPathComponent("x.wav")
    try Fixture.wav(wav)
    await #expect(throws: ConvertError.self) { try await ConvertJob.run([wav], recipe: .webJPG, grants: [dir]) }
  }

  @Test func audioRecipe() async throws {
    let dir = try tempFolder(), src = dir.appendingPathComponent("talk.wav")
    try EditFixture.sine(src, seconds: 3, amplitude: 0.05, channels: 2, hz: 300)
    let r = try await ConvertJob.run([src], recipe: Recipe(name: "Podcast", steps: [.tool(.normalize), .tool(.channels), .convert(.m4a)]), grants: [dir])
    #expect(r.outputs[0].lastPathComponent == "talk (Podcast).m4a")
    #expect(try AVAudioFile(forReading: r.outputs[0]).fileFormat.channelCount == 1)
  }
}
