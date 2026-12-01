import assert from "node:assert/strict";
import test from "node:test";
import { canPrintDocument } from "../app/document-milestones.ts";

test("receiving and dispatch documents print only after posting", () => {
  for (const kind of ["WAREHOUSE_RECEIPT", "DISPATCH_ORDER"]) {
    assert.equal(canPrintDocument(kind, "APPROVED", {}), false);
    assert.equal(canPrintDocument(kind, "POSTED", {}), true);
  }
});
test("internal decisions do not become printable documents", () => {
  for (const kind of ["QUANTITY_CHECK", "APPROVAL", "CREDIT_OVERRIDE"]) assert.equal(canPrintDocument(kind, "APPROVED", {}), false);
  assert.equal(canPrintDocument("PROCESSING_REQUEST", "SUBMITTED", {}), false);
  assert.equal(canPrintDocument("PROCESSING_REQUEST", "APPROVED", {}), true);
  assert.equal(canPrintDocument("PROCESSING_ORDER", "IN_PROGRESS", {started_at:"2026-11-21"}, false, "completion"), false);
  assert.equal(canPrintDocument("PROCESSING_ORDER", "POSTED", {}, false, "completion"), true);
});
test("draft invoices can be printed with their saved draft status", () => {
  assert.equal(canPrintDocument("INVOICE", "DRAFT", {}), true);
  assert.equal(canPrintDocument("PAYMENT", "RECORDED", {}), true);
});
