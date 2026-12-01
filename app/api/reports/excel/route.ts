import { createClient } from "@supabase/supabase-js";
import { validateExcelReport } from "@/lib/excel-export";
import { buildExcelWorkbook } from "@/lib/excel-workbook";
export const runtime="nodejs";
export async function POST(request:Request) {
 const token=request.headers.get("authorization")?.replace(/^Bearer\s+/i,"");
 const url=process.env.NEXT_PUBLIC_SUPABASE_URL; const key=process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;
 if(!url || !key) return Response.json({error:"Export is not configured."},{status:503});
 if(!token) return Response.json({error:"Sign in to export reports."},{status:401});
 const db=createClient(url,key,{auth:{persistSession:false,autoRefreshToken:false},global:{headers:{Authorization:`Bearer ${token}`}}});
 const {data,error}=await db.auth.getUser(token); if(error || !data.user) return Response.json({error:"Sign in again to export."},{status:401});
 const profile=await db.from("profiles").select("active").eq("id",data.user.id).maybeSingle();
 if(profile.error || !profile.data?.active) return Response.json({error:"An active staff account is required."},{status:403});
 try {
 const body=await request.text(); if(body.length>8000000) return Response.json({error:"Export is too large. Narrow the filters."},{status:413});
 const report:unknown=JSON.parse(body); if(!validateExcelReport(report)) return Response.json({error:"Invalid report or export limit exceeded. Narrow the filters."},{status:400});
 const bytes=await buildExcelWorkbook(report);
 return new Response(new Uint8Array(bytes),{headers:{"Content-Type":"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet","Content-Disposition":'attachment; filename="hayked-report.xlsx"',"Cache-Control":"no-store"}});
 } catch { return Response.json({error:"The Excel file could not be created. Try again."},{status:500}); }
}
