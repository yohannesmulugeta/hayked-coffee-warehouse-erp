"use client";

import { Check, Download, FileText, FlaskConical, Plus, Printer, RefreshCw, Send } from "lucide-react";
import { type FormEvent, useEffect, useState } from "react";
import { supabaseConfigured } from "@/lib/supabase/client";
import { laboratoryDatabaseEnabled } from "@/lib/laboratory-config";
import { coffeeCategories, laboratoryGrades, validLaboratoryGrade } from "@/lib/laboratory-fields";
import { EvidenceUploader } from "./workflow-ui";
import {
  createLabSample, downloadLabReport, labResultsFromSample, loadLaboratoryData, openLabReportForPrint,
  saveLabSample, sendLabReport, transitionLabSample,
  type LabResults,
} from "@/lib/laboratory";

type LabData = Awaited<ReturnType<typeof loadLaboratoryData>>;
type LabServiceType = "COMPANY" | "WAREHOUSE_CLIENT" | "EXTERNAL";
const canRecord = (role: string) => ["system_admin", "warehouse_manager", "processing_supervisor", "quality_manager"].includes(role);
const canApprove = (role: string) => ["system_admin", "warehouse_manager", "quality_manager"].includes(role);
const laboratoryConnected = supabaseConfigured && laboratoryDatabaseEnabled;
const emailEnabled = process.env.NEXT_PUBLIC_LAB_EMAIL_ENABLED === "true";
const localDateTime = () => new Date(Date.now() - new Date().getTimezoneOffset() * 60_000).toISOString().slice(0, 16);
const emptyResults: LabResults = {
  moisturePercent: "", screen14Percent: "", shapeMake: "", greenOdour: "", greenColour: "",
  greenQuality: "", greenComment: "",
  cupCleanliness: "", acidity: "", body: "", flavour: "", cupOverall: "", cupComment: "",
  greenValue: "", cupValue: "", totalValue: "", proposedGrade: "", recommendation: "",
};

function LaboratoryPreview() {
  return <section className="lab-card lab-preview" aria-label="Laboratory preview">
    <div className="prototype-note" role="status"><FlaskConical size={18} /><span><strong>Laboratory preview only</strong>Sample records are not enabled in this environment. This screen is read only until the laboratory migrations are installed and enabled.</span></div>
    <div className="lab-section-head"><h2>How it works</h2><p>Register a sample, record green and cup findings, submit it for independent review, then open the approved PDF.</p></div>
    <div className="lab-steps"><span>1. Register</span><span>2. Evaluate</span><span>3. Approve and print</span></div>
  </section>;
}

