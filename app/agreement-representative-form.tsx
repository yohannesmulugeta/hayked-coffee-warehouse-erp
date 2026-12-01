"use client";

import { useState, type FormEvent } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";
import type { CoreAgreement, CoreClient, CoreRepresentative } from "@/lib/erp-data";

export function AgreementRepresentativeForm({ representative, clients, agreements, initialClientId, onSaved, onClose }: {
  representative?: CoreRepresentative; clients: CoreClient[]; agreements: CoreAgreement[]; initialClientId?: string;
  onSaved: (message: string) => Promise<void>; onClose: () => void;
}) {
  const [clientId, setClientId] = useState(representative?.clientId ?? initialClientId ?? "");
  const [agreementId, setAgreementId] = useState(representative?.agreementId ?? "");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const agreement = agreements.find((item) => item.id === agreementId && item.clientId === clientId);

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy || !agreement) return;
    const form = new FormData(event.currentTarget);
    setBusy(true); setError("");
    try {
      const result = await createSupabaseClient().rpc("save_agreement_representative", {
        p_id: representative?.id ?? null, p_client: clientId, p_agreement: agreement.id,
        p_name: String(form.get("name")), p_identity_type: String(form.get("identityType")),
        p_identity: String(form.get("identity")), p_phone: String(form.get("phone")), p_active: form.get("active") === "on",
      });
      if (result.error) throw new Error(result.error.message);
      await onSaved("Representative saved. Authorization follows the linked agreement term.");
    } catch (e) { setError(e instanceof Error ? e.message : "The representative could not be saved."); }
    finally { setBusy(false); }
  }

  return <div className="modal-backdrop"><form className="receipt-modal client-edit-modal" onSubmit={save} aria-label={representative ? "Edit representative" : "Add representative"}>
    <header><div><span className="demo-label">AGREEMENT AUTHORIZATION</span><h2>{representative ? "Edit representative" : "Add representative"}</h2></div><button type="button" aria-label="Close representative" disabled={busy} onClick={onClose}>×</button></header>
    <div className="form-grid compact">
      <label>Client<select required value={clientId} disabled={Boolean(representative)} onChange={(event) => { setClientId(event.target.value); setAgreementId(""); }}><option value="">Select client</option>{clients.filter((item) => item.active || item.id === clientId).map((client) => <option key={client.id} value={client.id}>{client.code} · {client.name}</option>)}</select></label>
      <label>Agreement<select required value={agreementId} onChange={(event) => setAgreementId(event.target.value)}><option value="">Select agreement</option>{agreements.filter((item) => item.clientId === clientId && (item.status === "ACTIVE" || item.id === representative?.agreementId)).map((item) => <option key={item.id} value={item.id}>{item.number} · {item.effectiveFrom} to {item.effectiveTo ?? "Open-ended"}</option>)}</select></label>
      <label>Full name<input name="name" required maxLength={180} defaultValue={representative?.name ?? ""} /></label>
      <label>Identification type<select name="identityType" required defaultValue={representative?.identityType ?? ""}><option value="" disabled>Select identification</option><option value="FAYDA">Fayda number</option><option value="COMPANY_ID">Company ID</option></select></label>
      <label>Identification number<input name="identity" required maxLength={80} defaultValue={representative?.identityNumber ?? ""} /></label>
      <label>Phone<input name="phone" type="tel" maxLength={60} defaultValue={representative?.phone === "-" ? "" : representative?.phone ?? ""} /></label>
      <label className="check-label"><input name="active" type="checkbox" defaultChecked={!representative || representative.status === "ACTIVE"} />Authorized by this agreement</label>
      {agreement && <p className="wide">Authorization follows {agreement.effectiveFrom} to {agreement.effectiveTo ?? "the end of the agreement"}. It deactivates when the agreement expires or is terminated. A renewal needs a new authorization link.</p>}
    </div>
    {error && <p role="alert" className="billing-error">{error}</p>}
    <footer><button className="secondary-button" type="button" disabled={busy} onClick={onClose}>Cancel</button><button className="primary-button" disabled={busy || !agreement}>{busy ? "Saving…" : "Save representative"}</button></footer>
  </form></div>;
}
