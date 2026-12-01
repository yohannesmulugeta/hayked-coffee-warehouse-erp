export type ExcelCell = string | number | boolean | null;
export type ExcelReport = { title:string; filters?:string; summary?:Record<string,ExcelCell>; rows:Record<string,ExcelCell>[] };
export function validateExcelReport(value:unknown): value is ExcelReport {
 if (!value || typeof value !== "object") return false;
 const report=value as ExcelReport;
 const validCell=(cell:unknown) => cell === null || typeof cell === "boolean" || (typeof cell === "number" && Number.isFinite(cell)) || (typeof cell === "string" && cell.length<=32767);
 return typeof report.title === "string" && report.title.length>0 && report.title.length<=160 && (report.filters===undefined || (typeof report.filters==="string" && report.filters.length<=4000)) && Array.isArray(report.rows) && report.rows.length<=25000 && report.rows.every(row => row && typeof row === "object" && !Array.isArray(row) && Object.keys(row).length<=60 && Object.entries(row).every(([key,cell]) => key.length<=160 && validCell(cell))) && (report.summary===undefined || (report.summary && !Array.isArray(report.summary) && typeof report.summary === "object" && Object.entries(report.summary).length<=100 && Object.entries(report.summary).every(([key,cell]) => key.length<=160 && validCell(cell)))) === true;
}

export function reportCell(column:string,value:string,locale?:string):ExcelCell {
 if(!/bags|kg|amount|rate|total|balance|debit|credit|checks|awaiting|rejected/i.test(column)) return value;
 const parts=new Intl.NumberFormat(locale).formatToParts(12345.6);
 const group=parts.find(part=>part.type==="group")?.value ?? ",";
 const decimal=parts.find(part=>part.type==="decimal")?.value ?? ".";
 const normalized=value.replace(/^ETB\s*/i,"").split(group).join("").replace(decimal,".").trim();
 return /^-?\d+(\.\d+)?$/.test(normalized) && Number.isFinite(Number(normalized)) ? Number(normalized) : value;
}