export function LaboratoryOperations({ role, userId, focusId, onNavigate }: { role: string; userId: string; focusId?: string; onNavigate: (intent: { view: string; focusId?: string }) => void }) {
  const [data, setData] = useState<LabData | null>(null);
  const [selectedId, setSelectedId] = useState("");
  const [results, setResults] = useState<LabResults>(emptyResults);
  const [clientId, setClientId] = useState("");
  const [serviceType, setServiceType] = useState<LabServiceType>("COMPANY");
  const [internalEntity, setInternalEntity] = useState("");
  const [sampleReason, setSampleReason] = useState("");
  const [takenBy, setTakenBy] = useState("");
  const [takenAt, setTakenAt] = useState(localDateTime);
  const [collectionNote, setCollectionNote] = useState("");
  const [serviceFilter, setServiceFilter] = useState<"ALL" | LabServiceType>("ALL");
  const [lotId, setLotId] = useState("");
  const [receivedOn, setReceivedOn] = useState(() => localDateTime().slice(0, 10));
  const [origin, setOrigin] = useState("");
  const [process, setProcess] = useState("");
  const [message, setMessage] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [loading, setLoading] = useState(true);
  const selected = data?.samples.find((item) => item.id === selectedId);
  const client = data?.clients.find((item) => item.id === selected?.client_id);
  const reports = data?.reports.filter((item) => item.sample_id === selectedId) ?? [];
  const currentReport = reports.find((item) => item.version === selected?.report_version);
  const delivery = data?.deliveries.find((item) => item.report_id === currentReport?.id);
  const grades = laboratoryGrades(selected?.process ?? "");
  const gradeValid = selected ? validLaboratoryGrade(selected.process, results.proposedGrade) : false;
  const dirty = selected?.status === "DRAFT" && JSON.stringify(results) !== JSON.stringify(labResultsFromSample(selected));

  useEffect(() => {
    if (!dirty) return;
    const beforeUnload = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = ""; };
    const beforeNavigate = (event: Event) => { if (!window.confirm("Discard unsaved laboratory changes?")) event.preventDefault(); };
    window.addEventListener("beforeunload", beforeUnload);
    window.addEventListener("hayked:navigate", beforeNavigate);
    return () => { window.removeEventListener("beforeunload", beforeUnload); window.removeEventListener("hayked:navigate", beforeNavigate); };
  }, [dirty]);

  async function reload(focusId?: string) {
    setLoading(true);
    try {
      const next = await loadLaboratoryData();
      setData(next);
      setSelectedId(focusId || selectedId || next.samples[0]?.id || "");
      setError("");
    } catch (cause) { setError(cause instanceof Error ? cause.message : "Laboratory records could not be loaded."); }
    finally { setLoading(false); }
  }

  useEffect(() => {
    if (!laboratoryConnected) { setLoading(false); return; }
    let active = true;
    void loadLaboratoryData().then((next) => {
      if (!active) return;
      setData(next); setSelectedId(next.samples.find((item) => item.id === focusId)?.id ?? next.samples[0]?.id ?? ""); setLoading(false);
    }).catch((cause: unknown) => {
      if (!active) return;
      setError(cause instanceof Error ? cause.message : "Laboratory records could not be loaded."); setLoading(false);
    });
    return () => { active = false; };
  }, [focusId]);
  useEffect(() => { setResults(selected ? labResultsFromSample(selected) : emptyResults); }, [selected]);

  async function run(action: () => Promise<unknown>, success: string, focusId?: string) {
    setBusy(true); setMessage(""); setError("");
    try { await action(); await reload(focusId); setMessage(success); }
    catch (cause) { setError(cause instanceof Error ? cause.message : "The laboratory action failed."); }
    finally { setBusy(false); }
  }

  async function register(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true); setError(""); setMessage("");
    try {
      const id = await createLabSample({ serviceType, internalEntity, clientId, lotId, receivedOn,
        origin: origin.trim(), process, sampleReason, takenBy: takenBy.trim(), takenAt,
        collectionNote: collectionNote.trim() });
      await reload(id);
      setServiceFilter("ALL");
      setOrigin(""); setProcess(""); setLotId(""); setCollectionNote("");
      setTakenAt(localDateTime()); setReceivedOn(localDateTime().slice(0, 10));
      setMessage(serviceType === "COMPANY" ? "Company sample registered. Record the evaluation below." : "Client request added to the laboratory queue. Record the evaluation below.");
    } catch (cause) { setError(cause instanceof Error ? cause.message : "The sample could not be registered."); }
    finally { setBusy(false); }
  }

  function input<K extends keyof LabResults>(key: K, label: string, options?: { number?: boolean; placeholder?: string }) {
    return <label key={key}>{label}<input type={options?.number ? "number" : "text"} min={options?.number ? "0" : undefined}
      max={options?.number && (key === "moisturePercent" || key === "screen14Percent") ? "100" : undefined}
      step={options?.number ? "0.01" : undefined} inputMode={options?.number ? "decimal" : undefined}
      maxLength={options?.number ? undefined : 180} placeholder={options?.placeholder}
      value={results[key]} disabled={selected?.status !== "DRAFT" || busy}
      onChange={(event) => setResults((current) => ({ ...current, [key]: event.target.value }))} /></label>;
  }
  function notes<K extends keyof LabResults>(key: K, label: string, placeholder: string) {
    return <label className="lab-wide" key={key}>{label}<textarea rows={3} maxLength={2000}
      placeholder={placeholder} value={results[key]} disabled={selected?.status !== "DRAFT" || busy}
      onChange={(event) => setResults((current) => ({ ...current, [key]: event.target.value }))} /></label>;
  }

  return <div className="module-page laboratory-page">
    <header className="lab-heading"><div><span className="demo-label">QUALITY SERVICES</span><h1>Laboratory</h1><p>Record company quality checks, warehouse client samples, and independent external requests.</p></div><FlaskConical size={30} aria-hidden="true" /></header>
    {error && <div className="request-form-error" role="alert">{error}</div>}
    {message && <div className="prototype-note" role="status"><Check size={18} /><span>{message}</span></div>}
    {!laboratoryConnected && <LaboratoryPreview />}
    {loading && <p className="empty-result" role="status">Loading laboratory records...</p>}
    {!loading && laboratoryConnected && canRecord(role) && <section className="lab-card"><div className="lab-section-head"><h2>Register laboratory work</h2><p>Choose the sample source, then record who collected it and why. Registration does not change stock.</p></div>
      <form className="lab-grid" onSubmit={register}>
        <label>Service category<select value={serviceType} onChange={(event) => { setServiceType(event.target.value as LabServiceType); setLotId(""); setSampleReason(""); }}><option value="COMPANY">Company quality control · Hayked or Sibu</option><option value="WAREHOUSE_CLIENT">Warehouse client testing · coffee held here</option><option value="EXTERNAL">Independent external testing · sample from outside</option></select></label>
        {serviceType === "COMPANY" ? <label>Company<select required value={internalEntity} onChange={(event) => { setInternalEntity(event.target.value); setLotId(""); }}><option value="">Select company</option><option value="HAYKED">Hayked</option><option value="SIBU">Sibu</option></select></label>
          : <label>Client<select required value={clientId} onChange={(event) => { setClientId(event.target.value); setLotId(""); }}><option value="">Select client</option>{data?.clients.filter((item) => item.active).map((item) => <option key={item.id} value={item.id}>{item.legal_name}</option>)}</select><small>New clients must first be registered in Clients by a manager or administrator.</small></label>}
        {serviceType === "WAREHOUSE_CLIENT" && <label>Client warehouse lot<select required value={lotId} onChange={(event) => setLotId(event.target.value)} disabled={!clientId}><option value="">Select client-owned lot</option>{data?.lots.filter((item) => item.client_id === clientId && item.ownership_type === "CLIENT").map((item) => <option key={item.id} value={item.id}>{item.lot_number}</option>)}</select></label>}
        {serviceType === "COMPANY" && internalEntity === "HAYKED" && <label>Hayked-owned lot (optional)<select value={lotId} onChange={(event) => setLotId(event.target.value)}><option value="">Independent sample</option>{data?.lots.filter((item) => item.ownership_type === "HAYKED").map((item) => <option key={item.id} value={item.id}>{item.lot_number}</option>)}</select></label>}
        {serviceType === "COMPANY" && internalEntity === "SIBU" && <p className="lab-note">Sibu stock ownership is not recorded separately in this ERP. Register an independent company sample.</p>}
        {serviceType !== "EXTERNAL" && <label>Sample reason<select required value={sampleReason} onChange={(event) => setSampleReason(event.target.value)}><option value="">Choose reason</option><option value="ARRIVAL">Arrival</option><option value="PROCESSING">Processing</option><option value="STORAGE">Storage</option>{serviceType === "WAREHOUSE_CLIENT" && <option value="CLIENT_REQUEST">Client request</option>}<option value="OTHER">Other</option></select></label>}
        <label>Taken by<input required minLength={2} maxLength={120} value={takenBy} onChange={(event) => setTakenBy(event.target.value)} placeholder="Name of sample collector" /></label>
        <label>Taken at<input type="datetime-local" required max={localDateTime()} value={takenAt} onChange={(event) => setTakenAt(event.target.value)} /></label>
        <label>Received on<input type="date" required max={localDateTime().slice(0, 10)} value={receivedOn} onChange={(event) => setReceivedOn(event.target.value)} /></label>
        <label>Origin<input required maxLength={120} minLength={2} placeholder="e.g. Sidama" value={origin} onChange={(event) => setOrigin(event.target.value)} /></label>
        <label>Coffee category<select required value={process} onChange={(event) => setProcess(event.target.value)}><option value="">Choose category</option>{coffeeCategories.map((category) => <option key={category} value={category}>{category === "UG" ? "UG (undergrade)" : category}</option>)}</select><small>Washed and Natural describe processing; UG identifies an undergrade sample.</small></label>
        {serviceType !== "COMPANY" && <p className="lab-note lab-wide">The request appears in the laboratory queue. No price or finance charge is created.</p>}
        <label className="lab-wide">Collection note (optional)<textarea rows={2} maxLength={2000} value={collectionNote} onChange={(event) => setCollectionNote(event.target.value)} placeholder="Location, withdrawal details, or client instructions" /></label>
        <button className="primary-button" type="submit" disabled={busy}><Plus size={16} />{busy ? "Saving..." : serviceType === "COMPANY" ? "Register company sample" : "Send request to lab"}</button>
      </form>
    </section>}
    {!loading && laboratoryConnected && <div className="lab-workspace"><section className="lab-card lab-list"><div className="lab-section-head"><h2>Samples and requests</h2><p>{data?.samples.length ?? 0} registered</p></div>
      <label>Show<select value={serviceFilter} onChange={(event) => { if (dirty && !window.confirm("Discard unsaved laboratory changes?")) return; const next = event.target.value as "ALL" | LabServiceType; setServiceFilter(next); setSelectedId(data?.samples.find((sample) => next === "ALL" || sample.service_type === next)?.id ?? ""); }}><option value="ALL">All work</option><option value="COMPANY">Company quality control</option><option value="WAREHOUSE_CLIENT">Warehouse client testing</option><option value="EXTERNAL">Independent external testing</option></select></label>
      {!data?.samples.length && <p className="empty-result">No laboratory samples recorded yet.</p>}
      {Boolean(data?.samples.length) && !data?.samples.some((sample) => serviceFilter === "ALL" || sample.service_type === serviceFilter) && <p className="empty-result">No {serviceFilter.toLowerCase()} laboratory work recorded yet.</p>}
      {data?.samples.filter((sample) => serviceFilter === "ALL" || sample.service_type === serviceFilter).map((sample) => <button type="button" key={sample.id} className={`lab-sample-row ${sample.id === selectedId ? "selected" : ""}`} onClick={() => { if (!dirty || window.confirm("Discard unsaved laboratory changes?")) setSelectedId(sample.id); }}>
        <strong>{sample.request_number ?? sample.sample_code}</strong><span>{sample.service_type === "COMPANY" ? sample.internal_entity : data.clients.find((item) => item.id === sample.client_id)?.legal_name ?? "Existing sample"}</span><small>{sample.received_on} · {sample.origin}</small><b>{(sample.service_type === "WAREHOUSE_CLIENT" || sample.service_type === "EXTERNAL") && sample.status === "DRAFT" ? "IN LAB" : sample.status.replaceAll("_", " ")}</b>
      </button>)}
    </section>
    {selected && <section className="lab-card lab-detail"><div className="lab-section-head lab-record-head"><div><span className="demo-label">{selected.sample_code}{selected.request_number ? ` · ${selected.request_number}` : ""}</span><h2>{selected.service_type === "COMPANY" ? selected.internal_entity : client?.legal_name ?? "Existing sample"}</h2><p>{selected.origin} · {selected.process} · received {selected.received_on} · {selected.lot_id ? `lot ${data?.lots.find((item) => item.id === selected.lot_id)?.lot_number ?? selected.lot_id}` : "independent sample"}</p>{selected.sample_reason && <p>Reason: {selected.sample_reason.replaceAll("_", " ")} · Taken by {selected.taken_by} · {selected.taken_at ? new Date(selected.taken_at).toLocaleString() : ""}</p>}{selected.collection_note && <p>{selected.collection_note}</p>}{selected.lot_id && <button type="button" className="link-button" onClick={() => onNavigate({ view: "Coffee Lots", focusId: selected.lot_id ?? undefined })}>Open linked lot</button>}</div><span className="lab-status">{(selected.service_type === "WAREHOUSE_CLIENT" || selected.service_type === "EXTERNAL") && selected.status === "DRAFT" ? "IN LAB" : selected.status}</span></div>
      <div className="lab-steps"><span className="done">1. {selected.request_number ? "Request received" : "Sample registered"}</span><span className={selected.status !== "DRAFT" ? "done" : ""}>2. Lab evaluation</span><span className={selected.status === "APPROVED" ? "done" : ""}>3. Approve and print</span>{emailEnabled && selected.service_type !== "COMPANY" && <span className={delivery?.status === "ACCEPTED" ? "done" : ""}>4. Email</span>}</div>
      <form onSubmit={(event) => { event.preventDefault(); void run(() => saveLabSample(selected.id, results, selected.process), "Draft evaluation saved.", selected.id); }}>
        <h3>Green coffee assessment</h3><div className="lab-grid">
          {input("moisturePercent", "Moisture %", { number: true, placeholder: "e.g. 11.2" })}{input("screen14Percent", "Screen 14 and above %", { number: true, placeholder: "e.g. 93" })}
          {input("shapeMake", "Shape and make", { placeholder: "e.g. uniform, some broken beans" })}{input("greenOdour", "Odour", { placeholder: "e.g. clean, no off-odour" })}
          {input("greenColour", "Colour", { placeholder: "e.g. blue-green" })}{input("greenQuality", "Green quality", { placeholder: "e.g. even appearance" })}
          {notes("greenComment", "Overall green quality observations", "Describe defects, uniformity and any concerns observed.")}
        </div>
        <h3>Cup assessment</h3><div className="lab-grid">
          {input("cupCleanliness", "Cup cleanliness", { placeholder: "e.g. clean, no cup defect" })}{input("acidity", "Acidity", { placeholder: "e.g. bright, medium" })}{input("body", "Body", { placeholder: "e.g. medium, smooth" })}{input("flavour", "Flavour", { placeholder: "e.g. citrus, floral" })}{input("cupOverall", "Overall cup impression", { placeholder: "e.g. balanced, pleasant finish" })}
          {notes("cupComment", "Overall cup observations", "Summarize flavour, defects and the overall cup result.")}
        </div>
        <h3>Conclusion</h3><div className="lab-grid">
          {input("greenValue", "Green value", { number: true, placeholder: "Number only" })}{input("cupValue", "Cup value", { number: true, placeholder: "Number only" })}{input("totalValue", "Total value", { number: true, placeholder: "Number only" })}
          <label>Proposed grade<select value={results.proposedGrade} disabled={selected.status !== "DRAFT" || busy} onChange={(event) => setResults((current) => ({ ...current, proposedGrade: event.target.value }))}>
            <option value="">Choose grade</option>{results.proposedGrade && !grades.includes(results.proposedGrade) && <option value={results.proposedGrade}>{results.proposedGrade} (previous value)</option>}
            {grades.map((grade) => <option key={grade} value={grade}>{grade}</option>)}
          </select><small>{selected.process === "UG" ? "UG means undergrade; no 1–5 grade is assigned." : "Choose the assessor’s grade from 1 to 5."}</small></label>
          {notes("recommendation", "Recommendation", "e.g. Recheck the physical defects before release.")}
        </div>
        <p className="lab-note">Enter numeric measurements and scores only in the numbered fields. Staff choose the grade; the ERP does not calculate it from the scores.</p>
        {selected.status === "DRAFT" && canRecord(role) && <div className="lab-actions"><button type="submit" className="secondary-button" disabled={busy}>Save draft</button><button type="button" className="primary-button" disabled={busy || !results.greenComment.trim() || !results.cupComment.trim() || !gradeValid} onClick={(event) => { if (!event.currentTarget.form?.reportValidity()) return; void run(async () => { await saveLabSample(selected.id, results, selected.process); await transitionLabSample("submit", selected.id); }, "Assessment submitted for independent review.", selected.id); }}>Save and submit</button></div>}
      </form>
      {selected.status === "SUBMITTED" && canApprove(role) && <div className="lab-review"><strong>Independent review</strong><p>Review every result above before approving. The person who submitted this assessment cannot approve it.</p><button className="primary-button" type="button" disabled={busy || selected.submitted_by === userId} onClick={() => void run(() => transitionLabSample("approve", selected.id), "Approved report created. It can now be opened for printing or downloaded.", selected.id)}><Check size={16} />Approve report</button></div>}
      {selected.status === "APPROVED" && canApprove(role) && <div className="lab-review"><strong>Need a correction?</strong><p>Reopening preserves the approved version. A corrected result must be submitted and approved as a new version.</p><button className="secondary-button" type="button" disabled={busy} onClick={() => void run(() => transitionLabSample("reopen", selected.id), "Sample reopened as a draft. The earlier approved report remains available.", selected.id)}><RefreshCw size={16} />Create revision</button></div>}
      <div className="lab-evidence"><EvidenceUploader reference={{ type: "LAB_SAMPLE", id: selected.id, label: selected.sample_code }} documentType="LAB_SOURCE_EVIDENCE" label="Source sheet or supporting evidence" help="Attach the original sample form or analysis evidence to this sample." /></div>
      <div className="lab-reports"><h3>Approved report versions</h3>{reports.length === 0 && <p className="empty-result">No report approved yet.</p>}
        {reports.map((report) => <div className="lab-report-row" key={report.id}><FileText size={20} /><span><strong>{report.report_number ?? `Version ${report.version}`}</strong><small>Version {report.version} · Approved {new Date(report.approved_at).toLocaleString()}</small></span><button type="button" className="secondary-button" disabled={busy} onClick={() => { setError(""); void openLabReportForPrint(report.id).catch((cause: unknown) => setError(cause instanceof Error ? cause.message : "The printable PDF could not be opened.")); }}><Printer size={15} />Open to print</button><button type="button" className="secondary-button" disabled={busy} onClick={() => { setError(""); void downloadLabReport(report.id, `${report.report_number ?? `${selected.sample_code}-v${report.version}`}.pdf`).catch((cause: unknown) => setError(cause instanceof Error ? cause.message : "The PDF could not be downloaded.")); }}><Download size={15} />Download PDF</button></div>)}
      </div>
      {emailEnabled && selected.service_type !== "COMPANY" && selected.status === "APPROVED" && currentReport && <div className="lab-email"><h3>Email the current report</h3><p>The approved PDF will be attached to a message addressed to <strong>{client?.email || "No client email recorded"}</strong>.</p>
        {delivery ? <p className="lab-delivery">Email status: <strong>{delivery.status}</strong> · {delivery.recipient_email} · {new Date(delivery.created_at).toLocaleString()}{delivery.status === "ACCEPTED" && <span> The provider accepted the message; delivery to the mailbox is not confirmed.</span>}</p> : null}
        {canApprove(role) && <button className="primary-button" type="button" disabled={busy || !client?.email || (delivery && delivery.status !== "FAILED") === true} onClick={() => void run(async () => { const sent = await sendLabReport(currentReport.id); setMessage(`Email accepted for ${sent.recipient}.`); }, "Email submitted to the provider.", selected.id)}><Send size={16} />Send approved PDF to client</button>}
        {!canApprove(role) && <p className="lab-note">A quality manager, warehouse manager, or administrator sends client reports.</p>}
      </div>}
    </section>}
    </div>}
  </div>;
}
