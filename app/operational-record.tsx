"use client";

import Link from "next/link";
import Image from "next/image";
import { useEffect, useState } from "react";
import QRCode from "qrcode";
import { getBusinessDocumentUrl } from "@/lib/erp-data";
import { loadOperationRecord, reviewOperation, type OperationContext, type OperationKind, type RecordFields, type RecordValue } from "@/lib/operation-records";
import { OperationCorrection } from "./operation-correction";
import { ReceivingReview } from "./receiving-review";
import { WarehousePaper, usesWarehousePaper } from "./warehouse-paper";
import { OperationDocumentPreview } from "./operation-document-preview";
import { BusinessDocument } from "./business-document";
import { canPrintDocument } from "./document-milestones";
import { EvidenceUploader } from "./workflow-ui";

const titles: Partial<Record<OperationKind, string>> = {
  WAREHOUSE_RECEIPT: "Arrival coffee receiving and weight note", PROCESSING_REQUEST: "Coffee processing instruction",
  PROCESSING_ORDER: "Processing handover and completion", DISPATCH_ORDER: "Dispatch coffee delivery and weight note",
  LOT: "Coffee stock tag", LABOUR: "Internal labor voucher", SERVICE: "Service request and completion",
  STORAGE_RENT: "Warehouse rent calculation", TRANSFORM_JOB: "Rebagging and blending handover", CREDIT_OVERRIDE: "Dispatch credit clearance",
  INVOICE: "Client invoice", PAYMENT: "Payment receipt", INVOICE_ADJUSTMENT: "Credit note", OWNERSHIP_TRANSFER: "Ownership transfer",
};
const labels: Record<string, string> = {
  net_weight_kg: "Net coffee weight (kg)", tare_weight_kg: "Total deductions (kg)", gross_weight_kg: "Loaded gross weight (kg)",
  vehicle_tare_weight_kg: "Empty vehicle weight (kg)", empty_bag_weight_kg: "Empty bags weight (kg)",
  quantity_kg: "Coffee weight (kg)", bag_weight_kg: "Nominal coffee weight per bag (kg)", bag_count: "Bags",
  arrival_at: "Received on", prepared_by: "Prepared by", verified_by: "Verified by", approved_by: "Approved by",
  recorded_by: "Recorded by", client_id: "Owner / client", warehouse_id: "Warehouse", section: "Storage location",
  lot_category: "Batch category", quantity_check_history: "Quantity checks and previous decisions",
};
const hiddenFields = new Set(["id", "organization_id", "object_path", "checksum_sha256", "previous_version_id", "approval_admin_override", "admin_override"]);
const humanize = (key: string) => labels[key] ?? key.replace(/_id$/, "").replaceAll("_", " ").replace(/^./, s => s.toUpperCase());

function DisplayFields({ fields, references }: { fields: RecordFields; references: Record<string, string> }) {
  function valueText(key: string, value: RecordValue) {
    if (value === null || value === "") return "Not recorded";
    if (typeof value === "boolean") return value ? "Yes" : "No";
    if (typeof value === "number") return value.toLocaleString(undefined, { maximumFractionDigits: 3 });
    if (typeof value === "string") {
      if (references[value]) return references[value];
      if (key.endsWith("_id") || ["prepared_by", "recorded_by", "created_by", "approved_by", "verified_by", "actor_id", "completed_by"].includes(key)) return "Linked record unavailable";
      if (/^\d{4}-\d\d-\d\dT/.test(value)) return new Date(value).toLocaleString();
      return value.replaceAll("_", " ");
    }
    return "";
  }
  return <div className="operation-fields">{Object.entries(fields).filter(([key]) => !hiddenFields.has(key)).map(([key, value]) => {
    if (Array.isArray(value)) return <section className={`operation-related ${/history|snapshot|review|quantity_check|approval|documents/.test(key) ? "no-print" : ""}`} key={key}>
      <h3>{humanize(key)}</h3>
      {value.length === 0 ? <p>No entries recorded.</p> : value.map((item, index) => typeof item === "object" && item !== null && !Array.isArray(item)
        ? <DisplayFields key={index} fields={item} references={references} />
        : <p key={index}>{valueText(key, item)}</p>)}
    </section>;
    if (typeof value === "object" && value !== null) return <section className={`operation-related ${/history|snapshot|review|quantity_check|approval|documents/.test(key) ? "no-print" : ""}`} key={key}>
      <h3>{humanize(key)}</h3><DisplayFields fields={value} references={references} />
    </section>;
    return <div className={`operation-field ${/history|snapshot|version|review|policy|created_at|updated_at|admin_override|object_path/.test(key) ? "no-print" : ""}`} key={key}><dt>{humanize(key)}</dt><dd>{valueText(key, value)}</dd></div>;
  })}</div>;
}

