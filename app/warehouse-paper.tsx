import type { ReactNode } from "react";
import type { OperationContext, RecordFields, RecordValue } from "@/lib/operation-records";

const rows = (value: RecordValue | undefined): RecordFields[] => Array.isArray(value) ? value.filter((row): row is RecordFields => !!row && typeof row === "object" && !Array.isArray(row)) : [];
const record = (value: RecordValue | undefined): RecordFields => value && typeof value === "object" && !Array.isArray(value) ? value : {};
const value = (v: RecordValue | undefined) => v == null || typeof v === "object" ? "" : typeof v === "number" ? v.toLocaleString("en-GB", { maximumFractionDigits: 3 }) : String(v);
const sum = (items: RecordFields[], key: string) => items.reduce((total, row) => total + Number(row[key] ?? 0), 0);
function Field({ label, children, className = "" }: { label: string; children?: ReactNode; className?: string }) {
  return <div className={`paper-field ${className}`}><span>{label}</span><span className="paper-fill">{children}</span></div>;
}
function Header({ number, date }: { number: string; date: string }) {
  return <header className="warehouse-paper-header"><div className="paper-company-mark"><b>H</b><span>HAYKED GENERAL</span></div><div className="paper-company-name"><strong>ሀይከድ ጠቅላላ ንግድ ኃ/የተ/የግል ማህበር</strong><strong>HAYKED GENERAL TRADING PLC</strong><strong>COFFEE PROCESSING AND WAREHOUSING</strong></div><div className="paper-number"><Field label="ቀን">{date.slice(0, 10)}</Field><span>№ {number}</span></div></header>;
}
function Certifications({ schemes, other = "" }: { schemes: RecordValue | undefined; other?: string }) {
  const selected = Array.isArray(schemes) ? schemes.map(String).map(s => s.toLowerCase().replace(/[^a-z]/g, "")) : [];
  return <div className="paper-certifications">{["ORGANIC", "RFA", "C.A.F.E", "NON-CERTIFIED", "FAIR-TRADE"].map(label => <span key={label}>{label}<i className="paper-checkbox">{selected.includes(label.toLowerCase().replace(/[^a-z]/g, "")) ? "✓" : ""}</i></span>)}<Field label="Other">{other}</Field></div>;
}
function Signatures({ labels }: { labels: string[] }) {
  return <div className="paper-signatures">{labels.map(label => <div key={label}><span /><strong>{label}</strong></div>)}</div>;
}
export function usesWarehousePaper(kind: string, stage?: string) {
  return ["PROCESSING_REQUEST", "DISPATCH_ORDER", "ECX_TRANSFER"].includes(kind) || (kind === "PROCESSING_ORDER" && stage !== "completion");
}

