export const coffeeProcessingMethods = ["Washed", "Unwashed", "Semi-washed", "Anaerobic", "Fermented"] as const;

export type CoffeeProcessingMethod = (typeof coffeeProcessingMethods)[number];
export type CoffeeCalculationRule = "Washed" | "Unwashed / UG";

export function isCoffeeProcessingMethod(value: string): value is CoffeeProcessingMethod {
  return coffeeProcessingMethods.some((method) => method === value);
}

export function processingMethodFromRule(rule: CoffeeCalculationRule): CoffeeProcessingMethod {
  return rule === "Washed" ? "Washed" : "Unwashed";
}

export function calculationRuleForMethod(method: CoffeeProcessingMethod, selectedRule: CoffeeCalculationRule): CoffeeCalculationRule {
  if (method === "Washed") return "Washed";
  if (method === "Unwashed") return "Unwashed / UG";
  return selectedRule;
}
