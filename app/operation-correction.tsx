"use client";
import { useState, type FormEvent } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";
import type { OperationContext, RecordFields } from "@/lib/operation-records";

export function OperationCorrection({ context, onSaved }: { context: OperationContext; onSaved: () => Promise<void> }) {
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const source = context.source;
  const kind = context.recordKind;
  const checks = context.related.quantity_check_history as RecordFields[] | undefined;
  const intake = checks?.filter(check => check.stage === "PROCESSING_INTAKE").at(-1);
  const reviseIntake = kind === "PROCESSING_ORDER" && source.status === "QUEUED" && intake?.status === "REJECTED"
    && (intake.expected_kg !== intake.measured_kg || intake.expected_bags !== intake.measured_bags);
  const eligible = context.canCorrect && (reviseIntake || (["PROCESSING_REQUEST", "DISPATCH_ORDER"].includes(kind) && source.status === "DRAFT")
    || (kind === "LABOUR" && source.approval_status === "RETURNED") || (kind === "OWNERSHIP_TRANSFER" && source.status === "RETURNED"));
  const lines = (kind === "PROCESSING_REQUEST" ? context.related.requested_inputs : kind === "PROCESSING_ORDER" ? context.related.inputs : context.related.dispatch_lines) as RecordFields[] | undefined;
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const f = new FormData(event.currentTarget); setBusy(true); setMessage("");
    try {
      const { error } = await createSupabaseClient().rpc("correct_operation_draft", { p_kind: kind, p_id: context.sourceId, p_fields: {
        reason: f.get("reason"), notes: f.get("notes"), activity: f.get("activity"), quantity: Number(f.get("quantity")), cost: Number(f.get("cost")), evidence: f.get("evidence"),
        ...(kind === "PROCESSING_REQUEST" ? { product: f.get("product"), expectedKg: Number(f.get("expectedKg")), expectedCoffeeType: f.get("expectedCoffeeType"), expectedGrade: f.get("expectedGrade") } : {}),
        lines: lines?.map(line => ({ id: line.id, bags: Number(f.get(`${line.id}-bags`)), kg: Number(f.get(`${line.id}-kg`)) })),
      } });
      if (error) throw error;
      setMessage("Correction saved. The previous version remains in history."); await onSaved();
    } catch (e) { setMessage(e instanceof Error ? e.message : "Correction could not be saved."); }
    finally { setBusy(false); }
  }
  async function submit() {
    setBusy(true);
    try {
      const { error } = await createSupabaseClient().rpc(kind === "PROCESSING_REQUEST" ? "submit_processing_request" : "submit_dispatch", kind === "PROCESSING_REQUEST" ? { request_id: context.sourceId } : { p_dispatch_id: context.sourceId });
      if (error) throw error;
      await onSaved();
    } catch (e) { setMessage(e instanceof Error ? e.message : "Submission failed."); }
    finally { setBusy(false); }
  }
  if (!eligible) return null;
  return <section className="record-panel no-print"><h2>Edit draft / returned record</h2><p>{String(source.review_note ?? source.correction_reason ?? "Review the details before submitting.")}</p>
    <form className="control-form" onSubmit={save}><div className="control-fields">
      {lines?.map(line => <fieldset key={String(line.id)}><legend>{context.references[String(line.lot_id)] ?? "Source batch"}</legend>
        <label>Bags<input name={`${line.id}-bags`} type="number" min="1" required defaultValue={Number(line.requested_bags ?? line.input_bags ?? line.bag_count)} /></label>
        <label>Coffee weight (kg)<input name={`${line.id}-kg`} type="number" min="0.001" step="0.001" required defaultValue={Number(line.requested_kg ?? line.input_kg ?? line.quantity_kg)} /></label>
      </fieldset>)}
      {kind === "PROCESSING_REQUEST" && <><label>Product<input name="product" required defaultValue={String(source.product ?? "Export coffee")} /></label><label>Expected production (kg)<input name="expectedKg" type="number" min="0.001" step="0.001" required defaultValue={source.expected_kg == null ? "" : Number(source.expected_kg)} /></label><label>Expected coffee type<input name="expectedCoffeeType" required defaultValue={String(source.expected_coffee_type ?? "")} /></label><label>Expected grade<input name="expectedGrade" required defaultValue={String(source.expected_grade ?? "")} /></label></>}
      {kind === "LABOUR" && <><label>Activity<input name="activity" required minLength={2} defaultValue={String(source.activity)} /></label>
        <label>Quantity<input name="quantity" type="number" min="0.001" step="0.001" required defaultValue={Number(source.quantity)} /></label>
        <label>Worker cost (ETB)<input name="cost" type="number" min="0" step="0.01" required defaultValue={Number(source.internal_cost_etb)} /></label></>}
      {kind === "OWNERSHIP_TRANSFER" && <label>Signed instruction reference<input name="evidence" required minLength={3} defaultValue={String(source.signed_instruction_path)} /></label>}
      <label>Notes<textarea name="notes" defaultValue={String(source.notes ?? source.note ?? "")} /></label>
      <label>Correction reason<textarea name="reason" required minLength={5} /></label>
    </div><button className="primary-button" disabled={busy}>Save correction</button></form>
    {["PROCESSING_REQUEST", "DISPATCH_ORDER"].includes(kind) && <button className="secondary-button" type="button" disabled={busy} onClick={() => void submit()}>Submit saved draft for approval</button>}
    {message && <p role="status">{message}</p>}
  </section>;
}
