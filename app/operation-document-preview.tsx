"use client";

import Image from "next/image";
import Link from "next/link";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { getBusinessDocumentUrl } from "@/lib/erp-data";
import type { OperationContext } from "@/lib/operation-records";

export function OperationDocumentPreview({ context, printable, children }: {
  context: OperationContext; printable: boolean; children: ReactNode;
}) {
  const [tab, setTab] = useState<"paper" | "files">("paper");
  const [selectedId, setSelectedId] = useState("");
  const [fileState, setFileState] = useState<{ id: string; url?: string; error?: string }>({ id: "" });
  const [retry, setRetry] = useState(0);
  const [zoom, setZoom] = useState<number | null>(null);
  const [paperSize, setPaperSize] = useState({ width: 718, height: 1060 });
  const [availableWidth, setAvailableWidth] = useState(718);
  const viewportRef = useRef<HTMLDivElement>(null);
  const paperRef = useRef<HTMLDivElement>(null);
  const documents = [...context.documents].sort((a, b) => b.created_at.localeCompare(a.created_at) || b.version - a.version);
  const selectedFile = documents.find(file => file.id === selectedId) ?? documents[0];
  const selectedPath = selectedFile?.object_path;
  const selectedFileId = selectedFile?.id;
  const scale = zoom ?? Math.min(1, availableWidth / paperSize.width);

  useEffect(() => {
    const viewport = viewportRef.current, paper = paperRef.current;
    if (!viewport || !paper) return;
    const observer = new ResizeObserver(() => {
      if (viewport.clientWidth > 0) setAvailableWidth(Math.max(1, viewport.clientWidth - 32));
      if (paper.offsetHeight > 0) setPaperSize({ width: paper.offsetWidth, height: paper.offsetHeight });
    });
    observer.observe(viewport); observer.observe(paper);
    return () => observer.disconnect();
  }, []);

  useEffect(() => {
    if (tab !== "files" || !selectedPath || !selectedFileId) return;
    let active = true;
    void getBusinessDocumentUrl(selectedPath).then(url => {
      if (active) setFileState({ id: selectedFileId, url });
    }).catch(error => {
      if (active) setFileState({ id: selectedFileId, error: error instanceof Error ? error.message : "The file could not be loaded." });
    });
    return () => { active = false; };
  }, [tab, selectedPath, selectedFileId, retry]);

  const currentFile = fileState.id === selectedFileId ? fileState : null;
  const dispatch = ["DISPATCH_ORDER", "ECX_TRANSFER"].includes(context.recordKind);
  return <section className="operation-preview-pane" aria-label="Document preview">
    <div className="operation-preview-toolbar no-print">
      <div className="operation-preview-tabs" role="tablist" aria-label="Preview source">
        <button id="paper-preview-tab" role="tab" type="button" aria-selected={tab === "paper"} aria-controls="paper-preview-panel" onClick={() => setTab("paper")}>Printable form</button>
        <button id="files-preview-tab" role="tab" type="button" aria-selected={tab === "files"} aria-controls="files-preview-panel" onClick={() => setTab("files")}>Attached files ({documents.length})</button>
      </div>
      {tab === "paper" && <div className="operation-preview-controls">
        <label>Zoom<select aria-label="Paper zoom" value={zoom ?? "fit"} onChange={event => setZoom(event.target.value === "fit" ? null : Number(event.target.value))}>
          <option value="fit">Fit width</option><option value="0.5">50%</option><option value="0.75">75%</option><option value="1">100%</option><option value="1.25">125%</option>
        </select></label>
        {printable && <><button className="secondary-button" type="button" onClick={() => window.print()}>Print form</button><button className="primary-button" type="button" onClick={() => window.print()}>Save PDF</button></>}
      </div>}
      {dispatch && tab === "paper" && <div className="operation-preview-form-links"><Link href={`/records/${context.kind}/${context.id}`}>Delivery / weight note</Link><Link href={`/records/${context.kind}/${context.id}?document=exit`}>Exit permit</Link></div>}
      {tab === "paper" && !printable && <p>Preview only. Printing becomes available after the required approval or exit verification.</p>}
    </div>
    <div id="paper-preview-panel" role="tabpanel" aria-labelledby="paper-preview-tab" hidden={tab !== "paper"} ref={viewportRef} className={`operation-paper-viewport ${!printable ? "no-print" : ""}`}>
      <div className="operation-paper-scale-frame" style={{ width: paperSize.width * scale, height: paperSize.height * scale }}>
        <div ref={paperRef} className="operation-paper-scale-content" style={{ transform: `scale(${scale})` }}>
          {children}
        </div>
      </div>
    </div>
    <div id="files-preview-panel" role="tabpanel" aria-labelledby="files-preview-tab" hidden={tab !== "files"} className="operation-attachment-panel no-print">
      {selectedFile ? <>
        <div className="operation-attachment-controls"><label>Supporting file<select value={selectedFile.id} onChange={event => setSelectedId(event.target.value)}>{documents.map(file => <option key={file.id} value={file.id}>{file.file_name} — version {file.version}</option>)}</select></label>
          {currentFile?.url && <a className="secondary-button" href={currentFile.url} target="_blank" rel="noopener noreferrer">Open original</a>}
        </div>
        {currentFile?.error ? <div className="operation-preview-empty"><p role="alert">{currentFile.error}</p><button type="button" className="secondary-button" onClick={() => { setFileState({ id: "" }); setRetry(value => value + 1); }}>Retry file</button></div>
          : !currentFile?.url ? <p className="operation-preview-empty" role="status">Loading supporting file…</p>
          : /\.pdf$/i.test(selectedFile.file_name) ? <iframe title={selectedFile.file_name} src={currentFile.url} className="operation-attachment-pdf" />
          : /\.(png|jpe?g|webp|gif)$/i.test(selectedFile.file_name) ? <div className="operation-attachment-image"><Image src={currentFile.url} alt={selectedFile.file_name} width={1000} height={1400} unoptimized /></div>
          : <p className="operation-preview-empty">This file cannot be previewed here. Choose “Open original” to view or download it.</p>}
      </> : <div className="operation-preview-empty"><strong>No supporting files attached</strong><p>The printable form is available in the next tab.</p></div>}
    </div>
  </section>;
}
