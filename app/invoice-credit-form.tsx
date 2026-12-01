"use client";
import { useState, type FormEvent } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";

export function InvoiceCreditForm({ invoiceId, outstanding, onChanged }: { invoiceId: string; outstanding: number; onChanged: () => void | Promise<void> }) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const f = new FormData(event.currentTarget); setBusy(true);
    try {
      const { error } = await createSupabaseClient().rpc("request_invoice_credit", { p_invoice_id: invoiceId, p_amount: Number(f.get("amount")), p_reason: f.get("reason"), p_evidence: f.get("evidence") });
      if (error) throw error;
      setMessage("Credit submitted for independent Finance approval. The issued invoice remains unchanged."); setOpen(false); await onChanged();
    } catch (e) { setMessage(e instanceof Error ? e.message : "The credit request could not be saved."); }
    finally { setBusy(false); }
  }
  return <section className="no-print">{outstanding > 0 && <button type="button" className="secondary-button" onClick={() => setOpen(!open)}>Request invoice credit</button>}
    {open && <form className="control-form" onSubmit={submit}><p>Enter the agreed total credit, including any tax adjustment. Approval creates a separate credit note.</p>
      <label>Credit total (ETB)<input name="amount" type="number" min="0.01" step="0.01" max={outstanding} required /></label>
      <label>Reason<textarea name="reason" minLength={5} required /></label><label>Supporting document reference<input name="evidence" minLength={3} required /></label>
      <button className="primary-button" disabled={busy}>Submit credit for approval</button></form>}
    {message && <p role="status">{message}</p>}
  </section>;
}
