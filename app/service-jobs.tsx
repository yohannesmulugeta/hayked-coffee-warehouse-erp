"use client";

import Link from "next/link";
import { useEffect, useState, type FormEvent } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";
import { operationUrl } from "@/lib/operation-records";

type Job = { id: string; job_number: string; client_id: string; description: string; status: string; requested_quantity: number; actual_quantity: number | null; unit_label: string; requested_on: string; request_approved_by: string | null; manual_service_id: string | null; billing_disposition: string; review_note: string | null };
type ProcessingReference = { id: string; order_number: string; client_id: string };
type Catalogue = { code: string; name: string; section: string };
type Client = { id: string; legal_name: string };
type Rate = { id: string; description: string; unit_label: string; unit_price: number };
const today = () => new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Addis_Ababa" });

export function ServiceJobs({ finance = false }: { finance?: boolean }) {
  const [jobs, setJobs] = useState<Job[]>([]);
  const [catalogue, setCatalogue] = useState<Catalogue[]>([]);
  const [clients, setClients] = useState<Client[]>([]);
  const [orders, setOrders] = useState<ProcessingReference[]>([]);
  const [rates, setRates] = useState<Rate[]>([]);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [selected, setSelected] = useState("");
  const [editing, setEditing] = useState<string | null>(null);
  async function load() {
    const db = createSupabaseClient();
    const results = await Promise.all([db.from("service_jobs").select("*").order("created_at", { ascending: false }),
      db.from("service_catalogue").select("code,name,section").eq("active", true).order("code"),
      db.from("clients").select("id,legal_name").eq("active", true).order("legal_name"),
      db.from("service_rate_catalog").select("id,description,unit_label,unit_price").eq("active", true), db.from("processing_orders").select("id,order_number,client_id").order("created_at", { ascending: false })]);
    const failed = results.find(r => r.error);
    if (failed) throw new Error(failed.error!.message);
    setJobs(results[0].data as Job[]); setCatalogue(results[1].data as Catalogue[]);
    setClients(results[2].data as Client[]); setRates(results[3].data as Rate[]); setOrders(results[4].data as ProcessingReference[]); setError("");
  }
  // Fetches update state only after the database responds.
  // eslint-disable-next-line react-hooks/set-state-in-effect
  useEffect(() => { void load().catch(e => setError(e.message)).finally(() => setLoading(false)); }, []);
  const job = jobs.find(j => j.id === selected);
  async function run(action: () => Promise<void>) {
    setBusy(true); setError("");
    try { await action(); await load(); } catch (e) { setError(e instanceof Error ? e.message : "The service could not be saved."); }
    finally { setBusy(false); }
  }
  function request(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const form = event.currentTarget; const f = new FormData(form);
    void run(async () => {
      const { error } = await createSupabaseClient().rpc("save_service_job", { p_id: editing, p_details: {
        clientId: f.get("client"), catalogueCode: f.get("service"), description: f.get("description"),
        quantity: Number(f.get("quantity")), unit: f.get("unit"), date: f.get("date"), processingOrderId: f.get("order") || null,
      } });
      if (error) throw error; form.reset(); setEditing(null);
    });
  }
  function complete(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const f = new FormData(event.currentTarget);
    void run(async () => {
      const { error } = await createSupabaseClient().rpc("complete_service_job", { p_id: selected, p_quantity: Number(f.get("quantity")), p_date: f.get("date"), p_evidence: f.get("evidence") });
      if (error) throw error;
    });
  }
  function bill(event: FormEvent<HTMLFormElement>) {
    event.preventDefault(); const f = new FormData(event.currentTarget);
    void run(async () => {
      const { error } = await createSupabaseClient().rpc("set_service_billing", { p_id: selected, p_disposition: f.get("disposition"), p_rate_id: f.get("rate") || null, p_reason: f.get("reason") });
      if (error) throw error;
    });
  }
  if (loading) return <p role="status">Loading registered services…</p>;
  return <section className="service-jobs-workspace">
    <h2>{finance ? "Completed services awaiting billing" : "Service requests and completion"}</h2>
    <p>Request → independent approval → record actual work → independent completion approval → Finance bills from the same record.</p>
    {error && <p role="alert">{error}</p>}
    {!finance && <form key={editing ?? "new"} className="control-form" onSubmit={request}>
      <h3>{editing ? "Correct returned service request" : "Request a registered service"}</h3>
      <div className="control-fields">
        <label>Client<select name="client" required defaultValue={editing ? job?.client_id : ""}><option value="">Select client</option>{clients.map(c => <option key={c.id} value={c.id}>{c.legal_name}</option>)}</select></label>
        <label>Registered service<select name="service" required><option value="">Select service</option>{catalogue.map(c => <option key={c.code} value={c.code}>{c.code} · {c.name}</option>)}</select></label>
        <label>Request date<input name="date" type="date" required defaultValue={today()} /></label>
        <label>Quantity<input name="quantity" type="number" min="0.001" step="0.001" required defaultValue={editing ? job?.requested_quantity : undefined} /></label>
        <label>Unit<input name="unit" required placeholder="Use the agreement billing unit" defaultValue={editing ? job?.unit_label : undefined} /></label>
        <label>Related processing order<select name="order"><option value="">Not linked</option>{orders.map(o => <option key={o.id} value={o.id}>{o.order_number} · {clients.find(c => c.id === o.client_id)?.legal_name}</option>)}</select></label>
        <label>Work instruction<textarea name="description" required minLength={3} defaultValue={editing ? job?.description : undefined} /></label>
      </div><button className="primary-button" disabled={busy}>Submit request for approval</button>
    </form>}
    <section className="record-panel"><h3>Tracked services</h3>
      {!jobs.length && <p>No service requests recorded.</p>}
      {jobs.filter(j => !finance || j.status === "COMPLETED").map(j => <article key={j.id} className="operation-file">
        <Link href={operationUrl("SERVICE", j.id)}>{j.job_number}</Link>
        <span>{clients.find(c => c.id === j.client_id)?.legal_name} · {j.description} · {j.status.replaceAll("_", " ")}</span>
        <button className="secondary-button" type="button" onClick={() => { setSelected(j.id); setEditing(null); }}>Open actions</button>
      </article>)}
    </section>
    {job && <section className="record-panel"><h3>{job.job_number}</h3><p>{job.review_note}</p>
      <Link href={operationUrl("SERVICE", job.id)}>Complete record / Print / Save as PDF</Link>
      {!finance && job.status === "RETURNED" && !job.request_approved_by && <button type="button" className="secondary-button" onClick={() => setEditing(job.id)}>Correct request</button>}
      {!finance && ["APPROVED", "RETURNED"].includes(job.status) && job.request_approved_by && <form className="control-form" onSubmit={complete}>
        <h3>Record completed work</h3><div className="control-fields">
          <label>Actual quantity<input name="quantity" type="number" min="0.001" step="0.001" required /></label>
          <label>Completion date<input name="date" type="date" min={job.requested_on} max={today()} defaultValue={today()} required /></label>
          <label>Work evidence reference<input name="evidence" minLength={3} required /></label>
        </div><button className="primary-button" disabled={busy}>Submit completion for approval</button>
      </form>}
      {finance && job.status === "COMPLETED" && !job.manual_service_id && <form className="control-form" onSubmit={bill}>
        <h3>Bill approved actual work</h3><p>{job.actual_quantity} {job.unit_label}. No charge is created without the verified agreement rate.</p>
        <div className="control-fields"><label>Billing treatment<select name="disposition"><option value="SEPARATE">Billed separately</option><option value="INCLUDED">Included in another fee</option></select></label>
          <label>Verified agreement rate<select name="rate"><option value="">Select rate for separate billing</option>{rates.filter(r => r.unit_label.toLowerCase() === job.unit_label.toLowerCase()).map(r => <option key={r.id} value={r.id}>{r.description} · ETB {r.unit_price} / {r.unit_label}</option>)}</select></label>
          <label>Agreement / inclusion reference<textarea name="reason" minLength={5} required /></label></div>
        <button className="primary-button" disabled={busy}>Save billing treatment</button>
      </form>}
      {job.manual_service_id && <p>Approved charge is available in Unbilled Services. Invoice it from that record.</p>}
    </section>}
  </section>;
}
