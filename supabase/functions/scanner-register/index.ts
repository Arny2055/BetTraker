import {createClient} from "npm:@supabase/supabase-js@2"
const base=Deno.env.get('SUPABASE_URL')!
const CALL_TIMEOUT_MS=15000
const timedFetch:typeof fetch=(input,init)=>{
 const caller=init?.signal??(typeof Request!=='undefined'&&input instanceof Request?input.signal:undefined)
 if(!caller)return fetch(input,{...init,signal:AbortSignal.timeout(CALL_TIMEOUT_MS)})
 if(typeof AbortSignal.any==='function')return fetch(input,{...init,signal:AbortSignal.any([caller,AbortSignal.timeout(CALL_TIMEOUT_MS)])})
 const ctrl=new AbortController()
 const onAbort=()=>ctrl.abort(caller.reason)
 if(caller.aborted)ctrl.abort(caller.reason)
 else caller.addEventListener('abort',onAbort,{once:true})
 const timer=setTimeout(()=>{
  const err=new Error('The operation timed out')
  err.name='TimeoutError'
  ctrl.abort(err)
 },CALL_TIMEOUT_MS)
 return fetch(input,{...init,signal:ctrl.signal}).finally(()=>{
  clearTimeout(timer)
  caller.removeEventListener('abort',onAbort)
 })
}
const db=createClient(base,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false},global:{fetch:timedFetch}})
const allowedOrigins=new Set(['https://betagspro.com','https://www.betagspro.com','https://arny2055.github.io'])
const corsHeaders=(reqOrigin:string):Record<string,string>=>({'Access-Control-Allow-Origin':allowedOrigins.has(reqOrigin)?reqOrigin:'https://betagspro.com','Access-Control-Allow-Headers':'apikey, content-type','Access-Control-Allow-Methods':'POST, OPTIONS','Access-Control-Expose-Headers':'X-Retryable','Cache-Control':'no-store','Vary':'Origin'})
const reply=(status:number,code:string,reqOrigin='',retryable?:boolean)=>{
 const headers=new Headers(corsHeaders(reqOrigin))
 if(typeof retryable==='boolean')headers.set('X-Retryable',String(retryable))
 return Response.json({code},{headers,status})
}
const isTimeoutOrAbort=(e:unknown)=>e instanceof Error&&(e.name==='TimeoutError'||e.name==='AbortError')
const isAmbiguousAuthError=(error:{status?:number;name?:string}|null|undefined)=>Boolean(error&&((typeof error.status==='number'&&(error.status===0||error.status>=500))||error.name==='AuthRetryableFetchError'||error.name==='TimeoutError'||error.name==='AbortError'))
async function register(email:string,password:string,reqOrigin:string){
 // Create only. Never update or confirm an existing account.
 const {data,error}=await db.auth.admin.createUser({email,password,email_confirm:true,app_metadata:{registration:'password_only',email_ownership_verified:false}})
 if(error){
  if(error.status===429)return reply(429,'unavailable',reqOrigin,false)
  if(isAmbiguousAuthError(error))return reply(503,'uncertain',reqOrigin,false)
  return reply(400,error.code==='weak_password'?'weak':'unavailable',reqOrigin,false)
 }
 return data.user?.email_confirmed_at?reply(201,'created',reqOrigin):reply(503,'uncertain',reqOrigin,false)
}
Deno.serve(async req=>{
 const reqOrigin=req.headers.get('origin')||''
 if(!allowedOrigins.has(reqOrigin))return reply(403,'origin',reqOrigin)
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers:corsHeaders(reqOrigin)})
 if(req.method!=='POST'||!req.headers.get('content-type')?.startsWith('application/json'))return reply(400,'invalid',reqOrigin)
 let phase:'validate'|'pre_mutation'|'mutation'='validate'
 try{
 if(Number(req.headers.get('content-length'))>2048)return reply(413,'invalid',reqOrigin)
 const raw=await req.text()
 if(raw.length>2048)return reply(413,'invalid',reqOrigin)
 const body=JSON.parse(raw)
 const email=typeof body.email==='string'?body.email.trim().toLowerCase():''
 const password=body.password
 if(email.length>254||!/^\S+@[^@\s]+\.[^@\s]+$/.test(email)||typeof password!=='string'||password.length<8||new TextEncoder().encode(password).length>72)return reply(400,'invalid',reqOrigin)
 const ip=req.headers.get('cf-connecting-ip')||req.headers.get('x-forwarded-for')?.split(',').pop()?.trim()||'unknown'
 const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(ip))
 const ip_hash=Array.from(new Uint8Array(hash),b=>b.toString(16).padStart(2,'0')).join('')
 phase='pre_mutation'
 // Note: sc_registration_limit may still increment the IP rate-limit counter on timeout,
 // but no user account has been created yet (X-Retryable: true means no duplicate account risk).
 const {data,error}=await db.rpc('sc_registration_limit',{ip_hash})
 if(error)return reply(503,'failed',reqOrigin,true)
 if(!data)return reply(429,'limit',reqOrigin,false)
 phase='mutation'
 return await register(email,password,reqOrigin)
 }catch(e){
  if(phase==='mutation')return reply(503,'uncertain',reqOrigin,false)
  if(isTimeoutOrAbort(e))return reply(503,'failed',reqOrigin,true)
  return reply(400,'invalid',reqOrigin,false)
 }
})