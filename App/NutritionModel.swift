import Foundation
import Combine
import JavaScriptCore
import WHOOPCore

/// Executes the generated TypeScript calculator locally, without networking or keys.
enum NutritionEngine {
    private struct Input: Encodable { let day: String; let data: NutritionData }
    private static let source: String? = Bundle.main.url(forResource: "nutrition-calc", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    static func calculate(_ data: NutritionData, day: String) throws -> NutritionCalculation {
        try NutritionValidation.validate(data)
        guard let source, let context = JSContext() else { throw NutritionError.invalid("The nutrition calculator could not be loaded.") }
        context.evaluateScript(source)
        guard context.exception == nil else { throw NutritionError.invalid("The nutrition calculator could not start.") }
        let input = try ImportReader.jsonEncoder().encode(Input(day: day, data: data))
        guard let text = String(data: input, encoding: .utf8),
              let function = context.objectForKeyedSubscript("NutritionCalc")?.forProperty("calculate"),
              let json = function.call(withArguments: [text])?.toString(), context.exception == nil,
              let output = json.data(using: .utf8) else {
            let message = context.exception?.toString()?.replacingOccurrences(of: "Error: ", with: "") ?? "Check your nutrition settings and entries."
            throw NutritionError.invalid(String(message.prefix(400)))
        }
        return try JSONDecoder().decode(NutritionCalculation.self, from: output)
    }
}

@MainActor
final class NutritionViewModel: ObservableObject {
    @Published private(set) var calculation: NutritionCalculation?
    @Published private(set) var isLoading = false
    @Published private(set) var isSaving = false
    @Published var error: String?
    private var revision = UUID()
    private var calculatedData: NutritionData?
    func refresh(_ data: NutritionData, date: Date) async {
        let day = NutritionDay.key(date)
        if calculation?.day == day, calculatedData == data { return }
        let token = UUID(); revision = token; isLoading = calculation?.day != day; error = nil
        if calculation?.day != day { calculation = nil }
        do {
            let result = try await Task.detached(priority: .userInitiated) { try NutritionEngine.calculate(data, day: day) }.value
            guard revision == token else { return }
            isLoading = false
            try Task.checkCancellation()
            calculation = result; calculatedData = data
        } catch {
            guard revision == token else { return }
            isLoading = false
            if error is CancellationError { return }
            calculation = nil; self.error = error.localizedDescription
        }
    }
    func commit(_ store: AppStore, edit: (inout NutritionData) -> Void) async throws {
        guard !isSaving else { throw NutritionError.invalid("A nutrition save is already in progress.") }
        isSaving = true; defer { isSaving = false }
        let previous = store.nutrition; var next = previous; edit(&next)
        let day = NutritionDay.key(store.selectedDate)
        let snapshot = next
        let result = try await Task.detached(priority: .userInitiated) { try NutritionEngine.calculate(snapshot, day: day) }.value
        try Task.checkCancellation()
        guard store.nutrition == previous else { throw NutritionError.invalid("Your data changed while saving. Review your entry and save again.") }
        try store.updateNutrition(next)
        calculation = result; calculatedData = next; error = nil; revision = UUID()
    }
}
