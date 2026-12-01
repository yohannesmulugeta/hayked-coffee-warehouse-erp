import ExcelJS from "exceljs";
import type { ExcelCell, ExcelReport } from "./excel-export.ts";

export async function buildExcelWorkbook(report:ExcelReport) {
 const book=new ExcelJS.Workbook(); book.creator="Hayked Coffee ERP"; book.created=new Date();
 const summary=book.addWorksheet("Summary");
 summary.columns=[{header:"Report",key:"label",width:36},{header:"Value",key:"value",width:65}];
 summary.addRows([["Company","HAYKED GENERAL TRADING PLC"],["Title",report.title],["Exported at (Addis Ababa)",new Date().toLocaleString("en-GB",{timeZone:"Africa/Addis_Ababa"})],["Filters",report.filters || "All accessible records"],["Detail rows",report.rows.length],...Object.entries(report.summary ?? {})]);
 for(const header of new Set(report.rows.flatMap(row=>Object.keys(row)))) {
   if(!report.summary && /bags|kg|ETB/i.test(header) && !/price|rate/i.test(header) && report.rows.some(row=>typeof row[header] === "number")) summary.addRow([`Total · ${header}`,report.rows.reduce((sum,row)=>sum+(typeof row[header] === "number" ? row[header] as number : 0),0)]);
 }
 const sheet=book.addWorksheet("Details");
 const headers=[...new Set(report.rows.flatMap(row=>Object.keys(row)))];
 sheet.columns=headers.map(header=>({header,key:header,width:Math.min(48,Math.max(18,header.length+3))}));
 const safeValue=(value:ExcelCell | undefined) => {
   if (typeof value === "string" && /^\d{4}-\d{2}-\d{2}$/.test(value)) { const date=new Date(value+"T00:00:00Z"); if(!Number.isNaN(date.getTime())) return date; }
   // Explicit strings are never interpreted as formulas by ExcelJS.
   return value ?? null;
 };
 for(const row of report.rows) sheet.addRow(headers.map(header=>safeValue(row[header])));
 if(headers.length) sheet.autoFilter={from:{row:1,column:1},to:{row:Math.max(1,sheet.rowCount),column:headers.length}};
 for(const page of [summary,sheet]) {
   page.views=[{state:"frozen",ySplit:1}]; page.getRow(1).font={bold:true,color:{argb:"FFFFFFFF"}}; page.getRow(1).fill={type:"pattern",pattern:"solid",fgColor:{argb:"FF087F8C"}}; page.getRow(1).height=26;
   page.eachRow((row,index)=>{ if(index>1) row.eachCell(cell=>{ if(cell.value instanceof Date) cell.numFmt="yyyy-mm-dd"; else if(typeof cell.value === "number") cell.numFmt=Number.isInteger(cell.value)?"#,##0":"#,##0.00#"; cell.alignment={vertical:"top",wrapText:true}; }); });
 }
 return book.xlsx.writeBuffer();
}
