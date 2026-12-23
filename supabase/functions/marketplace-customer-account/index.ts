import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.121.0";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 try{
  const url=Deno.env.get("SUPABASE_URL"),service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),anon=Deno.env.get("SUPABASE_ANON_KEY"),authorization=req.headers.get("Authorization")||"";
  if(!url||!service||!anon||!authorization.startsWith("Bearer "))return reply({error:"Unauthorized"},401);
  const auth=createClient(url,anon,{global:{headers:{Authorization:authorization}},auth:{persistSession:false,autoRefreshToken:false}});
  const {data:u,error:ue}=await auth.auth.getUser();if(ue||!u.user)return reply({error:"Unauthorized"},401);
  const b=await req.json(),businessId=String(b?.business_id||""),name=String(b?.full_name||"").trim(),username=String(b?.username||"").trim().toLowerCase(),phone=String(b?.phone||"").replace(/[^0-9+]/g,""),password=String(b?.password||"");
  if(!businessId||name.length<2||name.length>100||!/^[a-z0-9._-]{3,40}$/.test(username)||phone.length<7||phone.length>20||password.length<8||password.length>128)return reply({error:"Enter valid customer details. Password must be at least 8 characters."},400);
  const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
  const {data:m}=await admin.from("business_memberships").select("role").eq("business_id",businessId).eq("user_id",u.user.id).maybeSingle();
  if(!m||!["owner","admin","manager"].includes(String(m.role)))return reply({error:"Shop owner/admin permission required."},403);
  const email="customer."+username+"@customer.bpmarketplace.in";
  const {data:c,error:ce}=await admin.auth.admin.createUser({email,password,email_confirm:true,user_metadata:{full_name:name,username,account_type:"marketplace_customer"}});
  if(ce||!c.user)return reply({error:"Username or account already exists, or details are invalid."},409);
  const {error:pe}=await admin.from("profiles").insert({id:c.user.id,full_name:name,username,phone,login_email:email});
  if(pe)return reply({error:"Customer account created but profile setup failed. Contact platform admin."},500);
  const {error:ae}=await admin.from("marketplace_customer_accounts").insert({user_id:c.user.id,full_name:name,username,phone,created_by:u.user.id});
  if(ae)return reply({error:"Customer account created but account link failed. Contact platform admin."},500);
  return reply({success:true,username,phone,full_name:name});
 }catch(e){console.error(e);return reply({error:"Customer account could not be created."},500);}
});