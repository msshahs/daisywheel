import Foundation
import UniformTypeIdentifiers

/// A saved chain of steps shown as one petal on the Tools wheel's second ring,
/// e.g. "Web JPG" = Convert to JPG → Resize to 1600 px → No Location. Edited in Settings › Recipes.
public struct Recipe: Codable, Equatable, Hashable, Sendable, Identifiable {
  public enum Step: Codable, Equatable, Hashable, Sendable {
    case convert(OutputID)
    case tool(ToolID)   // a one-drop tool (Recipe.tools)
    case resize(Int)    // long edge in pixels, never enlarges
  }
  public var id: UUID
  public var name: String
  public var steps: [Step]
  public init(id: UUID = UUID(), name: String, steps: [Step]) { self.id = id; self.name = name; self.steps = steps }

  public static let webJPG = Recipe(id: UUID(uuidString: "5EED0000-0000-4000-8000-000000000001")!, name: "Web JPG",
                                    steps: [.convert(.jpg), .resize(1600), .tool(.stripLocation)])

  /// Tools a recipe may use: the ones that need no editor and work on one file.
  public static let tools: [ToolID] = [.smaller, .smallest, .fit1, .fit2, .fit5, .fit10, .fit25, .share, .stripLocation, .stripMetadata,
                                       .removeBackground, .mute, .normalize, .channels]
  public static let sizes = [640, 1080, 1280, 1600, 2048, 3840]

  /// The kind of file after each step, or nil if a step doesn't apply (then the recipe isn't offered for this kind).
  public func kinds(from kind: MediaKind) -> [MediaKind]? {
    var k = kind, out = [kind]
    for step in steps {
      switch step {
      case .convert(let o):
        guard let op = Catalog.op(o, for: k), Self.oneFile(op) else { return nil }
        k = MediaKind(type: UTType(filenameExtension: o.ext))
      case .tool(let t): guard Self.tools.contains(t), ToolID.all(for: k).contains(t) else { return nil }
      case .resize: guard k == .image else { return nil }
      }
      out.append(k)
    }
    return steps.isEmpty ? nil : out
  }
  public func applies(_ kind: MediaKind) -> Bool { kinds(from: kind) != nil }

  /// Ops that turn one file into exactly one file.
  static func oneFile(_ op: Op) -> Bool {
    switch op { case .pdfToImages, .imagesToPDF: false; default: true }
  }

  /// "JPG · 1600 px · No Location".
  public var summary: String { steps.map(\.label).joined(separator: " · ") }
}

public extension Recipe.Step {
  var label: String {
    switch self {
    case .convert(let o): o.label
    case .tool(let t): t.label
    case .resize(let px): "\(px) px"
    }
  }
}
