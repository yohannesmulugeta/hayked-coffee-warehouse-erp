"use client";
import { ExcelExportButton } from "./excel-export-button";

import { type FormEvent, useState } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";

type StockTotals = {
  openingKg: number; openingBags: number;
  receivedKg: number; receivedBags: number;
  removedKg: number; removedBags: number;
  closingKg: number; closingBags: number;
  rows: { id: string; lot_number: string; client: string; grade: string; stage: string; certification: string;
    opening_bags: number; opening_kg: number; closing_bags: number; closing_kg: number; received_bags: number; received_kg: number; removed_bags: number; removed_kg: number }[];
};

export function HistoricalStock({ clients = [] }: { clients?: string[] }) {
  const [report, setReport] = useState<{ from: string; to: string; filters: string; totals: StockTotals } | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const today = new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Addis_Ababa" }).format(new Date());
  const [from, setFrom] = useState(today.slice(0, 8) + "01");
  const [to, setTo] = useState(today);
  function preset(lastMonth: boolean) {
    const [year, month] = today.split("-").map(Number);
    const end = new Date(Date.UTC(year, month - 1, 0));
    setFrom(lastMonth ? `${end.getUTCFullYear()}-${String(end.getUTCMonth() + 1).padStart(2, "0")}-01` : today.slice(0, 8) + "01");
    setTo(lastMonth ? end.toISOString().slice(0, 10) : today);
  }

  async function runReport(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const from = String(form.get("from") ?? "");
    const to = String(form.get("to") ?? "");
    setReport(null);
    setError("");
    if (!from || !to || from > to) {
      setError("Select a start date on or before the end date.");
      return;
    }
    setBusy(true);
    try {
      const result = await createSupabaseClient().rpc("historical_coffee_stock_report", {
        p_from: from, p_to: to, p_grade: String(form.get("grade") ?? "") || null,
        p_stage: String(form.get("stage") ?? "") || null,
        p_certification: String(form.get("certification") ?? "") || null,
      });
      if (result.error || !result.data) throw new Error("The stock report could not be loaded.");
      const totals = result.data as StockTotals;
      const client = String(form.get("client") ?? "");
      const search = String(form.get("search") ?? "").trim().toLowerCase();
      const rows = totals.rows.filter(row => (!client || row.client === client) && (!search || `${row.lot_number} ${row.client} ${row.grade}`.toLowerCase().includes(search)));
      const sum = (key: keyof StockTotals["rows"][number]) => rows.reduce((total, row) => total + Number(row[key] ?? 0), 0);
      setReport({ from, to, filters: [client || "All clients", search && `Search: ${search}`, String(form.get("grade") || "All grades"), String(form.get("stage") || "All stages"), String(form.get("certification") || "All certification statuses")].filter(Boolean).join(" · "), totals: { rows, openingKg: sum("opening_kg"), openingBags: sum("opening_bags"), receivedKg: sum("received_kg"), receivedBags: sum("received_bags"), removedKg: sum("removed_kg"), removedBags: sum("removed_bags"), closingKg: sum("closing_kg"), closingBags: sum("closing_bags") } });
    } catch {
      setError("The stock report could not be loaded. Try again.");
    } finally {
      setBusy(false);
    }
  }

  const totals = report?.totals;
  return <section className="record-panel historical-stock-panel">
    <h2>Historical stock balances</h2>
    <p>See physical balances and posted movements across the stock you can access. Dates use warehouse local time.</p>
    <div className="operation-actions no-print"><button type="button" onClick={() => preset(false)}>This month</button><button type="button" onClick={() => preset(true)}>Last month</button><span>Or choose custom dates below</span></div><form className="historical-filter-grid no-print" onSubmit={runReport}>
      <label>Search<input name="search" type="search" placeholder="Lot, client or grade" /></label><label>Client<select name="client"><option value="">All clients</option>{clients.map(client => <option key={client}>{client}</option>)}</select></label><label>From <input type="date" name="from" value={from} onChange={event => setFrom(event.target.value)} required /></label>
      <label>Through <input type="date" name="to" value={to} onChange={event => setTo(event.target.value)} required /></label>
      <label>Grade<select name="grade"><option value="">All grades</option>{[1,2,3,4,5].map((grade) => <option key={grade}>Grade {grade}</option>)}<option>UG</option></select></label>
      <label>Stock stage<select name="stage"><option value="">All stages</option><option value="ARRIVAL">Unprocessed</option><option value="PROCESSED">Processed</option><option value="REJECT">Reject</option></select></label>
      <label>Certification at closing date<select name="certification"><option value="">All statuses</option><option value="CERTIFIED">Certified</option><option value="NOT_CERTIFIED">Not certified</option><option value="NOT_VERIFIED_FOR_DATE">Not verified for this date</option></select></label>
      <button className="secondary-button" disabled={busy}>{busy ? "Loading…" : "Show balances"}</button>
    </form>
    {error && <p role="alert">{error}</p>}
    {report && totals && <><ExcelExportButton report={{title:"Historical stock",filters:`${report.from} through ${report.to} · ${report.filters}`,summary:{"Opening bags":totals.openingBags,"Opening kg":totals.openingKg,"In bags":totals.receivedBags,"In kg":totals.receivedKg,"Out bags":totals.removedBags,"Out kg":totals.removedKg,"Closing bags":totals.closingBags,"Closing kg":totals.closingKg},rows:totals.rows.map(row=>({Lot:row.lot_number,Client:row.client,Grade:row.grade,Stage:row.stage,Certification:row.certification,"Opening bags":row.opening_bags,"Opening kg":row.opening_kg,"In bags":row.received_bags,"In kg":row.received_kg,"Out bags":row.removed_bags,"Out kg":row.removed_kg,"Closing bags":row.closing_bags,"Closing kg":row.closing_kg}))}} /><button className="secondary-button no-print" type="button" onClick={() => { document.body.dataset.printTarget = "stock"; try { window.print(); } finally { delete document.body.dataset.printTarget; } }}>Print / Save PDF</button><article className="print-surface stock-print-report"><h2>HAYKED GENERAL TRADING PLC — Historical stock</h2><p>{report.filters.replaceAll("_", " ")}</p><DetailTotals from={report.from} to={report.to} totals={totals} />
      <p>Certification uses the recorded certificate validity on the closing date. Grades use the receiving or processing output record.</p>
      <div className="billing-calculation-scroll"><table><caption>Stock by lot</caption><thead><tr><th>Lot / client</th><th>Grade / certification</th><th>Opening bags / kg</th><th>Closing bags / kg</th></tr></thead>
        <tbody>{totals.rows.map((row) => <tr key={row.id}><td>{row.lot_number}<br />{row.client}</td><td>{row.grade}<br />{row.certification.replaceAll("_"," ")}</td><td>{Number(row.opening_bags).toLocaleString()} / {Number(row.opening_kg).toLocaleString()}</td><td>{Number(row.closing_bags).toLocaleString()} / {Number(row.closing_kg).toLocaleString()}</td></tr>)}</tbody></table></div>
      {totals.rows.length === 0 && <p>No stock matches these dates and filters.</p>}
    </article></>}
  </section>;
}

function DetailTotals({ from, to, totals }: { from: string; to: string; totals: StockTotals }) {
  const rows = [
    ["Opening stock", totals.openingBags, totals.openingKg],
    ["Movements in", totals.receivedBags, totals.receivedKg],
    ["Movements out", totals.removedBags, totals.removedKg],
    ["Closing stock", totals.closingBags, totals.closingKg],
  ] as const;
  return <table>
    <caption>{from} through {to}</caption>
    <thead><tr><th scope="col">Stock</th><th scope="col">Bags</th><th scope="col">kg</th></tr></thead>
    <tbody>{rows.map(([label, bags, kg]) => <tr key={label}><th scope="row">{label}</th><td>{bags.toLocaleString()}</td><td>{kg.toLocaleString(undefined, { maximumFractionDigits: 3 })}</td></tr>)}</tbody>
  </table>;
}