export function WarehousePaper({ context, stage }: { context: OperationContext; stage?: string }) {
  const s = context.source, related = context.related;
  const reference = (v: RecordValue | undefined) => context.references[String(v)] ?? "";
  const lots = rows(related.paper_lots);
  const names = (key: string) => [...new Set(lots.map(lot => value(lot[key])).filter(Boolean))].join(", ");
  const isProcessing = ["PROCESSING_REQUEST", "PROCESSING_ORDER"].includes(context.recordKind);
  if (isProcessing) {
    const r = context.recordKind === "PROCESSING_REQUEST" ? s : record(related.request);
    const inputs = rows(context.recordKind === "PROCESSING_REQUEST" ? related.requested_inputs : related.inputs);
    const bagKey = context.recordKind === "PROCESSING_REQUEST" ? "requested_bags" : "input_bags";
    const kgKey = context.recordKind === "PROCESSING_REQUEST" ? "requested_kg" : "input_kg";
    const chunks = Array.from({ length: Math.max(1, Math.ceil(inputs.length / 10)) }, (_, index) => inputs.slice(index * 10, index * 10 + 10));
    return <>{chunks.map((lines, page) => <section className="warehouse-paper processing-request-paper" key={page}>
      <Header number={value(r.request_note_number ?? r.request_number ?? s.order_number)} date={value(r.request_date)} />
      <h1><span>የኤክስፖርት ቡና የማበጠር ትዕዛዝ መጠየቂያ ቅጽ</span><span>EXPORT COFFEE PROCESSING ORDER REQUESTING NOTES</span></h1>
      <Field label="1. የአስመራች ድርጅት ስም">{value(r.client_name) || reference(r.client_id)}</Field>
      <Field label="የድርጅቱ ተወካይ / ሕጋዊ ወኪል ስም">{value(r.requester_name)}</Field>
      <Field label="2. የሚመረተው ቡና መጠን">{value(r.expected_kg)}{r.expected_kg != null ? " kg" : ""}</Field>
      <Field label="3. የሚመረተው ቡና ዓይነት እና ደረጃ">{[value(r.product), value(r.expected_coffee_type), value(r.expected_grade)].filter(Boolean).join(" / ")}</Field>
      <Field label="4. የሚገባው ቡና ዝርዝር">{value(r.requested_preparation_type)}</Field>
      <table className="paper-input-table"><thead><tr><th>ተ.ቁ</th><th>የቡናው ዓይነት</th><th>ደረጃ</th><th>የጆንያ ብዛት</th><th>ኪ.ግ</th><th>የሎት ቁጥር</th><th>ምርመራ</th></tr></thead><tbody>{Array.from({ length: 10 }, (_, index) => {
        const line = lines[index], lot = line ? lots.find(lot => lot.id === line.lot_id) : undefined;
        return <tr key={index}><td>{page * 10 + index + 1}</td><td>{lot ? [value(lot.origin), lot.coffee_type === "WASHED" ? "Washed" : "Unwashed"].filter(Boolean).join(" ") : ""}</td><td>{line ? value(line.grade ?? lot?.grade) : ""}</td><td>{line ? value(line[bagKey]) : ""}</td><td>{line ? value(line[kgKey]) : ""}</td><td>{line ? reference(line.lot_id) : ""}</td><td>{line ? value(line.remark) : ""}</td></tr>;
      })}</tbody><tfoot><tr><th colSpan={3}>ድምር</th><td>{sum(lines, bagKey).toLocaleString()}</td><td>{sum(lines, kgKey).toLocaleString()}</td><td /><td /></tr></tfoot></table>
      <div className="paper-instruction-lines"><div>5. ቡናው እንዲበጠር የሚፈለገው በከለር ሶርተር <i className="paper-checkbox" /> በግራቪቲ <i className="paper-checkbox" /></div><div>6. ቡናው በማሽን እንዲበጠር <i className="paper-checkbox" /> በእጅ እንዲለቀም <i className="paper-checkbox" /></div><div>7. <Certifications schemes={r.certifications} other={value(r.other_certification)} /></div><div>8. የቡናው ዝግጅት <i className="paper-checkbox" /> <span className="paper-small-line" /> <i className="paper-checkbox" /></div><div>9. የስክሪን መጠን 13 <i className="paper-checkbox" /> 14 <i className="paper-checkbox" /> 15 <i className="paper-checkbox" /> ሌላ <i className="paper-checkbox" /></div><Field label="10. ልዩ መመሪያ">{value(r.notes)}</Field><Field label="11. የድርጅቱ ተወካይ">{value(r.requester_name)}</Field><div>12. በተጠየቀው መሠረት ቡናው እንዲዘጋጅ ተስማምተናል።</div></div>
      <div className="paper-request-signatures">{[["የቡናው ባለቤት ስም",r.requester_name],["የተቀባይ ስም",r.checker_name],["ያረጋገጠው ስም",r.approver_name],["የማሽን ኃላፊ ስም",null],["የመጋዘን ኃላፊ ስም",null],["የፈቀደው ስም",null]].map(([label, name]) => <div key={String(label)}><Field label={String(label)}>{value(name)}</Field><Field label="ፊርማ" /></div>)}</div>
    </section>)}</>;
  }
  const ecx = context.recordKind === "ECX_TRANSFER";
  const quantity = ecx ? s.sent_kg : s.quantity_kg;
  const bags = ecx ? s.sent_bags : s.bag_count;
  const date = value(ecx ? s.gate_exit_verified_at ?? s.sent_at : s.dispatch_date);
  const client = reference(s.client_id);
  const schemes = lots.length === 1 ? lots[0].certification_schemes : [];
  const coffee = [names("product"), names("origin"), [...new Set(lots.map(lot => lot.coffee_type === "WASHED" ? "Washed" : lot.coffee_type === "UNWASHED_UG" ? "Unwashed" : ""))].filter(Boolean).join(", ")].filter(Boolean).join(" / ");
  if (stage === "exit") return <section className="warehouse-paper exit-permit-paper">
    <Header number={value(s.gate_exit_number)} date={date} />
    <h1><span>የበር መውጫ</span></h1>
    <Field label="የቡናው ባለቤት ድርጅት ስም">{client}</Field>
    <Field label="የቡናው ዓይነት">{coffee}</Field>
    <div className="paper-row"><Field label="ብዛት">{value(bags)}</Field><Field label="ኪ.ግ">{value(quantity)}</Field></div>
    <Field label="የሚወስደው ምክንያት">{ecx ? "ECX transfer" : value(s.dispatch_reason)}</Field>
    <Field label="የሚወስደው መኪና ታርጋ ቁጥር">{value(s.vehicle_plate)}</Field>
    <Signatures labels={["ያዘጋጀው", "ተረካቢ", "የፈቀደው"]} />
    <footer className="paper-distribution">ኮፒ፦ ዋናው ለመውጫ ፣ 1ኛ ቅጂ ለመጋዘን ፣ 2ኛ ቅጂ ለባለቤት</footer>
  </section>;
  return <><section className="warehouse-paper dispatch-weight-paper">
    <Header number={value(ecx ? s.transfer_number : s.dispatch_number)} date={date} />
    <h1><span>የወጪ ቡና ማስረከቢያ የክብደት መግለጫ ሰነድ</span><span>DISPATCH COFFEE DELIVERING AND COFFEE WEIGHT NOTES</span></h1>
    <Field label="የቡናው ባለቤት ስም">{client}</Field>
    <div className="paper-row"><Field label="የመኪናው ሰሌዳ ቁጥር">{value(s.vehicle_plate)}</Field><Field label="ተሳቢ">{value(s.trailer_plate)}</Field></div>
    <div className="paper-row"><Field label="የቡናው ዓይነት ስም">{coffee}</Field><Field label="ደረጃ">{names("grade")}</Field><span>የታጠበ <i className="paper-checkbox">{lots.length && lots.every(lot => lot.coffee_type === "WASHED") ? "✓" : ""}</i> ያልታጠበ <i className="paper-checkbox">{lots.length && lots.every(lot => lot.coffee_type === "UNWASHED_UG") ? "✓" : ""}</i></span></div>
    <div className="paper-row"><span>የቡናው ዓይነት</span><Certifications schemes={schemes} /></div>
    <div className="paper-row"><Field label="ሰርተፊኬት ቁጥር">{names("certificate_number")}</Field><Field label="የኮንትራት ቁጥር">{value(ecx ? s.transfer_reference : s.documents_reference)}</Field><Field label="ሌላ ማጣቀሻ ሰነድ">{value(ecx ? s.departure_document_reference : s.weighbridge_reference)}</Field></div>
    <Field label="ቡናው የሚወጣበት ምክንያት">{ecx ? "ECX transfer" : value(s.dispatch_reason)}</Field>
    <div className="paper-row"><Field label="ጠቅላላ ክብደት (ኪ.ግ)">{value(s.gross_weight_kg)}</Field><Field label="የመኪና ክብደት (ኪ.ግ)">{value(s.vehicle_tare_weight_kg)}</Field><Field label="የጆንያ ክብደት (ኪ.ግ)">{value(s.empty_bag_weight_kg)}</Field></div>
    <div className="paper-row"><Field label="የጆንያ ብዛት">{value(bags)}</Field><Field label="የጆንያ ክብደት (ኪ.ግ)">{value(s.empty_bag_weight_kg)}</Field><Field label="የተጣራ የቡና ክብደት (ኪ.ግ)">{value(quantity)}</Field></div>
    <Signatures labels={["የመዝኖ / ያዘጋጀው / ስምና ፊርማ", "የተረከበው / መጋዘን ኃላፊ / ስምና ፊርማ", "የቡናው ባለቤት / ተወካይ / ስምና ፊርማ"]} />
    <footer className="paper-distribution">ስርጭት አድራሻ፦ ዋናው 1ኛ ቅጂ ለተረካቢው (የቡናው ባለቤት) 2ኛ ቅጂ ለመጋዘን ክፍል 3ኛ ቅጂ በክፍሉ ይቀራል</footer>
  </section>{rows(related.dispatch_lines).length > 1 && <section className="warehouse-paper dispatch-annex"><Header number={value(s.dispatch_number)} date={date} /><h1>Dispatch lot breakdown</h1><table><thead><tr><th>Lot</th><th>Bags</th><th>Kilograms</th></tr></thead><tbody>{rows(related.dispatch_lines).map((line, i) => <tr key={i}><td>{reference(line.lot_id)}</td><td>{value(line.bag_count)}</td><td>{value(line.quantity_kg)}</td></tr>)}</tbody></table></section>}</>;
}
