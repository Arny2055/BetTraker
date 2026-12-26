import {createClient} from "npm:@supabase/supabase-js@2"
const timedFetch:typeof fetch=(input,init)=>fetch(input,{...init,signal:init?.signal??AbortSignal.timeout(15000)})
const db=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false},global:{fetch:timedFetch}})
const allowedOrigins=new Set(['https://betagspro.com','https://www.betagspro.com','https://arny2055.github.io'])
const corsHeaders=(reqOrigin:string)=>({'Access-Control-Allow-Origin':allowedOrigins.has(reqOrigin)?reqOrigin:'https://betagspro.com','Access-Control-Allow-Headers':'apikey, content-type','Access-Control-Allow-Methods':'POST, OPTIONS','Cache-Control':'no-store','Vary':'Origin'})
const reply=(status:number,code:string,reqOrigin='')=>Response.json({code},{status,headers:corsHeaders(reqOrigin)})
Deno.serve(async req=>{
 const reqOrigin=req.headers.get('origin')||''
 if(!allowedOrigins.has(reqOrigin))return reply(403,'denied',reqOrigin)
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers:corsHeaders(reqOrigin)})
 if(req.method!=='POST'||!req.headers.get('content-type')?.startsWith('application/json')||Number(req.headers.get('content-length'))>1024)return reply(400,'invalid',reqOrigin)
 try{
 const raw=await req.text()
 if(raw.length>1024)return reply(400,'invalid',reqOrigin)
 const {proof,password}=JSON.parse(raw)
 if(typeof password!=='string'||password.length<8||new TextEncoder().encode(password).length>72||password===proof)return reply(400,'password',reqOrigin)
 if(typeof proof!=='string'||!/^[0-9a-f]{32}$/.test(proof))return reply(400,'invalid',reqOrigin)
 const {data:id,error}=await db.rpc('sc_owner_consume',{proof})
 if(error)return reply(503,'retry',reqOrigin)
 if(!id)return reply(400,'invalid',reqOrigin)
 const updated=await db.auth.admin.updateUserById(id,{password})
 if(updated.error||updated.data.user?.id!==id)return reply(400,'renew',reqOrigin)
 return reply(200,'saved',reqOrigin)
 }catch(e){return reply(e instanceof Error&&(e.name==='TimeoutError'||e.name==='AbortError')?503:400,e instanceof Error&&(e.name==='TimeoutError'||e.name==='AbortError')?'retry':'invalid',reqOrigin)}
})