import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import ts from "typescript";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";

async function component(file, replacements = []) {
  let code = ts.transpileModule(readFileSync(new URL(file, import.meta.url), "utf8"), {
    compilerOptions: { jsx: ts.JsxEmit.ReactJSX, module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
  }).outputText.replaceAll('"react/jsx-runtime"', JSON.stringify(import.meta.resolve("react/jsx-runtime")))
    .replaceAll('"react"', JSON.stringify(import.meta.resolve("react")));
  for (const [from, to] of replacements) code = code.replace(from, to);
  return import(`data:text/javascript;base64,${Buffer.from(code).toString("base64")}`);
}
const { OperationDocumentPreview } = await component("../app/operation-document-preview.tsx", [
  ['import Image from "next/image";', 'const Image = () => null;'],
  ['import Link from "next/link";', 'const Link = () => null;'],
  ['import { getBusinessDocumentUrl } from "@/lib/erp-data";', 'const getBusinessDocumentUrl = () => { throw Error("Unexpected file request while rendering"); };'],
]);
const { BusinessDocument } = await component("../app/business-document.tsx");
const context = { kind: "PROCESSING_REQUEST", recordKind: "PROCESSING_REQUEST", id: "request", documents: [], source: {}, related: {}, references: {} };
const preview = (printable, documents = []) => renderToStaticMarkup(React.createElement(OperationDocumentPreview, { context: { ...context, documents }, printable }, React.createElement("article", { className: "print-surface" }, "Saved paper copy")));

test("pending review keeps the paper preview without exposing final print controls", () => {
  const html = preview(false);
  assert.match(html, /Saved paper copy/);
  assert.match(html, /Preview only/);
  assert.doesNotMatch(html, />Print form<|>Save PDF</);
});
test("approved paper offers print and PDF while retaining an independent attachment pane", () => {
  const html = preview(true);
  assert.match(html, />Print form</);
  assert.match(html, />Save PDF</);
  assert.match(html, /No supporting files attached/);
  assert.match(html, /id="files-preview-panel"[^>]*hidden/);
});
test("file selector defaults to the newest saved attachment version", () => {
  const documents = [
    { id: "old", file_name: "instruction.pdf", version: 1, created_at: "2026-11-29", object_path: "old" },
    { id: "new", file_name: "instruction.pdf", version: 2, created_at: "2026-11-30", object_path: "new" },
  ];
  const html = preview(true, documents);
  assert.match(html, /value="new" selected=""/);
  assert.ok(html.indexOf('value="new"') < html.indexOf('value="old"'));
});
test("review details show expected production separately from the requested input quantity", () => {
  const html = renderToStaticMarkup(React.createElement(BusinessDocument, { context: { ...context, source: {
    requested_kg: 1200, expected_kg: 1170, expected_coffee_type: "Washed Guji", expected_grade: "Grade 2", requester_name: "Client representative", requested_preparation_type: "Export preparation",
  } } }));
  assert.match(html, />1,200</); assert.match(html, />1,170</);
  assert.match(html, /Washed Guji/); assert.match(html, /Grade 2/);
  assert.match(html, /Client representative/); assert.match(html, /Export preparation/);
});
