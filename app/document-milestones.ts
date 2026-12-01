import type { OperationKind, RecordFields } from "@/lib/operation-records";

export function canPrintDocument(kind: OperationKind, status: string, source: RecordFields, tag = false, stage?: string) {
  if (["QUANTITY_CHECK", "APPROVAL", "CREDIT_OVERRIDE"].includes(kind)) return false;
  if (kind === "ECX_TRANSFER") return ["IN_TRANSIT", "RECEIVED"].includes(status) && source.gate_exit_status === "VERIFIED";
  if (kind === "WAREHOUSE_RECEIPT" || kind === "DISPATCH_ORDER") return status === "POSTED";
  if (kind === "INVOICE") return ["DRAFT", "ISSUED", "PAID", "PARTIALLY_PAID"].includes(status);
  if (kind === "PAYMENT") return true;
  if (stage === "completion") return status === "POSTED";
  return tag || Boolean(source.request_approved_at) || ["LEGACY_POSTED", "APPROVED", "POSTED", "COMPLETED", "PAID", "ISSUED", "PARTIALLY_PAID"].includes(status)
    || (kind === "PROCESSING_ORDER" && Boolean(source.started_at));
}
