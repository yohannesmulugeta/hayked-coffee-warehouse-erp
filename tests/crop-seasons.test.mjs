import assert from "node:assert/strict";
import test from "node:test";
import { currentCropSeasonStart, cropSeasonLabel } from "../app/crop-seasons.ts";

test("the selected season follows Ethiopian New Year in warehouse time", () => {
  assert.equal(currentCropSeasonStart(new Date("2026-09-10T20:59:59Z")), 2025);
  assert.equal(currentCropSeasonStart(new Date("2026-09-10T21:00:00Z")), 2026);
  assert.equal(currentCropSeasonStart(new Date("2027-09-11T20:59:59Z")), 2026);
  assert.equal(currentCropSeasonStart(new Date("2027-09-11T21:00:00Z")), 2027);
  assert.equal(cropSeasonLabel(currentCropSeasonStart(new Date("2027-01-04T12:00:00Z"))), "2026–2027");
});
