import { createSupabaseClient } from "./supabase/client";
import type { WarehouseReceipt } from "@/app/grn-workflow";

export type OperationKind = "WAREHOUSE_RECEIPT" | "PROCESSING_REQUEST" | "PROCESSING_ORDER" | "DISPATCH_ORDER" | "ECX_TRANSFER"
  | "QUANTITY_CHECK" | "APPROVAL" | "LOT" | "LABOUR" | "SERVICE" | "INVOICE" | "PAYMENT"
  | "INVOICE_ADJUSTMENT" | "OWNERSHIP_TRANSFER" | "CREDIT_OVERRIDE" | "TRANSFORM_JOB" | "STORAGE_RENT";
export type RecordValue = string | number | boolean | null | RecordValue[] | { [key: string]: RecordValue };
export type RecordFields = { [key: string]: RecordValue };
export type OperationContext = {
  kind: OperationKind;
  recordKind: OperationKind;
  id: string;
  sourceId: string;
  title: string;
  source: RecordFields;
  related: RecordFields;
  references: Record<string, string>;
  documents: { id: string; file_name: string; document_type: string; object_path: string; version: number; created_at: string }[];
  history: { id: string; action: string; actor_id: string; note: string | null; occurred_at: string; snapshot: RecordFields }[];
  canReview: boolean;
  canCorrect: boolean;
  policyKind: string;
  reviewerRoles: string[] | null;
  version: string;
};

export function operationUrl(kind: OperationKind, id: string, tag = false) {
  return `/records/${encodeURIComponent(kind)}/${encodeURIComponent(id)}${tag ? "?tag=1" : ""}`;
}

export async function loadOperationRecord(kind: OperationKind, id: string) {
  const { data, error } = await createSupabaseClient().rpc("operation_record_context", { p_kind: kind, p_id: id });
  if (error) throw new Error(error.message);
  if (!data?.source || !data?.version) throw new Error("The full source record is unavailable. Reload before making a decision.");
  return data as OperationContext;
}

export async function reviewOperation(context: OperationContext, decision: "APPROVED" | "RETURNED" | "REJECTED", note: string) {
  const { data, error } = await createSupabaseClient().rpc("review_operation", {
    p_kind: context.kind, p_id: context.id, p_decision: decision, p_note: note.trim(), p_version: context.version,
  });
  if (error) throw new Error(error.message);
  return data;
}

export async function saveReceiptWorkflow(receipt: WarehouseReceipt) {
  const { data, error } = await createSupabaseClient().rpc("save_receipt_workflow", {
    p_receipt: { ...receipt, receivedAt: new Date(receipt.receivedAt).toISOString() },
  });
  if (error) throw new Error(error.message);
  return data as { id: string; receipt_number: string; status: "DRAFT" };
}

export async function submitReceiptWorkflow(receiptId: string) {
  const { error } = await createSupabaseClient().rpc("submit_receipt_for_review", { p_receipt_id: receiptId });
  if (error) throw new Error(error.message);
}

export function netCoffeeWeight(gross: number, vehicleTare: number, emptyBags: number) {
  if (![gross, vehicleTare, emptyBags].every(Number.isFinite) || gross <= 0 || vehicleTare < 0 || emptyBags < 0) {
    return null;
  }
  const net = Math.round((gross - vehicleTare - emptyBags) * 1000) / 1000;
  return net > 0 ? net : null;
}
