import AppKit
import DaisywheelCore
import SwiftUI

/// Settings › Recipes: chains like "Convert to JPG → Resize 1600 → No Location", each one petal on the Tools wheel's
/// second ring (More…) for the files it applies to. Saved at once.
struct RecipesPane: View {
  let prefs: Preferences
  @State private var recipes: [Recipe] = []

  var body: some View {
    Form {
      Section {
        NoteRow(symbol: "list.bullet.rectangle", color: Brand.sunText,
                text: "A recipe runs its steps in order and saves one copy, named after the recipe: \"trip (Web JPG).jpg\". Find it on Tools › More… for every file it fits.")
      }
      ForEach($recipes) { $r in
        Section {
          HStack(spacing: 8) {
            TextField("Name", text: $r.name).labelsHidden().multilineTextAlignment(.leading).textFieldStyle(.roundedBorder).frame(width: 180)
              .accessibilityLabel("Recipe name")
            Text(kinds(r)).font(.callout).foregroundStyle(r.steps.isEmpty || kinds(r) == "Fits no files" ? AnyShapeStyle(Brand.berry) : AnyShapeStyle(.secondary))
            Spacer()
            Button(role: .destructive) { recipes.removeAll { $0.id == r.id } } label: { Image(systemName: "trash") }
              .buttonStyle(BrandButtonStyle(small: true)).accessibilityLabel("Delete \(r.name)")
          }
          FlowSteps(recipe: $r)
        }
      }
      Section {
        HStack(spacing: 8) {
          Button("New Recipe") { recipes.append(Recipe(name: "My Recipe", steps: [.convert(.jpg)])) }.buttonStyle(BrandButtonStyle(prominent: true, small: true))
          Button("Restore the Example") { if !recipes.contains(.webJPG) { recipes.insert(.webJPG, at: 0) } }.buttonStyle(BrandButtonStyle(small: true))
            .disabled(recipes.contains(.webJPG))
        }
      }
    }
    .onAppear { recipes = prefs.recipes }
    .onChange(of: recipes) { prefs.recipes = recipes }
  }

  private func kinds(_ r: Recipe) -> String {
    let names: [(MediaKind, String)] = [(.image, "photos"), (.pdf, "PDFs"), (.audio, "audio"), (.video, "videos"), (.document, "documents"), (.sheet, "spreadsheets")]
    let fits = names.filter { r.applies($0.0) }.map(\.1)
    return fits.isEmpty ? "Fits no files" : "For " + fits.joined(separator: ", ")
  }
}

/// The steps as removable capsules, then "Add Step" (a menu: Convert to…, Resize to…, Tools).
private struct FlowSteps: View {
  @Binding var recipe: Recipe
  var body: some View {
    HStack(spacing: 5) {
      ForEach(Array(recipe.steps.enumerated()), id: \.offset) { i, step in
        if i > 0 { Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
        HStack(spacing: 4) {
          Text(step.label).font(.system(size: 12, weight: .semibold))
          Button { recipe.steps.remove(at: i) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
            .buttonStyle(.plain).accessibilityLabel("Remove \(step.label)")
        }
        .padding(.horizontal, 9).frame(height: 24)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
      }
      Menu {
        Menu("Convert to") {
          ForEach(OutputID.allCases.filter { ![.heif, .txt].contains($0) }, id: \.self) { o in Button(o.label) { recipe.steps.append(.convert(o)) } }
        }
        Menu("Resize to") { ForEach(Recipe.sizes, id: \.self) { px in Button("\(px) px (long edge)") { recipe.steps.append(.resize(px)) } } }
        Menu("Tool") { ForEach(Recipe.tools, id: \.self) { t in Button(t.label) { recipe.steps.append(.tool(t)) } } }
      } label: { Label("Add Step", systemImage: "plus") }
        .menuStyle(.button).buttonStyle(BrandButtonStyle(small: true)).fixedSize()
        .disabled(recipe.steps.count >= 6)
    }
  }
}
