import postgres from 'npm:postgres@3.4.7'
import {AwsClient} from 'npm:aws4fetch@1.0.20'
const env=(k:string)=>Deno.env.get(k)?.trim()||''
const db=postgres(env('SUPABASE_DB_URL'),{prepare:false,max:1,idle_timeout:5})
const allowedOrigins=new Set(['https://betagspro.com','https://www.betagspro.com','https://arny2055.github.io'])
const corsFor=(req:Request)=>{const o=req.headers.get('origin')||'';return {'Access-Control-Allow-Origin':allowedOrigins.has(o)?o:'https://betagspro.com','Access-Control-Allow-Headers':'authorization,apikey,content-type','Access-Control-Allow-Methods':'POST,OPTIONS','Cache-Control':'no-store','Vary':'Origin'}}
async function readExact(stream:ReadableStream<Uint8Array>,size:number){
 if(!Number.isSafeInteger(size)||size<1||size>32_000_000)throw Error('object_size')
 const reader=stream.getReader(),out=new Uint8Array(size);let pos=0
 try{for(;;){const {done,value}=await reader.read();if(done)break;if(pos+value.length>size)throw Error('object_size');out.set(value,pos);pos+=value.length}if(pos!==size)throw Error('object_size');return out}
 finally{await reader.cancel().catch(()=>{});reader.releaseLock()}
}
function clientConfig(){
 const endpoint=env('R2_ENDPOINT').replace(/\/+$/,'');const bucket=env('R2_BUCKET')
 if(bucket!=='betags-historicos'||!/^https:\/\/[a-f0-9]{32}\.r2\.cloudflarestorage\.com$/.test(endpoint)||!env('R2_ACCESS_KEY_ID')||!env('R2_SECRET_ACCESS_KEY'))throw Error('config')
 return {base:endpoint+'/'+bucket+'/',client:new AwsClient({accessKeyId:env('R2_ACCESS_KEY_ID'),secretAccessKey:env('R2_SECRET_ACCESS_KEY'),region:'auto',service:'s3',retries:1})}
}
async function restore(hour:string,probe=false,evict=false){
 const [r]=await db`select hour_utc,object_path,row_count,raw_bytes,gzip_bytes,sha256 from scanner.r2_registry where hour_utc=${hour}::timestamptz and packed_at is not null and (${probe} or ${evict} or evicted_at is not null)`
 if(!r)return 0
 if(!/^market\/v1\/\d{4}-\d{2}-\d{2}T\d{2}-[a-f0-9]{64}\.json\.gz$/.test(r.object_path)||!r.object_path.endsWith(r.sha256+'.json.gz'))throw Error('manifest_path')
 const {client,base}=clientConfig()
 const res=await client.fetch(base+r.object_path,{method:'GET',redirect:'error',signal:AbortSignal.timeout(20000)})
 if(!res.ok||!res.body)throw Error('r2_get')
 const compressed=await readExact(res.body,Number(r.gzip_bytes))
 const raw=await readExact(new Blob([compressed]).stream().pipeThrough(new DecompressionStream('gzip')),Number(r.raw_bytes))
 const digest=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',raw)),x=>x.toString(16).padStart(2,'0')).join('')
 if(digest!==r.sha256)throw Error('sha256')
 const payload=new TextDecoder('utf-8',{fatal:true}).decode(raw)
 const [result]=evict?await db`select scanner.r2_evict_verified(${hour}::timestamptz,${payload}) n`:await db`select scanner.r2_restore_market(${hour}::timestamptz,${payload},${probe}) n`
 return Number(result.n)
}
async function getPlan(req:Request,args:Record<string,string>){
 const auth=req.headers.get('authorization')||''
 if(!auth.startsWith('Bearer ')||auth.length<20)return {status:401,body:{message:'Inicia sesión para preparar el histórico.'}}
 const res=await fetch(env('SUPABASE_URL')+'/rest/v1/rpc/sc_archive_plan',{method:'POST',headers:{'Content-Type':'application/json',apikey:env('SUPABASE_ANON_KEY')||req.headers.get('apikey')||'',Authorization:auth},body:JSON.stringify(args),signal:AbortSignal.timeout(20000)})
 if(!res.ok){await res.body?.cancel();return {status:res.status===401?401:res.status===403?403:400,body:{message:'No se pudo preparar el histórico. Comprueba tu sesión, bot y rango (máximo 366 días).'}}}
 const plan=await res.json();return {status:200,body:plan}
}
Deno.serve(async req=>{
 const cors=corsFor(req)
 const json=(body:unknown,status=200)=>Response.json(body,{status,headers:cors})
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers:cors})
 if(req.method!=='POST')return json({message:'Método no permitido.'},405)
 let stage='request',maintenanceAuthorized=false
 try{
  const body=await req.json()
  if(body?.mode==='probe'||body?.mode==='maintenance'){
   stage='probe_auth'
   const token=req.headers.get('x-worker')||''
   if(token.length!==72||!(await db`select 1 from vault.decrypted_secrets where name='betags_r2_worker_v1' and decrypted_secret=${token}`).length)return json({message:'Acceso denegado.'},403)
   if(body.mode==='maintenance'){
    maintenanceAuthorized=true
    stage='maintenance'
    await db`update scanner.r2_maintenance_health set last_attempt=now() where singleton`
    const candidates=await db`select hour_utc from scanner.r2_registry where packed_at is not null and evicted_at is null and last_kick<now()-scanner.r2_hot_retention() and coalesce(cache_until,'-infinity'::timestamptz)<now() order by hour_utc limit 8`
    let evictedRows=0;const start=Date.now()
    for(const row of candidates){if(Date.now()-start>65000)break;evictedRows+=await restore(row.hour_utc.toISOString(),false,true)}
    await db`update scanner.r2_maintenance_health set last_success=now(),last_error=null,evicted_rows=evicted_rows+${evictedRows},successful_runs=successful_runs+1 where singleton`
    return json({verified:true,evictedRows,candidates:candidates.length})
   }
   const [row]=await db`select hour_utc from scanner.r2_registry where packed_at is not null and evicted_at is null order by hour_utc limit 1`
   if(!row)return json({message:'Todavía no hay bloques archivados.'},409)
   stage='probe_restore'
   const restored=await restore(row.hour_utc.toISOString(),true)
   return json({verified:true,restored,hour:row.hour_utc.toISOString()})
  }
  const args={target:String(body?.target||''),first_day:String(body?.first_day||''),last_day:String(body?.last_day||'')}
  if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(args.target)||!/^\d{4}-\d{2}-\d{2}$/.test(args.first_day)||!/^\d{4}-\d{2}-\d{2}$/.test(args.last_day))return json({message:'Revisa el bot y las fechas.'},400)
  stage='authorize'
  const plan=await getPlan(req,args)
  if(plan.status!==200)return json(plan.body,plan.status)
  if(!plan.body.pending)return json({ready:true,pending:0,restored:0})
  stage='restore'
  let restored=0
  // Sequential bounded batches keep memory and R2 request rate controlled.
  const started=Date.now()
  for(const hour of plan.body.hours.slice(0,8)){if(Date.now()-started>85000)break;restored+=await restore(String(hour))}
  stage='recheck'
  const next=await getPlan(req,args)
  if(next.status!==200)return json(next.body,next.status)
  return json({ready:next.body.pending===0,pending:next.body.pending,restored})
 }catch(e){
  const code=(e instanceof Error?e.message:'')
  // Never log credentials, object contents, or database error detail.
  console.warn('BETAGS archive recovery failed',stage)
  if(maintenanceAuthorized)try{await db`update scanner.r2_maintenance_health set last_failure=now(),last_error=${stage} where singleton`}catch{}
  return json({message:code.includes('capacity guard')?'El histórico supera el espacio temporal disponible. Reduce el rango de fechas.':'No se pudo recuperar el histórico completo de Cloudflare. No se calculará un resultado parcial.',stage},503)
 }
})