export function OperationalRecord({ kind, recordId, tag = false, documentStage }: { kind: OperationKind; recordId: string; tag?: boolean; documentStage?: string }) {
  const [context, setContext] = useState<OperationContext | null>(null);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState("");
  const [message, setMessage] = useState("");
  const [qr, setQr] = useState("");
  const [snapshot, setSnapshot] = useState<RecordFields | null>(null);
  const [preview, setPreview] = useState<{ path: string; url: string } | null>(null);

  async function reload() {
    setLoading(true);
    try { setContext(await loadOperationRecord(kind, recordId)); setError(""); }
    catch (e) { setError(e instanceof Error ? e.message : "The complete record could not be loaded."); }
    finally { setLoading(false); }
  }
  useEffect(() => {
    let active = true;
    // Reset while loading a different authenticated source.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setLoading(true);
    void loadOperationRecord(kind, recordId).then(data => { if (active) { setContext(data); setError(""); } })
      .catch(e => { if (active) setError(e instanceof Error ? e.message : "The complete record could not be loaded."); })
      .finally(() => { if (active) setLoading(false); });
    void QRCode.toDataURL(window.location.origin + `/records/${kind}/${recordId}`, { width: 180, margin: 1 })
      .then(url => { if (active) setQr(url); }).catch(() => { if (active) setQr(""); });
    return () => { active = false; };
  }, [kind, recordId]);

  async function decide(decision: "APPROVED" | "RETURNED" | "REJECTED") {
    if (!context || busy) return;
    setBusy(true); setMessage("");
    try {
      await reviewOperation(context, decision, note);
      setNote(""); setMessage(decision === "APPROVED" ? "Approved. The associated operation was recorded." : "Returned decision recorded with its reason.");
      await reload();
    } catch (e) { setError(e instanceof Error ? e.message : "The decision could not be saved."); }
    finally { setBusy(false); }
  }
  async function openFile(path: string) {
    try { window.open(await getBusinessDocumentUrl(path), "_blank", "noopener,noreferrer"); }
    catch (e) { setMessage(e instanceof Error ? e.message : "The supporting file could not be opened."); }
  }
  async function previewFile(path: string) {
    try { setPreview({ path, url: await getBusinessDocumentUrl(path) }); }
    catch (e) { setMessage(e instanceof Error ? e.message : "The supporting file could not be previewed."); }
  }
  if (loading && !context) return <main className="operation-record-page"><p role="status">Loading the complete record…</p></main>;
  if (error || !context) return <main className="operation-record-page"><h1>Record unavailable</h1><p role="alert">{error}</p>
    <button type="button" className="primary-button" disabled={loading} onClick={() => void reload()}>Reload record</button>
    <Link href="/?view=Approvals">Back to Approval Center</Link></main>;

  const source = context.source;
  const status = String(source.status ?? source.approval_status ?? "Recorded");
  const check = context.related.quantity_check as RecordFields | undefined;
  const pending = check ? check.status === "PENDING" : ["SUBMITTED", "AWAITING_APPROVAL", "PENDING", "REQUESTED", "COMPLETION_SUBMITTED"].includes(status);
  const receiptReview = context.recordKind === "WAREHOUSE_RECEIPT" && pending && !tag;
  const printable = canPrintDocument(context.recordKind, status, source, tag, documentStage ?? (check?.stage === "PROCESSING_OUTPUT" ? "completion" : undefined));
  const reviewStage = documentStage ?? (check?.stage === "PROCESSING_OUTPUT" ? "completion" : undefined);
  const splitReview = !tag && ["PROCESSING_REQUEST", "PROCESSING_ORDER", "DISPATCH_ORDER", "ECX_TRANSFER"].includes(context.recordKind);
  const warehousePaper = !tag && usesWarehousePaper(context.recordKind, reviewStage);
  const documentTitle = reviewStage === "intake" ? "Machine input handover and weight note"
    : reviewStage === "completion" ? "Coffee processing completion and output handover" : titles[context.recordKind] ?? "Complete operational review";
  const clientDocumentKeys = context.recordKind === "INVOICE" ? ["invoice_number", "client_id", "issued_on", "due_on", "line_snapshot", "subtotal_etb", "tax_etb", "total_etb", "credit_etb", "status"] : null;
  const documentSource = clientDocumentKeys ? Object.fromEntries(Object.entries(source).filter(([key]) => clientDocumentKeys.includes(key))) : documentStage === "intake" ? Object.fromEntries(Object.entries(source).filter(([key]) =>
    ["order_number", "request_id", "client_id", "lot_id", "input_kg", "prepared_by", "started_at", "status"].includes(key))) : source;
  const documentRelated = documentStage === "intake" ? Object.fromEntries(Object.entries(context.related).filter(([key]) =>
    ["inputs", "intakes", "request"].includes(key))) : context.related;
  const tagFields: RecordFields = {
    lot_number: source.lot_number, client_id: source.client_id, lot_category: source.lot_category, coffee_type: source.coffee_type,
    grade: source.grade ?? "See source receiving / processing record", section: source.section,
    bag_count: source.bag_count, quantity_kg: source.quantity_kg,
    receipt_id: source.receipt_id, source_processing_order_id: source.source_processing_order_id,
    status: Number(source.quantity_kg) === 0 && Number(source.bag_count) === 0 ? "Depleted" : source.status,
    labeled_at: new Date().toISOString(),
  };
  const reviewHistory = !tag && <details className="operation-history no-print"><summary>Submission and decision history</summary>
      {context.history.length === 0 && <p>No review snapshots are available for this legacy record.</p>}
      {context.history.map(e => <article key={e.id}><strong>{e.action.replaceAll("_", " ")}</strong><p>{context.references[e.actor_id] ?? "Staff member"} · {new Date(e.occurred_at).toLocaleString()}</p><p>{e.note}</p>
        <button className="secondary-button" type="button" onClick={() => setSnapshot(e.snapshot)}>View exact recorded version</button></article>)}
      {snapshot && <section><button type="button" onClick={() => setSnapshot(null)}>Close version</button><DisplayFields fields={snapshot} references={context.references} /></section>}
      {!pending && <details><summary>Documents — optional supporting evidence</summary><p>Printable documents are generated from this saved record. Upload only supporting evidence when needed.</p><EvidenceUploader reference={{ type: context.recordKind, id: context.sourceId, label: context.title }} documentType="SIGNED_OPERATION_RECORD" label="Supporting evidence" help="Optional signed copy, scale ticket or other evidence." /></details>}
    </details>;
  const reviewDecision = !tag && pending && <aside className={`operation-decision no-print ${receiptReview ? "receiving-decision" : ""}`}>
      <h2>Review decision</h2><p>Review the complete record and open its evidence before deciding. Authorized roles: {context.reviewerRoles?.map(s => s.replaceAll("_", " ")).join(", ") ?? "Administrator configuration required"}.</p>
      {context.canReview ? <><label>Decision / correction reason<textarea minLength={5} value={note} onChange={e => setNote(e.target.value)} /></label>
        <div className="operation-actions"><button className="primary-button" type="button" disabled={busy || note.trim().length < 5} onClick={() => void decide("APPROVED")}>Approve</button>
          <button className="secondary-button" type="button" disabled={busy || note.trim().length < 5} onClick={() => void decide("RETURNED")}>Return for correction</button>
</div></>
        : <p>An authorized reviewer who did not prepare or record this work must make the decision.</p>}
    </aside>;
  const documentArticle = (<article className={`operation-document print-surface ${warehousePaper ? "warehouse-paper-shell" : ""} ${receiptReview ? "receipt-review-full-record" : ""} ${!printable ? "no-print" : ""} ${tag ? "operation-stock-tag" : ""}`}>
      {!warehousePaper && <header><strong>HAYKED GENERAL TRADING PLC</strong><p>Coffee processing and warehousing</p>
        <h1>{documentTitle}</h1><h2>{context.title}</h2><p>{status.replaceAll("_", " ")}</p></header>}
      {warehousePaper ? <WarehousePaper context={context} stage={reviewStage} /> : tag ? <><DisplayFields fields={tagFields} references={context.references} /><p>Quantities shown are the balance at labeling. Scan for current stock and full movement history.</p>
        {qr && <Image src={qr} alt={`Scan to open ${context.title}`} width={150} height={150} unoptimized />}</>
        : splitReview ? <><BusinessDocument context={context} stage={reviewStage} /><div className="operation-signatures"><span>Prepared / handed over by<br /><br />Name and signature</span><span>Received / client representative<br /><br />Name and signature</span><span>Verified / approved by<br /><br />Name and signature</span></div></> : <div className={receiptReview ? "receipt-review-layout" : undefined}><div><BusinessDocument context={context} stage={documentStage} /><details className="no-print"><summary>Full record — review details</summary><DisplayFields fields={documentSource} references={context.references} /><DisplayFields fields={documentRelated} references={context.references} /></details></div>
          <section className="no-print"><h2>Supporting documents</h2>{context.documents.length ? context.documents.map(d => <div className="operation-file" key={d.id}>
            <span>{d.file_name} · Version {d.version}</span>
            {receiptReview && /\.(pdf|jpe?g|png)$/i.test(d.file_name) && <button className="secondary-button no-print" type="button" onClick={() => void previewFile(d.object_path)}>Preview</button>}
            <button className="secondary-button no-print" type="button" onClick={() => void openFile(d.object_path)}>Open file</button>
            {receiptReview && preview?.path === d.object_path && <div className="receipt-evidence-preview no-print">
              {/\.pdf$/i.test(d.file_name) ? <iframe src={preview.url} title={d.file_name} /> : <Image src={preview.url} alt={d.file_name} width={800} height={600} unoptimized />}
            </div>}
          </div>) : <p>No supporting files attached.</p>}</section>
          <div className="operation-signatures"><span>Prepared / handed over by<br /><br />Name and signature</span><span>Received / client representative<br /><br />Name and signature</span><span>Verified / approved by<br /><br />Name and signature</span></div>
        </div>}
    </article>);
  const measurementFields: RecordFields = check ? Object.fromEntries(Object.entries(check).filter(([key]) => ["expected_bags", "expected_kg", "measured_bags", "measured_kg", "difference_reason", "evidence_reference"].includes(key))) : {};
  return <main className={`operation-record-page ${splitReview ? "operation-split-review" : ""} ${tag ? "operation-tag-page" : ""}`}>
    <nav className="operation-actions no-print">{context.recordKind === "WAREHOUSE_RECEIPT" && <button className="secondary-button" type="button" onClick={()=>{const previous=document.referrer ? new URL(document.referrer) : null;if(previous?.origin===window.location.origin && previous.searchParams.get("view")==="Warehouse Receipts") window.history.back();else window.location.assign("/?view=Warehouse%20Receipts");}}>← Back to Receiving</button>}<Link href="/?view=Approvals">Approval Center</Link><Link href="/">Warehouse ERP</Link>
      {printable && !splitReview && <><button className="secondary-button" type="button" onClick={() => window.print()}>Print</button>
        <button className="primary-button" type="button" onClick={() => window.print()}>Save as PDF</button></>}
    </nav>
    {printable && !splitReview && ["DISPATCH_ORDER", "ECX_TRANSFER"].includes(context.recordKind) && <nav className="operation-actions no-print"><Link className="secondary-button" href={"/records/" + kind + "/" + recordId}>Delivery and weight note</Link><Link className="secondary-button" href={"/records/" + kind + "/" + recordId + "?document=exit"}>Final gate-exit permit</Link></nav>}
    {printable && !splitReview && <p className="no-print">For a PDF, choose “Save as PDF” as the destination in the print dialog.</p>}
    {receiptReview && <ReceivingReview key={context.sourceId} context={context} />}
    {splitReview ? <div className="operation-review-layout">
      <section className="operation-review-details no-print" aria-label="Review details">
        <header className="operation-review-heading"><div><p>{documentTitle}</p><h1>{context.title}</h1></div><span className="operation-review-status">{String(check?.status ?? status).replaceAll("_", " ")}</span></header>
        <BusinessDocument context={context} stage={reviewStage} />
        {check && <section className="operation-measurements"><h2>Measurements under review</h2><DisplayFields fields={measurementFields} references={context.references} /></section>}
        <details className="operation-full-details"><summary>Full record and source details</summary><DisplayFields fields={documentSource} references={context.references} /><DisplayFields fields={documentRelated} references={context.references} /></details>
        <OperationCorrection key={context.version} context={context} onSaved={reload} />
        {reviewDecision}
        {reviewHistory}
        {message && <p role="status" className="operation-feedback">{message}</p>}
      </section>
      <OperationDocumentPreview key={context.kind + ":" + context.id} context={context} printable={printable}>{documentArticle}</OperationDocumentPreview>
    </div> : <>{documentArticle}
      {!tag && <div className="no-print"><OperationCorrection key={context.version} context={context} onSaved={reload} /></div>}
      {reviewHistory}{reviewDecision}
      {message && <p role="status" className="operation-feedback no-print">{message}</p>}
    </>}
  </main>;
}
