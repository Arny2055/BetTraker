import {createClient} from "npm:@supabase/supabase-js@2"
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
const db=createClient(Deno.env.get('SUPABASE_URL')!,Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,{auth:{persistSession:false,autoRefreshToken:false},global:{fetch:timedFetch}})
const allowedOrigins=new Set(['https://betagspro.com','https://www.betagspro.com','https://arny2055.github.io'])
const corsHeaders=(reqOrigin:string):Record<string,string>=>({'Access-Control-Allow-Origin':allowedOrigins.has(reqOrigin)?reqOrigin:'https://betagspro.com','Access-Control-Allow-Headers':'apikey, content-type','Access-Control-Allow-Methods':'POST, OPTIONS','Access-Control-Expose-Headers':'X-Retryable','Cache-Control':'no-store','Vary':'Origin'})
const reply=(status:number,code:string,reqOrigin='',retryable?:boolean)=>{
 const headers=new Headers(corsHeaders(reqOrigin))
 if(typeof retryable==='boolean')headers.set('X-Retryable',String(retryable))
 return Response.json({code},{status,headers})
}
const isTimeoutOrAbort=(e:unknown)=>e instanceof Error&&(e.name==='TimeoutError'||e.name==='AbortError')
const isAmbiguousAuthError=(error:{status?:number;name?:string}|null|undefined)=>Boolean(error&&((typeof error.status==='number'&&(error.status===0||error.status>=500))||error.name==='AuthRetryableFetchError'||error.name==='TimeoutError'||error.name==='AbortError'))
Deno.serve(async req=>{
 const reqOrigin=req.headers.get('origin')||''
 if(!allowedOrigins.has(reqOrigin))return reply(403,'denied',reqOrigin)
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers:corsHeaders(reqOrigin)})
 if(req.method!=='POST'||!req.headers.get('content-type')?.startsWith('application/json')||Number(req.headers.get('content-length'))>1024)return reply(400,'invalid',reqOrigin)
 let phase:'validate'|'consuming'|'post_consume'='validate'
 try{
 const raw=await req.text()
 if(raw.length>1024)return reply(400,'invalid',reqOrigin)
 const {proof,password}=JSON.parse(raw)
 if(typeof password!=='string'||password.length<8||new TextEncoder().encode(password).length>72||password===proof)return reply(400,'password',reqOrigin)
 if(typeof proof!=='string'||!/^[0-9a-f]{32}$/.test(proof))return reply(400,'invalid',reqOrigin)
 phase='consuming'
 // sc_owner_consume mutates/consumes the one-time proof; ambiguous failures must NOT promise safe auto-retry.
 const {data:id,error}=await db.rpc('sc_owner_consume',{proof})
 if(error)return reply(503,'uncertain',reqOrigin,false)
 if(!id)return reply(400,'invalid',reqOrigin,false)
 phase='post_consume'
 const updated=await db.auth.admin.updateUserById(id,{password})
 if(updated.error){
  if(isAmbiguousAuthError(updated.error))return reply(503,'uncertain',reqOrigin,false)
  return reply(400,'renew',reqOrigin,false)
 }
 if(updated.data.user?.id!==id)return reply(503,'uncertain',reqOrigin,false)
 return reply(200,'saved',reqOrigin)
 }catch(e){
  if(phase!=='validate')return reply(503,'uncertain',reqOrigin,false)
  if(isTimeoutOrAbort(e))return reply(503,'retry',reqOrigin,true)
  return reply(400,'invalid',reqOrigin,false)
 }
})