"use client";
import { useState, type FormEvent } from "react";
import Link from "next/link";
import type { EcxTransferRow } from "@/lib/erp-data";
import { createSupabaseClient } from "@/lib/supabase/client";
import { operationUrl } from "@/lib/operation-records";

export function EcxExitForm({ transfer, onChanged }: { transfer: EcxTransferRow; onChanged: () => Promise<void> }) {
  const [gross, setGross] = useState(0), [tare, setTare] = useState(0), [bagTare, setBagTare] = useState(0);
  const [busy, setBusy] = useState(false), [message, setMessage] = useState("");
  const net = Math.round((gross - tare - bagTare) * 1000) / 1000;
  const valid = gross > 0 && tare >= 0 && bagTare >= 0 && net > 0 && Math.abs(net - Number(transfer.sent_kg)) <= 0.01;
  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); if (busy || !valid) return;
    const form = new FormData(event.currentTarget); setBusy(true); setMessage("");
    let saved = false;
    try {
      const { error } = await createSupabaseClient().rpc("verify_ecx_exit", { p_transfer_id: transfer.id, p_gross_kg: gross, p_vehicle_tare_kg: tare, p_empty_bag_kg: bagTare, p_bags: Number(form.get("bags")), p_evidence: String(form.get("evidence")) });
      if (error) throw new Error(error.message);
      saved = true; await onChanged(); setMessage("ECX exit verified. The delivery note and gate-exit permit are ready.");
    } catch (e) { setMessage(`${saved ? "Exit saved; refresh failed: " : ""}${e instanceof Error ? e.message : "Exit could not be verified."}`); }
    finally { setBusy(false); }
  }
  return <section className="ecx-exit-form"><h2>ECX gate exit</h2>
    {message && <p role="status">{message}</p>}
    {transfer.gate_exit_status === "VERIFIED" ? <div className="operation-actions"><Link className="secondary-button" href={operationUrl("ECX_TRANSFER", transfer.id)}>Print delivery / weight note</Link><Link className="primary-button" href={`${operationUrl("ECX_TRANSFER", transfer.id)}?document=exit`}>Print final exit permit</Link></div>
      : transfer.gate_exit_status === "PENDING" && transfer.status === "IN_TRANSIT" ? <form onSubmit={submit}><p>A manager other than the departure recorder must check the vehicle and approve these measurements.</p><div className="form-grid compact">
        <label>Loaded gross weight (kg)<input type="number" step="0.001" min="0.001" required value={gross || ""} onChange={e => setGross(Number(e.target.value))} /></label>
        <label>Empty vehicle weight (kg)<input type="number" step="0.001" min="0" required value={tare} onChange={e => setTare(Number(e.target.value))} /></label>
        <label>Empty bags weight (kg)<input type="number" step="0.001" min="0" required value={bagTare} onChange={e => setBagTare(Number(e.target.value))} /></label>
        <label>Counted bags<input name="bags" type="number" min="1" step="1" required defaultValue={transfer.sent_bags ?? ""} /></label>
        <label>Exit evidence reference<input name="evidence" required minLength={3} /></label>
      </div><p>Net weight: {net.toLocaleString()} kg. Posted departure: {Number(transfer.sent_kg).toLocaleString()} kg / {transfer.sent_bags} bags.</p><button type="submit" className="primary-button" disabled={busy || !valid}>{busy ? "Verifying..." : "Verify exit and issue papers"}</button></form>
      : <p>This historical transfer has no verified gate-exit measurements.</p>}
  </section>;
}
