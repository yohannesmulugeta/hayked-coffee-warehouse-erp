import assert from "node:assert/strict";
import test from "node:test";
import { calculationRuleForMethod, isCoffeeProcessingMethod, processingMethodFromRule } from "../app/coffee-processing-methods.ts";

test("existing washed and unwashed methods always select their original calculation rule", () => {
  assert.equal(calculationRuleForMethod("Washed", "Unwashed / UG"), "Washed");
  assert.equal(calculationRuleForMethod("Unwashed", "Washed"), "Unwashed / UG");
  assert.equal(processingMethodFromRule("Unwashed / UG"), "Unwashed");
});

test("new methods retain the calculation rule chosen for the delivery", () => {
  for (const method of ["Semi-washed", "Anaerobic", "Fermented"]) {
    assert.equal(isCoffeeProcessingMethod(method), true);
    assert.equal(calculationRuleForMethod(method, "Washed"), "Washed");
    assert.equal(calculationRuleForMethod(method, "Unwashed / UG"), "Unwashed / UG");
  }
  assert.equal(isCoffeeProcessingMethod("unrecognized"), false);
});
