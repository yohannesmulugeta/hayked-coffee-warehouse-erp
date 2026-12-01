"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";
import { operationUrl, type OperationKind } from "@/lib/operation-records";

type ReviewTicket = { kind: OperationKind; id: string; title: string; category: string; client: string; submittedAt: string; recordedBy: string; canReview: boolean };

export function ApprovalCenter({ onChanged }: { onChanged?: () => void }) {
  const [tickets, setTickets] = useState<ReviewTicket[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [filter, setFilter] = useState("");
  const [search, setSearch] = useState("");
  async function reload() {
    setLoading(true);
    const { data, error } = await createSupabaseClient().rpc("list_operation_reviews");
    if (error) setError(error.message);
    else { setTickets(data ?? []); setError(""); onChanged?.(); }
    setLoading(false);
  }
  useEffect(() => {
    let active = true;
    void createSupabaseClient().rpc("list_operation_reviews").then(({ data, error }) => {
      if (!active) return;
      if (error) setError(error.message); else setTickets(data ?? []);
      setLoading(false);
    });
    return () => { active = false; };
  }, []);
  const visible = tickets.filter(t => (!filter || t.category === filter)
    && `${t.title} ${t.client} ${t.category}`.toLowerCase().includes(search.toLowerCase()));
  return <section className="approval-center-workspace">
    <header><div><h2>Approval Center</h2><p>Open the complete record and its evidence before making a decision.</p></div>
      <button className="secondary-button" type="button" onClick={() => void reload()} disabled={loading}>Refresh</button></header>
    <div className="operation-actions">
      <label>Review type<select value={filter} onChange={e => setFilter(e.target.value)}><option value="">All assigned reviews</option>
        {[...new Set(tickets.map(t => t.category))].map(c => <option key={c}>{c}</option>)}</select></label>
      <label>Find a record<input type="search" value={search} onChange={e => setSearch(e.target.value)} placeholder="Client or record number" /></label>
    </div>
    {error ? <div role="alert"><p>Reviews could not be loaded. {error}</p><button type="button" onClick={() => void reload()}>Retry</button></div>
      : loading ? <p role="status">Loading your assigned reviews…</p>
        : visible.length === 0 ? <p>No pending reviews match your role and filters.</p>
          : <div className="review-ticket-grid">{visible.map(t => <article key={`${t.kind}-${t.id}`}>
            <span className="demo-label">{t.category}</span><h3>{t.title}</h3><p>{t.client}</p>
            <p>Submitted by {t.recordedBy} · {new Date(t.submittedAt).toLocaleString()}</p>
            <Link className="primary-button" href={operationUrl(t.kind, t.id)}>Review complete record</Link>
            {!t.canReview && <p>You recorded this work. Another authorized reviewer must decide.</p>}
          </article>)}</div>}
  </section>;
}

export function ReviewPolicySettings() {
  const [rows, setRows] = useState<{ kind: string; reviewer_roles: string[] }[]>([]);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState("");
  const roles = ["system_admin", "warehouse_manager", "warehouse_officer", "processing_supervisor", "quality_manager", "finance_officer"];
  useEffect(() => {
    let active = true;
    void createSupabaseClient().from("operation_review_policy").select("kind,reviewer_roles").order("kind").then(({ data, error }) => {
      if (active) { if (error) setError(error.message); else setRows(data ?? []); }
    });
    return () => { active = false; };
  }, []);
  async function save(kind: string, selected: string[]) {
    setBusy(kind); setError("");
    const { error } = await createSupabaseClient().rpc("set_operation_review_policy", { p_kind: kind, p_roles: selected });
    if (error) setError(error.message);
    else setRows(current => current.map(r => r.kind === kind ? { ...r, reviewer_roles: selected } : r));
    setBusy("");
  }
  return <section className="record-panel"><h2>Approval responsibilities</h2><p>Configure which staff roles review each stage. Preparers and measurement recorders remain excluded from approving their own work.</p>
    {error && <p role="alert">{error}</p>}
    {rows.map(r => <form className="review-policy-row" key={r.kind} onSubmit={e => {
      e.preventDefault(); void save(r.kind, new FormData(e.currentTarget).getAll("roles").map(String));
    }}><h3>{r.kind.replaceAll("_", " ")}</h3><fieldset><legend>Authorized roles</legend>{roles.map(role => <label key={role}>
      <input name="roles" type="checkbox" value={role} defaultChecked={r.reviewer_roles.includes(role)} />{role.replaceAll("_", " ")}</label>)}</fieldset>
      <button className="secondary-button" disabled={Boolean(busy)}>{busy === r.kind ? "Saving…" : "Save roles"}</button></form>)}
  </section>;
}
