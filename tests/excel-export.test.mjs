import assert from "node:assert/strict";
import test from "node:test";
import ExcelJS from "exceljs";
import { buildExcelWorkbook } from "../lib/excel-workbook.ts";
import { validateExcelReport, reportCell } from "../lib/excel-export.ts";
test("Excel preserves typed amounts, dates and literal formula text",async()=>{
 const report={title:"Stock",filters:"Grade 1",summary:{"Closing kg":10.5},rows:[{Client:"=HYPERLINK(1)",Date:"2026-11-21",Bags:2,"Weight kg":10.5}]};
 assert.equal(validateExcelReport(report),true);
 const bytes=await buildExcelWorkbook(report); const book=new ExcelJS.Workbook();await book.xlsx.load(bytes);
 assert.deepEqual(book.worksheets.map(sheet=>sheet.name),["Summary","Details"]);
 const sheet=book.getWorksheet("Details");assert.equal(sheet.getCell("A2").value,"=HYPERLINK(1)");assert.ok(sheet.getCell("B2").value instanceof Date);assert.equal(sheet.getCell("C2").value,2);assert.equal(sheet.getCell("D2").value,10.5);assert.equal(sheet.views[0].ySplit,1);assert.ok(sheet.autoFilter);
});
test("invalid and oversized report values are rejected",()=>{
 for(const rows of [[{Amount:Infinity}],[{Amount:{formula:"1+1"}}],Array(25001).fill({})]) assert.equal(validateExcelReport({title:"Invalid",rows}),false);
 assert.equal(validateExcelReport({title:"Empty report",rows:[]}),true);
});

test("report amounts respect the display locale",()=>{assert.equal(reportCell("Amount","ETB 1,234.56","en-US"),1234.56);assert.equal(reportCell("Amount","ETB 1.234,56","de-DE"),1234.56);assert.equal(reportCell("Client","00123"),"00123");});
