import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.121.0";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
const safeText=(v:unknown,max:number)=>String(v??"").trim().slice(0,max);
function publicProfile(business:any,staff:any){
  const sessions=Array.isArray(staff.dutySessions)?staff.dutySessions:[];
  const completed=sessions.filter((x:any)=>Number(x.end)>0);
  const baseHours=completed.reduce((n:number,x:any)=>n+Math.max(0,Number(x.end)-Number(x.start||0))/3600000,0);
  const rate=Number(staff.hourlyRate||0);
  const basePaid=(Array.isArray(staff.salaryPayments)?staff.salaryPayments:[]).reduce((n:number,x:any)=>n+Number(x.amount||0),0);
  const active=sessions.find((x:any)=>!Number(x.end));
  return {id:staff.id,name:staff.name,phone:staff.phone||"",business:business.name||"",hourlyRate:rate,duty:!!staff.duty,dutyStartedAt:Number(active?.start||staff.dutyStartedAt||0),baseHours:Number(baseHours.toFixed(2)),baseEarned:Number((baseHours*rate).toFixed(2)),basePaid:Number(basePaid.toFixed(2)),photo:staff.photo||""};
}
function publicJobs(business:any,staff:any){
  return (business.orders||[]).filter((o:any)=>o.porter===staff.name||o.porterId===staff.id)
    .slice(-100).map((o:any)=>({id:o.id,customer:String(o.customerName||"Customer").slice(0,60),phone:String(o.customerPhone||"").slice(0,24),address:String(o.customerAddress||"").slice(0,160),status:String(o.status||"ASSIGNED"),total:Number(o.total||0)}));
}
Deno.serve(async(req:Request)=>{
  if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
  if(req.method!=="POST")return reply({error:"Method not allowed"},405);
  try{
    const body=await req.json(),action=safeText(body?.action,12),businessId=safeText(body?.business_id,80),staffId=safeText(body?.staff_id,100),token=safeText(body?.portal_token,160);
    if(!businessId||!staffId||token.length<24)return reply({error:"Invalid delivery link."},400);
    const url=Deno.env.get("SUPABASE_URL"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if(!url||!service)return reply({error:"Service unavailable."},503);
    const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
    if(action==="load"){
      const {data:row,error}=await admin.from("business_state").select("state").eq("business_id",businessId).maybeSingle();
      if(error)throw error;const business=row?.state?.business;if(!business)return reply({error:"Business data unavailable."},404);
      const staff=(business.deliveryStaff||[]).find((x:any)=>x.id===staffId);
      if(!staff||staff.portalToken!==token)return reply({error:"This delivery link is invalid or has been reset."},403);
      return reply({profile:publicProfile(business,staff),jobs:publicJobs(business,staff),messages:(staff.messages||[]).slice(-100),dutySessions:staff.dutySessions||[],salaryPayments:staff.salaryPayments||[]});
    }
    if(action!=="save")return reply({error:"Invalid action."},400);
    const incomingJobs=Array.isArray(body?.jobs)?body.jobs.slice(0,100):[];
    const incomingMessages=Array.isArray(body?.messages)?body.messages.slice(-100):[];
    for(let attempt=0;attempt<4;attempt++){
      const {data:row,error:readError}=await admin.from("business_state").select("state,revision").eq("business_id",businessId).maybeSingle();
      if(readError)throw readError;const current=row?.state?.business;if(!current)return reply({error:"Business data unavailable."},404);
      const next=structuredClone(row.state),business=next.business;
      const staff=(business.deliveryStaff||[]).find((x:any)=>x.id===staffId);
      if(!staff||staff.portalToken!==token)return reply({error:"This delivery link is invalid or has been reset."},403);
      const rank:Record<string,number>={NEW:0,ASSIGNED:1,"PICKED UP":2,DELIVERED:3};
      const allowed=new Set(["ASSIGNED","PICKED UP","DELIVERED"]);
      for(const incoming of incomingJobs){
        const id=safeText(incoming?.id,100),requested=safeText(incoming?.status,24).toUpperCase();
        if(!id||!allowed.has(requested))continue;
        const order=(business.orders||[]).find((o:any)=>String(o.id)===id);
        if(!order||(order.porter!==staff.name&&order.porterId!==staff.id))continue;
        const currentStatus=String(order.status||"NEW").toUpperCase();
        if((rank[requested]??0)>(rank[currentStatus]??0)){
          order.status=requested;order.updatedAt=new Date().toISOString();
          const marketplaceOrderId=safeText(order.marketplaceOrderId,80);
          if(marketplaceOrderId){
            const deliveryStatus=requested==="PICKED UP"?"PICKED_UP":requested;
            const {error:marketplaceUpdateError}=await admin.from("marketplace_orders")
              .update({status:requested,delivery_status:deliveryStatus})
              .eq("id",marketplaceOrderId).eq("business_id",businessId);
            if(marketplaceUpdateError)throw marketplaceUpdateError;
          }
        }
      }
      const existing=Array.isArray(staff.messages)?staff.messages:[];
      const clean=incomingMessages.map((m:any)=>({from:"delivery",text:safeText(m?.text,500),time:safeText(m?.time,64)})).filter((m:any)=>m.text);
      const merged=new Map<string,any>();
      for(const m of [...existing,...clean])merged.set(String(m.time||"")+"|"+String(m.text||""),m);
      staff.messages=[...merged.values()].slice(-100);
      const revision=Number(row.revision||0),nextRevision=revision+1;
      const {data:updated,error:updateError}=await admin.from("business_state")
        .update({state:next,revision:nextRevision,updated_by:null,updated_at:new Date().toISOString()})
        .eq("business_id",businessId).eq("revision",revision).select("revision").maybeSingle();
      if(updateError)throw updateError;
      if(updated)return reply({success:true,revision:updated.revision});
    }
    return reply({error:"Business data changed on another device. Reopen the delivery link and retry."},409);
  }catch(_error){return reply({error:"Delivery sync failed. Please retry when online."},500);}
});