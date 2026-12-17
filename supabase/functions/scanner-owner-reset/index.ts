import {createClient} from "npm:@supabase/supabase-js@2"
const db=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false}})
const origin='https://arny2055.github.io'
const headers={'Access-Control-Allow-Origin':origin,'Access-Control-Allow-Headers':'apikey, content-type','Access-Control-Allow-Methods':'POST, OPTIONS','Cache-Control':'no-store'}
const reply=(status:number,code:string)=>Response.json({code},{status,headers})
Deno.serve(async req=>{
 if(req.headers.get('origin')!==origin)return reply(403,'denied')
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers})
 if(req.method!=='POST'||!req.headers.get('content-type')?.startsWith('application/json')||Number(req.headers.get('content-length'))>1024)return reply(400,'invalid')
 try{
 const raw=await req.text()
 if(raw.length>1024)return reply(400,'invalid')
 const {proof,password}=JSON.parse(raw)
 if(typeof password!=='string'||password.length<8||new TextEncoder().encode(password).length>72||password===proof)return reply(400,'password')
 if(typeof proof!=='string'||!/^[0-9a-f]{32}$/.test(proof))return reply(400,'invalid')
 const {data:id,error}=await db.rpc('sc_owner_consume',{proof})
 if(error)return reply(503,'retry')
 if(!id)return reply(400,'invalid')
 const updated=await db.auth.admin.updateUserById(id,{password})
 if(updated.error||updated.data.user?.id!==id)return reply(400,'renew')
 return reply(200,'saved')
 }catch{return reply(400,'invalid')}
})