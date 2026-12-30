# Nutrition

Food, exercise and weight are entered by hand and stored in the app's main data file. No network is used.

| Area | Files |
| --- | --- |
| Calculations | [calc.ts](../lib/nutrition/calc.ts) |
| Stored types | [NutritionModels.swift](../Core/NutritionModels.swift) |
| Runs the calculator on the iPhone | [NutritionModel.swift](../App/NutritionModel.swift) |
| Screens | [NutritionViews.swift](../App/Views/NutritionViews.swift), [NutritionForms.swift](../App/Views/NutritionForms.swift), [NutritionSettings.swift](../App/Views/NutritionSettings.swift), [NutritionComponents.swift](../App/Views/NutritionComponents.swift) |
| Builds the bundled calculator | [build-nutrition.mjs](../Scripts/build-nutrition.mjs), [validate-nutrition-resource.py](../Scripts/validate-nutrition-resource.py) |

## Calculations

Mifflin–St Jeor uses `10 × kg + 6.25 × cm − 5 × age + 5` (male) or `−161` (female), multiplied by an activity factor of 1.2, 1.375, 1.55, 1.725 or 1.9. The default goal offset is −500 kcal for loss and +300 kcal for gain. The default split is 30% protein, 40% carbohydrate and 30% fat. Every target can be overridden. Automatic targets support ages 18–100, heights 80–250 cm and weights 20–400 kg.

Estimated burn is maintenance plus the exercise you log. The activity level may already include exercise, so logging it again can count it twice.

A day without entries is not treated as a day without eating. Only days you mark as fully logged count toward the weekly balance.

## After changing `calc.ts`

```bash
npm ci && npm test
```

This rebuilds `App/Resources/nutrition-calc.js`. The iPhone build stops if that file no longer matches the source.
