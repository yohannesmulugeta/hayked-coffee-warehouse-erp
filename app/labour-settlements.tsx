"use client";

import Link from "next/link";
import { useEffect, useState, type FormEvent } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";
import { operationUrl } from "@/lib/operation-records";

type Labour = { id: string; labour_number: string; activity: string; internal_cost_etb: number; charge_addition_etb: number; client_charge_etb: number; approval_status: string };
type Settlement = { id: string; labour_id: string; amount_etb: number; payee: string; payment_reference: string; paid_on: string };

export function LabourSettlements() {
  const [records, setRecords] = useState<Labour[]>([]);
  const [payments, setPayments] = useState<Settlement[]>([]);
  const [selected, setSelected] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [loading, setLoading] = useState(true);
  async function load() {
    const db = createSupabaseClient();
    const [work, paid] = await Promise.all([db.from("labour_records").select("id,labour_number,activity,internal_cost_etb,charge_addition_etb,client_charge_etb,approval_status").order("created_at", { ascending: false }),
      db.from("labour_payments").select("id,labour_id,amount_etb,payee,payment_reference,paid_on").order("created_at", { ascending: false })]);
    if (work.error || paid.error) throw new Error(work.error?.message ?? paid.error?.message);
    setRecords(work.data as Labour[]); setPayments(paid.data as Settlement[]);
  }
  // Fetches update state only after the database responds.
  // eslint-disable-next-line react-hooks/set-state-in-effect
  useEffect(() => { void load().catch(e => setError(e.message)).finally(() => setLoading(false)); }, []);
  const record = records.find(r => r.id === selected);
  const settled = payments.filter(p => p.labour_id === selected);
  const remaining = record ? Number(record.internal_cost_etb) - settled.reduce((sum, p) => sum + Number(p.amount_etb), 0) : 0;
  async function pay(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const form = event.currentTarget; const f = new FormData(form);
    setBusy(true); setError("");
    try {
      const { error } = await createSupabaseClient().rpc("record_labour_payment", { p_labour_id: selected, p_amount: Number(f.get("amount")), p_payee: f.get("payee"), p_reference: f.get("reference"), p_paid_on: f.get("date") });
      if (error) throw error;
      form.reset(); await load();
    } catch (e) { setError(e instanceof Error ? e.message : "Worker payment could not be saved."); }
    finally { setBusy(false); }
  }
  if (loading) return <p role="status">Loading labor costs and worker payments…</p>;
  return <section className="record-panel"><h2>Worker payments</h2>
    <p>These payments settle Hayked worker cost. The client invoice uses the separately approved service charge.</p>
    {error && <p role="alert">{error}</p>}
    <label>Labor activity<select value={selected} onChange={e => setSelected(e.target.value)}><option value="">Select activity</option>{records.map(r => <option key={r.id} value={r.id}>{r.labour_number} · {r.activity} · {r.approval_status}</option>)}</select></label>
    {record && <><Link href={operationUrl("LABOUR", record.id)}>Open internal labor voucher</Link>
      <dl className="operation-fields"><div><dt>Worker cost</dt><dd>ETB {record.internal_cost_etb}</dd></div><div><dt>Client fee addition</dt><dd>ETB {record.charge_addition_etb}</dd></div><div><dt>Approved client charge</dt><dd>ETB {record.client_charge_etb}</dd></div><div><dt>Worker cost unpaid</dt><dd>ETB {remaining.toFixed(2)}</dd></div></dl>
      {["APPROVED", "LEGACY_POSTED"].includes(record.approval_status) && remaining > 0 && <form className="control-form" onSubmit={pay}>
        <div className="control-fields"><label>Amount paid (ETB)<input name="amount" type="number" step="0.01" min="0.01" max={remaining} required /></label>
          <label>Paid to<input name="payee" minLength={2} required /></label><label>Payment date<input name="date" type="date" required /></label>
          <label>Payment / voucher reference<input name="reference" minLength={3} required /></label></div>
        <button className="primary-button" disabled={busy}>Record worker payment</button>
      </form>}
      <h3>Payment history</h3>{!settled.length && <p>No worker payments recorded.</p>}{settled.map(p => <p key={p.id}>{p.paid_on} · {p.payee} · ETB {p.amount_etb} · {p.payment_reference}</p>)}
    </>}
  </section>;
}
