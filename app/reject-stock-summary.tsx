"use client";
import Link from "next/link";
import type { ProcessingData } from "@/lib/erp-data";
import { operationUrl } from "@/lib/operation-records";

export function RejectStockSummary({ data }: { data: ProcessingData }) {
  const clients = data.clients.map(client => ({ client, lots: data.lots.filter(lot => lot.client_id === client.id && lot.lot_category === "CLIENT_REJECT" && lot.ownership_type === "CLIENT" && Number(lot.quantity_kg) > 0) })).filter(group => group.lots.length);
  return <section className="reject-stock-summary"><h2>Client reject stock</h2><p>One balance per client. Open a balance to see its types and source lots.</p>
    {clients.length === 0 && <p>No client rejects in stock.</p>}
    {clients.map(({ client, lots }) => <details key={client.id}><summary><strong>{client.legal_name}</strong><span>{lots.reduce((sum, lot) => sum + lot.bag_count, 0).toLocaleString()} bags</span><span>{lots.reduce((sum, lot) => sum + Number(lot.quantity_kg), 0).toLocaleString()} kg</span></summary>
      <table><thead><tr><th>Type</th><th>Source lot</th><th>Bags</th><th>Kilograms</th></tr></thead><tbody>{lots.map(lot => {
        const output = data.outputs.find(output => output.child_lot_id === lot.id);
        return <tr key={lot.id}><td>{output?.grade ?? "See source record"}</td><td><Link href={operationUrl("LOT", lot.id)}>{lot.lot_number}</Link></td><td>{lot.bag_count}</td><td>{Number(lot.quantity_kg).toLocaleString()}</td></tr>;
      })}</tbody></table>
    </details>)}
  </section>;
}
