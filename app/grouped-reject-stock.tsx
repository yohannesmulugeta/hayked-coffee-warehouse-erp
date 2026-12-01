import type { CoffeeLot } from "./grn-workflow";

export function GroupedRejectStock({ lots, onOpen }: { lots: CoffeeLot[]; onOpen: (lot: CoffeeLot) => void }) {
  const groups = new Map<string, CoffeeLot[]>();
  lots.filter(lot => lot.lotCategory === "CLIENT_REJECT" && lot.ownershipType !== "HAYKED").forEach(lot => {
    const key = lot.clientDatabaseId ?? lot.client;
    groups.set(key, [...(groups.get(key) ?? []), lot]);
  });
  if (!groups.size) return null;
  return <section className="reject-stock-summary no-print"><h2>Client reject stock</h2>{[...groups].map(([key, entries]) => <details key={key}>
    <summary><strong>{entries[0].client}</strong><span>{entries.reduce((sum, lot) => sum + lot.bags, 0).toLocaleString()} bags</span><span>{entries.reduce((sum, lot) => sum + lot.weightKg, 0).toLocaleString()} kg</span></summary>
    <table><thead><tr><th>Type</th><th>Lot</th><th>Bags</th><th>Kilograms</th><th /></tr></thead><tbody>{entries.map(lot => <tr key={lot.databaseId ?? lot.lotNumber}><td>{lot.grade}</td><td>{lot.lotNumber}</td><td>{lot.bags}</td><td>{lot.weightKg.toLocaleString()}</td><td><button className="link-button" type="button" onClick={() => onOpen(lot)}>Details</button></td></tr>)}</tbody></table>
  </details>)}</section>;
}
