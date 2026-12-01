"use client";

import { useCallback, useEffect, useState, type FormEvent } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";
import { getBusinessDocumentUrl, type CoreAgreement, type CoreData } from "@/lib/erp-data";
import { billingDate } from "./finance-rules";
import { EvidenceUploader } from "./workflow-ui";

type AgreementVersion = {
  id: string; revision: number; document_number: string; effective_from: string;
  tariff_version: string; bag_weight_kg: number; reason: string;
  status: "PENDING" | "APPROVED" | "RETURNED"; prepared_by: string | null;
  review_note: string | null; signed_document_id: string | null;
};

export function AgreementLifecycle({ agreement, tariffs, onChanged }: {
  agreement: CoreAgreement; tariffs: CoreData["tariffs"]; onChanged: () => Promise<void>;
}) {
  const [printVersion, setPrintVersion] = useState<AgreementVersion | null>(null);
  const [versions, setVersions] = useState<AgreementVersion[]>([]);
  const [userId, setUserId] = useState("");
  const [canManage, setCanManage] = useState(false);
  const [mode, setMode] = useState<"AMEND" | "RENEW" | null>(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [message, setMessage] = useState("");
  const [notes, setNotes] = useState<Record<string, string>>({});
  const today = billingDate();

  const reload = useCallback(async () => {
    const db = createSupabaseClient();
    const user = await db.auth.getUser();
    if (user.error || !user.data.user) throw new Error("Sign in again to review agreement versions.");
    const [profile, result] = await Promise.all([
      db.from("profiles").select("role,active").eq("id", user.data.user.id).single(),
      db.from("agreement_versions").select("id,revision,document_number,effective_from,tariff_version,bag_weight_kg,reason,status,prepared_by,review_note,signed_document_id")
        .eq("agreement_id", agreement.id).order("revision", { ascending: false }),
    ]);
    if (profile.error || result.error) throw new Error("Agreement versions could not be loaded.");
    setUserId(user.data.user.id);
    setCanManage(Boolean(profile.data?.active && ["system_admin", "warehouse_manager"].includes(profile.data.role)));
    setVersions(result.data as AgreementVersion[]);
  }, [agreement.id]);

  useEffect(() => {
    let active = true;
    // State updates inside reload follow the authentication and database requests.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void reload().catch((e) => { if (active) setError(e.message); })
      .finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, [reload]);

  const pending = versions.some((version) => version.status === "PENDING");
  const current = versions.find((version) => version.status === "APPROVED" && version.effective_from <= today);
  const nextStart = agreement.effectiveTo ? new Date(`${agreement.effectiveTo}T12:00:00Z`) : null;
  if (nextStart) nextStart.setUTCDate(nextStart.getUTCDate() + 1);
  const renewalStart = nextStart ? [nextStart.toISOString().slice(0, 10), today].sort().at(-1)! : today;

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy || !mode) return;
    const form = new FormData(event.currentTarget);
    setBusy(true); setError(""); setMessage("");
    try {
      const db = createSupabaseClient();
      const args = mode === "AMEND" ? {
        p_agreement: agreement.id, p_effective: String(form.get("from")), p_tariff: String(form.get("tariff")),
        p_bag_weight: Number(form.get("weight")), p_reason: String(form.get("reason")),
      } : {
        p_agreement: agreement.id, p_from: String(form.get("from")), p_to: String(form.get("to")),
        p_tariff: String(form.get("tariff")), p_bag_weight: Number(form.get("weight")),
      };
      const result = await db.rpc(mode === "AMEND" ? "save_agreement_amendment" : "renew_client_agreement", args);
      if (result.error) throw new Error(result.error.message);
      setMessage(mode === "AMEND" ? "Amendment saved. Attach its signed document for another manager to review." : "Renewal saved as a new agreement. Link its authorized representatives from the client record.");
      setMode(null);
      await reload(); await onChanged();
    } catch (e) { setError(e instanceof Error ? e.message : "The agreement change could not be saved."); }
    finally { setBusy(false); }
  }

  async function decide(version: AgreementVersion, approve: boolean) {
    setBusy(true); setError(""); setMessage("");
    try {
      const result = await createSupabaseClient().rpc("review_agreement_amendment", {
        p_version: version.id, p_approve: approve, p_note: notes[version.id] ?? "",
      });
      if (result.error) throw new Error(result.error.message);
      setMessage(approve ? "Amendment approved. Prices apply from its effective date." : "Amendment returned. Create a corrected amendment when ready.");
      await reload(); await onChanged();
    } catch (e) { setError(e instanceof Error ? e.message : "The decision could not be saved."); }
    finally { setBusy(false); }
  }

  async function attach(version: AgreementVersion, number: string) {
    try {
      const result = await createSupabaseClient().rpc("attach_agreement_amendment_document", { p_version: version.id, p_document_number: number });
      if (result.error) throw new Error(result.error.message);
      await reload();
    } catch (e) { setError(e instanceof Error ? e.message : "The signed document could not be linked. Reopen and retry the upload."); }
  }

  async function openSignedDocument(documentId: string) {
    try {
      const result = await createSupabaseClient().from("documents").select("object_path").eq("id", documentId).single();
      if (result.error || !result.data) throw new Error("The signed document could not be loaded.");
      window.open(await getBusinessDocumentUrl(result.data.object_path), "_blank", "noopener,noreferrer");
    } catch (e) { setError(e instanceof Error ? e.message : "The signed document could not be opened."); }
  }

  if (loading) return <p role="status">Loading agreement versions…</p>;
  return <section className="detail-section agreement-lifecycle">
    <h3>Agreement amendments and renewal</h3>
    {printVersion && <article className="print-surface agreement-print-document"><h2>HAYKED GENERAL TRADING PLC</h2><h3>Agreement terms / approved amendment summary</h3><p>{printVersion.document_number} · {printVersion.status}</p><p>Client: {agreement.client}</p><p>Agreement: {agreement.number}</p><p>Effective from: {printVersion.effective_from} · Agreement expiry: {agreement.effectiveTo ?? "Open-ended"}</p><p>Approved price reference: {printVersion.tariff_version}</p><p>Billing bag weight: {printVersion.bag_weight_kg} kg</p><p>Reason: {printVersion.reason}</p><p>Review: {printVersion.review_note ?? "Initial agreement terms"}</p><p>This summary records the approved ERP terms. The signed agreement and its price schedule contain the full contractual terms.</p><div className="operation-signatures"><span>Hayked authorized signatory<br /><br />Signature / date</span><span>Client authorized signatory<br /><br />Signature / date</span></div></article>}

    {current && <p>Current version {current.document_number} · Prices {current.tariff_version} · {Number(current.bag_weight_kg)} kg per billing bag.</p>}
    {error && <p role="alert" className="billing-error">{error}</p>}
    {message && <p role="status">{message}</p>}
    {canManage && <div className="operation-actions">
      <button className="secondary-button" type="button" disabled={busy || pending || agreement.status !== "ACTIVE" || Boolean(agreement.effectiveTo && agreement.effectiveTo < today)} onClick={() => setMode("AMEND")}>Add amendment</button>
      <button className="secondary-button" type="button" disabled={busy || !agreement.effectiveTo || agreement.status === "TERMINATED"} onClick={() => setMode("RENEW")}>Renew as new agreement</button>
    </div>}
    {mode && <form key={mode} className="form-grid compact" onSubmit={save}>
      <h4 className="wide">{mode === "AMEND" ? "Submit an amendment" : "Create a new agreement term"}</h4>
      <label>Effective date<input name="from" type="date" required min={mode === "RENEW" ? renewalStart : today} max={mode === "AMEND" ? agreement.effectiveTo ?? undefined : undefined} defaultValue={mode === "RENEW" ? renewalStart : today} /></label>
      {mode === "RENEW" && <label>Expiry date<input name="to" type="date" required min={renewalStart} /></label>}
      <label>Approved price reference<select name="tariff" required defaultValue={current?.tariff_version ?? agreement.tariff}><option value="">Select prices</option>{tariffs.filter((tariff) => tariff.active).map((tariff) => <option key={tariff.code} value={tariff.code}>{tariff.code} · {tariff.name}</option>)}</select></label>
      <label>Billing bag weight (kg)<input name="weight" type="number" min="0.001" step="0.001" required defaultValue={current?.bag_weight_kg ?? agreement.defaultBagWeightKg} /></label>
      {mode === "AMEND" && <label className="wide">Amendment reason<textarea name="reason" required minLength={5} /></label>}
      <p className="wide">Storage days use their applicable price version. Services use the service date. Posted invoice amounts remain in their saved records.</p>
      <button className="primary-button" disabled={busy}>{busy ? "Saving…" : mode === "AMEND" ? "Submit amendment" : "Create renewal"}</button>
      <button className="secondary-button" type="button" disabled={busy} onClick={() => setMode(null)}>Cancel</button>
    </form>}
    {versions.map((version) => <article key={version.id} className="agreement-history-entry">
      <strong>{version.document_number} · {version.status}</strong>
      <p>Effective {version.effective_from} · {version.tariff_version} · {Number(version.bag_weight_kg)} kg per billing bag.</p>
      {version.status === "APPROVED" && <button className="secondary-button no-print" type="button" onClick={() => setPrintVersion(version)}>Prepare printable summary</button>}
      {printVersion?.id === version.id && <button className="primary-button no-print" type="button" onClick={() => window.print()}>Print / Save PDF</button>}
      <p>{version.reason}</p>{version.review_note && <p>Review · {version.review_note}</p>}
      {version.signed_document_id && <button className="secondary-button" type="button" onClick={() => void openSignedDocument(version.signed_document_id!)}>Open signed amendment</button>}
      {version.status === "PENDING" && canManage && <>
        {version.signed_document_id ? <p>Signed amendment attached.</p> : <EvidenceUploader reference={{ type: "AGREEMENT", id: agreement.id, label: version.document_number }} documentType="CLIENT_AGREEMENT_AMENDMENT" label="Signed amendment" help="Upload the signed PDF or a clear photo." onUploaded={(number) => { void attach(version, number); }} />}
        {version.prepared_by !== userId ? <><label>Review note<textarea minLength={5} value={notes[version.id] ?? ""} onChange={(event) => setNotes((current) => ({ ...current, [version.id]: event.target.value }))} /></label>
          <div className="operation-actions"><button type="button" className="primary-button" disabled={busy || !version.signed_document_id || (notes[version.id]?.trim().length ?? 0) < 5} onClick={() => void decide(version, true)}>Approve amendment</button>
            <button type="button" className="secondary-button" disabled={busy || (notes[version.id]?.trim().length ?? 0) < 5} onClick={() => void decide(version, false)}>Return for correction</button></div></> : <p>Another authorized manager must review this amendment.</p>}
      </>}
    </article>)}
  </section>;
}
