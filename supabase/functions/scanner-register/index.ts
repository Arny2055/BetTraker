import {createClient} from "npm:@supabase/supabase-js@2"
const base=Deno.env.get('SUPABASE_URL')!
const db=createClient(base,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false}})
const origin='https://arny2055.github.io'
const headers={'Access-Control-Allow-Origin':origin,'Access-Control-Allow-Headers':'apikey, content-type','Access-Control-Allow-Methods':'POST, OPTIONS','Cache-Control':'no-store'}
const reply=(status:number,code:string)=>Response.json({code},{headers,status})
async function register(email:string,password:string){
 // Create only. Never update or confirm an existing account.
 const {data,error}=await db.auth.admin.createUser({email,password,email_confirm:true,app_metadata:{registration:'password_only',email_ownership_verified:false}})
 if(error)return reply(error.status===429?429:error.status&&error.status>=500?503:400,error.code==='weak_password'?'weak':'unavailable')
 return data.user?.email_confirmed_at?reply(201,'created'):reply(503,'failed')
}
Deno.serve(async req=>{
 if(req.headers.get('origin')!==origin)return reply(403,'origin')
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers})
 if(req.method!=='POST'||!req.headers.get('content-type')?.startsWith('application/json'))return reply(400,'invalid')
 try{
 if(Number(req.headers.get('content-length'))>2048)return reply(413,'invalid')
 const raw=await req.text()
 if(raw.length>2048)return reply(413,'invalid')
 const body=JSON.parse(raw)
 const email=typeof body.email==='string'?body.email.trim().toLowerCase():''
 const password=body.password
 if(email.length>254||!/^\S+@[^@\s]+\.[^@\s]+$/.test(email)||typeof password!=='string'||password.length<8||new TextEncoder().encode(password).length>72)return reply(400,'invalid')
 const ip=req.headers.get('cf-connecting-ip')||req.headers.get('x-forwarded-for')?.split(',').pop()?.trim()||'unknown'
 const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(ip))
 const ip_hash=Array.from(new Uint8Array(hash),b=>b.toString(16).padStart(2,'0')).join('')
 const {data,error}=await db.rpc('sc_registration_limit',{ip_hash})
 if(error)return reply(503,'failed')
 if(!data)return reply(429,'limit')
 return await register(email,password)
 }catch{return reply(400,'invalid')}
})