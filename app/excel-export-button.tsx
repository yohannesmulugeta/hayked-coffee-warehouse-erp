"use client";
import { useState } from "react";
import { createSupabaseClient } from "@/lib/supabase/client";
import type { ExcelReport } from "@/lib/excel-export";
export function ExcelExportButton({report,disabled=false}:{report:ExcelReport;disabled?:boolean}) {
 const [busy,setBusy]=useState(false); const [error,setError]=useState("");
 async function download(){ if(busy)return;setBusy(true);setError("");try{
 const session=await createSupabaseClient().auth.getSession(); const token=session.data.session?.access_token;
 if(!token)throw new Error("Sign in to export.");
 const result=await fetch("/api/reports/excel",{method:"POST",headers:{"Content-Type":"application/json",Authorization:`Bearer ${token}`},body:JSON.stringify(report)});
 if(!result.ok)throw new Error((await result.json()).error || "Export failed.");
 const url=URL.createObjectURL(await result.blob());const link=document.createElement("a");link.href=url;link.download=report.title.replace(/[^a-z0-9-]/gi,"-").toLowerCase()+".xlsx";document.body.appendChild(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
 }catch(e){setError(e instanceof Error?e.message:"Export failed.");}finally{setBusy(false);}}
 return <span className="no-print"><button className="secondary-button" type="button" disabled={busy||disabled} onClick={()=>void download()}>{busy?"Exporting…":"Export Excel"}</button>{error&&<span role="alert">{error}</span>}</span>;
}
