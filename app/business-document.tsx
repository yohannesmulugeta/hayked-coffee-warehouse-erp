import type { OperationContext, RecordFields, RecordValue } from "@/lib/operation-records";

const common = ["client_id", "status"];
const fields: Record<string, string[]> = {
 WAREHOUSE_RECEIPT: ["arrival_at", "agreement_id", "representative_id", "section", "vehicle_plate", "driver_name", "weighbridge_reference", "origin", "coffee_type", "grade", "crop_year", "bag_count", "gross_weight_kg", "vehicle_tare_weight_kg", "empty_bag_weight_kg", "net_weight_kg", "moisture_percent", "certification_status"],
 PROCESSING_REQUEST: ["request_date", "request_note_number", "requester_name", "checker_name", "approver_name", "requested_preparation_type", "requested_bags", "requested_kg", "grade", "product", "expected_kg", "expected_coffee_type", "expected_grade", "notes"],
 PROCESSING_ORDER: ["completion_number", "request_id", "lot_id", "started_at", "completed_at", "input_kg", "accepted_client_kg", "client_reject_kg", "hayked_byproduct_kg", "process_loss_kg"],
 DISPATCH_ORDER: ["dispatch_date", "representative_id", "destination", "dispatch_reason", "vehicle_plate", "trailer_plate", "driver_name", "weighbridge_reference", "bag_count", "quantity_kg", "notes"],
 ECX_TRANSFER: ["transfer_number", "transfer_reference", "sent_at", "destination_warehouse_id", "vehicle_plate", "driver_name", "sent_bags", "sent_kg", "gate_exit_status", "gate_exit_number"],
 INVOICE: ["issued_on", "due_on", "subtotal_etb", "tax_etb", "total_etb", "credit_etb"],
 PAYMENT: ["paid_at", "invoice_id", "payer_name", "payment_method", "financial_institution", "bank_reference", "amount_etb", "direction", "payment_note"],
 INVOICE_ADJUSTMENT: ["invoice_id", "adjustment_date", "amount_etb", "reason"],
 LABOUR: ["work_date", "activity", "lot_id", "worker_count", "quantity", "unit_label", "total_cost_etb", "client_charge_etb", "note"],
 SERVICE: ["requested_on", "completed_on", "description", "processing_order_id", "actual_quantity", "unit_label", "billing_disposition", "billing_reason"],
 OWNERSHIP_TRANSFER: ["transfer_date", "source_client_id", "destination_client_id", "source_lot_id", "quantity_kg", "bag_count", "reason"],
 TRANSFORM_JOB: ["job_date", "completed_on", "job_type", "description", "input_kg", "output_kg", "reason"],
 STORAGE_RENT: ["lot_id", "storage_category", "charge_start_on", "billed_through_on", "tariff_version", "bag_weight_kg", "note"],
};
const columnLabels: Record<string,string> = { client_id:"Client", section:"Warehouse", arrival_at:"Received on", bag_count:"Bags", input_bags:"Bags", input_kg:"Input kg", net_weight_kg:"Net coffee kg", quantity_kg:"kg", coffee_weight_kg:"kg", child_lot_id:"Output lot", lot_id:"Lot", category:"Output category", warehouse_section:"Warehouse", amount_etb:"Amount ETB", rate_etb:"Rate ETB", unit_price:"Unit price", tax_etb:"Tax ETB", total_etb:"Total ETB" };
const label = (key:string) => columnLabels[key] ?? key.replace(/_id$/, "").replaceAll("_", " ").replace(/^./, c => c.toUpperCase());
export function documentText(key:string, value:RecordValue | undefined, references:Record<string,string>):string {
 if (value == null || value === "" || typeof value === "object") return "";
 if (typeof value === "number") return value.toLocaleString("en-GB", {maximumFractionDigits:3});
 if (typeof value === "boolean") return value ? "Yes" : "No";
 if (references[value]) return references[value];
 if (key.endsWith("_id") || /^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(value)) return "";
 if (/^\d{4}-\d\d-\d\dT/.test(value)) return new Date(value).toLocaleString("en-GB", {timeZone:"Africa/Addis_Ababa"});
 return value.replaceAll("_", " ");
}
export function BusinessDocument({context, stage}:{context:OperationContext;stage?:string}) {
 const render = (key:string, row:RecordFields) => documentText(key,row[key],context.references);
 const keys = [...common,...(fields[context.recordKind] ?? [])].filter(key => stage !== "intake" || !["completed_at","accepted_client_kg","client_reject_kg","hayked_byproduct_kg","process_loss_kg"].includes(key));
 const tables: [string,string,string[]][] = [];
 if (context.recordKind === "PROCESSING_REQUEST") tables.push(["requested_inputs","Requested input lots",["lot_id","requested_bags","requested_kg"]]);
 if (context.recordKind === "PROCESSING_ORDER") { tables.push(["inputs","Input lots",["lot_id","input_bags","input_kg"]]); if(stage !== "intake") tables.push(["outputs","Outputs and reconciliation",["category","grade","child_lot_id","bag_count","quantity_kg","warehouse_section"]]); }
 if (context.recordKind === "DISPATCH_ORDER") tables.push(["dispatch_lines","Dispatch quantities",["lot_id","bag_count","quantity_kg"]]);
 if (context.recordKind === "INVOICE") tables.push(["line_snapshot","Invoice items",["description","quantity","rate_etb","amount_etb"]]);
 return <div className="business-document"><dl className="business-document-details">{keys.map(key => { const text=render(key,context.source); return text ? <div key={key}><dt>{label(key)}</dt><dd>{text}</dd></div> : null; })}</dl>
 {tables.map(([key,title,columns]) => { const value=context.related[key] ?? context.source[key]; const rows=Array.isArray(value) ? value.filter((row):row is RecordFields => typeof row === "object" && row !== null && !Array.isArray(row)) : []; const visible=columns.filter(column => rows.some(row => render(column,row))); return rows.length && visible.length ? <section key={key}><h3>{title}</h3><table><thead><tr>{visible.map(column => <th key={column}>{label(column)}</th>)}</tr></thead><tbody>{rows.map((row,index) => <tr key={index}>{visible.map(column => <td key={column}>{render(column,row) || "—"}</td>)}</tr>)}</tbody></table></section> : null; })}
 </div>;
}
