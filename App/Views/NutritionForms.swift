import SwiftUI
import WHOOPCore

private struct FoodDraft: Identifiable { let id = UUID(); var food: NutritionFood }
struct NutritionFoodForm: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var model: NutritionViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var meal = NutritionMeal.breakfast
    @State private var drafts = [FoodDraft(food: NutritionFood())]
    @State private var error: String?
    @State private var favoritesOnly = false
    @State private var task: Task<Void, Never>?
    var body: some View {
        NPage(title: "Add food") {
            Picker(L10n.text("Meal type"), selection: $meal) { ForEach(NutritionMeal.allCases) { Text(L10n.text($0.title)).tag($0) } }.pickerStyle(.segmented).frame(minHeight: 44)
            if let error { NError(message: error) }
            NHeading(title: "Your food", subtitle: "Check each portion, calorie value and macro. Nothing saves automatically.")
            ForEach($drafts) { $draft in
                NCard {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField(L10n.text("Food name"), text: $draft.food.name).font(NFont.label(15)).frame(minHeight: 44).accessibilityLabel(L10n.text("Food name"))
                            Button(role: .destructive) { drafts.removeAll { $0.id == draft.id } } label: { Image(systemName: "xmark.circle").frame(width: 44, height: 44) }.accessibilityLabel(L10n.text("Remove food draft"))
                        }
                        optionalNumber("Portion (grams)", value: $draft.food.grams)
                        NNumberField(title: "Calories (kcal)", value: $draft.food.kcal)
                        NNumberField(title: "Protein (g)", value: $draft.food.protein)
                        NNumberField(title: "Carbs (g)", value: $draft.food.carbs)
                        NNumberField(title: "Fat (g)", value: $draft.food.fat)
                    }
                }.disabled(model.isSaving)
            }
            Button(L10n.text("+ ANOTHER FOOD")) { drafts.append(FoodDraft(food: NutritionFood())) }.buttonStyle(NButton(secondary: true)).disabled(drafts.count >= 30)
            Button(L10n.text(model.isSaving ? "SAVING…" : "SAVE FOOD")) { save() }.buttonStyle(NButton()).disabled(model.isSaving || drafts.isEmpty || drafts.contains { $0.food.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            library
        }.onDisappear { task?.cancel() }
    }
    private var library: some View {
        VStack(alignment: .leading, spacing: 12) {
            NHeading(title: "Your foods")
            Picker(L10n.text("Food library"), selection: $favoritesOnly) { Text(L10n.text("Recent")).tag(false); Text(L10n.text("Favorites")).tag(true) }.pickerStyle(.segmented).frame(minHeight: 44)
            if favoritesOnly {
                if store.nutrition.favorites.isEmpty { NEmpty(title: "No favorites yet", detail: "Tap the star beside a saved meal to keep it here.", symbol: "star") }
                ForEach(store.nutrition.favorites) { favorite in
                    foodLibraryRow(favorite.food) {
                        task = Task { do { try await model.commit(store) { $0.favorites.removeAll { $0.id == favorite.id } } } catch { self.error = error.localizedDescription } }
                    }
                }
            } else {
                if recent.isEmpty { NEmpty(title: "No recent foods", detail: "Saved foods will appear here for quick reuse.", symbol: "clock") }
                ForEach(Array(recent.enumerated()), id: \.offset) { row in foodLibraryRow(row.element, remove: nil) }
            }
        }
    }
    private var recent: [NutritionFood] {
        var seen = Set<String>()
        return store.nutrition.foods.sorted { $0.createdAt > $1.createdAt }.compactMap { entry in
            seen.insert(entry.food.name.lowercased()).inserted ? entry.food : nil
        }.prefix(12).map { $0 }
    }
    private func foodLibraryRow(_ food: NutritionFood, remove: (() -> Void)?) -> some View {
        NCard {
            HStack {
                VStack(alignment: .leading, spacing: 4) { Text(food.name).font(NFont.label(13)); Text(L10n.text("\(nText(food.kcal)) kcal")).font(NFont.body(11)).foregroundStyle(NColor.muted) }
                Spacer()
                Button {
                    if drafts.count == 1 && drafts[0].food.name.isEmpty { drafts = [FoodDraft(food: food)] }
                    else if drafts.count < 30 { drafts.append(FoodDraft(food: food)) }
                } label: { Image(systemName: "plus.circle").frame(width: 44, height: 44) }.disabled(drafts.count >= 30).accessibilityLabel(L10n.text("Add \(food.name) to review"))
                if let remove { Button(role: .destructive, action: remove) { Image(systemName: "trash").frame(width: 44, height: 44) }.disabled(model.isSaving).accessibilityLabel(L10n.text("Remove favorite \(food.name)")) }
            }
        }
    }
    private func optionalNumber(_ title: String, value: Binding<Double?>) -> some View {
        HStack { Text(L10n.text(title)).font(NFont.body(13)); Spacer(); TextField(L10n.text(title), value: value, format: AppNumberStyle()).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 110, minHeight: 44).font(NFont.body(15)).accessibilityLabel(L10n.text(title)) }
    }
    private func save() {
        error = nil
        let foods = drafts.map(\.food), selectedMeal = meal, day = NutritionDay.key(store.selectedDate)
        task = Task { @MainActor in
            do { try await model.commit(store) { data in data.foods.append(contentsOf: foods.map { NutritionFoodEntry(day: day, meal: selectedMeal, food: $0) }) }; dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct NutritionExerciseForm: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var model: NutritionViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var minutes = 30.0
    @State private var kcal = 0.0
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    var body: some View {
        NPage(title: "Activity") {
            NHeading(title: "Log exercise", subtitle: "Name, duration and calories")
            NCard {
                VStack(spacing: 5) {
                    TextField(L10n.text("Activity name"), text: $name).frame(minHeight: 44).accessibilityLabel(L10n.text("Activity name"))
                    NNumberField(title: "Duration (minutes)", value: $minutes)
                    NNumberField(title: "Calories burned (kcal)", value: $kcal)
                }
            }
            if let error { NError(message: error) }
            Button(L10n.text("SAVE EXERCISE")) { save() }.buttonStyle(NButton()).disabled(model.isSaving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.onDisappear { task?.cancel() }
    }
    private func save() {
        let entry = NutritionExercise(day: NutritionDay.key(store.selectedDate), name: name, kcal: kcal, minutes: minutes, estimated: false)
        task = Task { @MainActor in
            do { try await model.commit(store) { $0.exercises.append(entry) }; dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}
