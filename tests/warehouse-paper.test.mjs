import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import ts from "typescript";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";

const compiled = ts.transpileModule(readFileSync(new URL("../app/warehouse-paper.tsx", import.meta.url), "utf8"), {
  compilerOptions: { jsx: ts.JsxEmit.ReactJSX, module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
}).outputText.replaceAll('"react/jsx-runtime"', JSON.stringify(import.meta.resolve("react/jsx-runtime")));
const { WarehousePaper } = await import(`data:text/javascript;base64,${Buffer.from(compiled).toString("base64")}`);
const context = { recordKind:"DISPATCH_ORDER",source:{dispatch_number:"DISPATCH-001",gate_exit_number:"EXIT-001",client_id:"client-1",quantity_kg:540,bag_count:9,vehicle_plate:"AA-123",dispatch_date:"2026-11-30"},related:{paper_lots:[{id:"lot-1",coffee_type:"WASHED",quantity_kg:0,bag_count:0,origin:"Guji",grade:"Grade 2"}]},references:{"client-1":"Client <script>bad()</script>","lot-1":"LOT-ONE","lot-2":"LOT-TWO"} };
const render = (c, stage) => renderToStaticMarkup(React.createElement(WarehousePaper,{context:c,stage}));
test("dispatch papers use posted quantities even after source stock is depleted", () => {
  const html=render(context);
  assert.match(html,/DISPATCH COFFEE DELIVERING AND COFFEE WEIGHT NOTES/);
  assert.match(html,/>540<\/span>/);
  assert.match(html,/>9<\/span>/);
  assert.match(html,/Client &lt;script&gt;bad\(\)&lt;\/script&gt;/);
  assert.doesNotMatch(html,/<script>/);
});
test("ECX delivery and exit use departure quantities and the separately numbered exit paper", () => {
  const ecx={...context,recordKind:"ECX_TRANSFER",source:{...context.source,transfer_number:"ECX-001",sent_kg:540,sent_bags:9,received_kg:535,gate_exit_number:"EXIT-002"}};
  assert.match(render(ecx),/ECX-001/);
  assert.match(render(ecx,"exit"),/EXIT-002/);
  assert.match(render(ecx,"exit"),/>540<\/span>/);
  assert.doesNotMatch(render(ecx,"exit"),/>535<\/span>/);
});
test("multi-lot dispatch preserves every line on a separate attachment", () => {
  const html=render({...context,related:{...context.related,dispatch_lines:[{lot_id:"lot-1",quantity_kg:300,bag_count:5},{lot_id:"lot-2",quantity_kg:240,bag_count:4}]}});
  assert.match(html,/Dispatch lot breakdown/);
  assert.match(html,/LOT-ONE/);assert.match(html,/LOT-TWO/);
  assert.match(html,/>300<\/td>/);assert.match(html,/>240<\/td>/);
});
test("processing request continuation keeps all input lines and separate expected production", () => {
  const requested_inputs=Array.from({length:11},(_,i)=>({lot_id:`lot-${i}`,requested_bags:1,requested_kg:60,grade:"Grade 2"}));
  const refs=Object.fromEntries(requested_inputs.map(row=>[row.lot_id,row.lot_id]));
  const html=render({...context,recordKind:"PROCESSING_REQUEST",source:{client_name:"Client",expected_kg:630,expected_coffee_type:"Washed Guji",expected_grade:"Grade 2",product:"Export coffee"},related:{requested_inputs},references:refs});
  assert.equal((html.match(/processing-request-paper/g)||[]).length,2);
  for(let i=0;i<11;i++)assert.ok(html.includes(`lot-${i}<`));
  assert.match(html,/630/);assert.match(html,/Washed Guji/);
});
