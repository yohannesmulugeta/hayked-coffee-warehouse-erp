import assert from "node:assert/strict";
import test from "node:test";
import { validateStorageBands, storagePriceUnit } from "../app/price-version-rules.ts";

const band = (start, end, rate = 0, certified = false) => ({ category: "PROCESSED_EXPORT", age_start_days: start, age_end_days: end, daily_rate_per_unit: rate, certified, source_clause: "17", source_pdf_page: 10 });

test("price changes can include free days, changed periods and certified overrides", () => {
  assert.equal(validateStorageBands([band(1, 10), band(11, 50, 3), band(51, null, 5), band(51, null, 6, true)]), null);
  assert.equal(validateStorageBands([band(1, null, 0)]), null);
});

test("incomplete and overlapping bands cannot produce a draft", () => {
  for (const bands of [[band(2, null)], [band(1, 5)], [band(1, 10), band(10, null)], [band(1, 10), band(12, null)], [band(1, null), band(1, 2)], [band(1, null), band(5, 10, 1, true), band(10, null, 2, true)], [band(1, null, -1)], [band(1.5, null)], [band(1, null, NaN)]]) {
    assert.ok(validateStorageBands(bands));
  }
});

test("certified overrides require a standard fallback and each category is checked independently", () => {
  assert.ok(validateStorageBands([band(1, null, 3, true)]));
  assert.ok(validateStorageBands([band(1, null), { ...band(2, null), category: "EMPTY_BAGS" }]));
  assert.equal(validateStorageBands([band(1, null), { ...band(1, null), category: "EMPTY_BAGS" }]), null);
  assert.match(storagePriceUnit("EMPTY_BAGS"), /50 empty bags/);
  assert.match(storagePriceUnit("PROCESSED_EXPORT"), /equivalent coffee bag/);
});
