import postgres from 'npm:postgres@3.4.7'
import {AwsClient} from 'npm:aws4fetch@1.0.20'
const env=(k:string)=>Deno.env.get(k)?.trim()||''
const db=postgres(env('SUPABASE_DB_URL'),{prepare:false,max:1,idle_timeout:5})
Deno.serve(async req=>{
let stage='auth'
try{
const key=req.headers.get('x-worker')
if(req.method!=='POST'||!key||key.length!==72||!(await db`select 1 from vault.decrypted_secrets where name='betags_r2_worker_v1' and decrypted_secret=${key}`).length)return new Response('',{status:403})
const test=(await req.json()).test!==false
stage='config'
const bucket=env('R2_BUCKET'),endpoint=env('R2_ENDPOINT').replace(/\/+$/,'')
if(bucket!=='betags-historicos'||!/^https:\/\/[a-f0-9]{32}\.r2\.cloudflarestorage\.com$/.test(endpoint)||!env('R2_ACCESS_KEY_ID')||!env('R2_SECRET_ACCESS_KEY'))return Response.json({error:'config',bucket:bucket==='betags-historicos',endpoint:/^https:\/\/[a-f0-9]{32}\.r2\.cloudflarestorage\.com$/.test(endpoint),id:!!env('R2_ACCESS_KEY_ID'),secret:!!env('R2_SECRET_ACCESS_KEY')},{status:400})
const client=new AwsClient({accessKeyId:env('R2_ACCESS_KEY_ID'),secretAccessKey:env('R2_SECRET_ACCESS_KEY'),region:'auto',service:'s3',retries:1})
for(let i=0;i<(test?1:6);i++){
let raw='{"test":"BETAGS-R2-v1"}',hour='',n=0
if(!test){
stage='export'
const [row]=await db`select date_trunc('hour',observed) t from scanner.market_history h where observed<date_trunc('hour',now())-interval '24 hours' and not exists(select 1 from scanner.r2_registry r where r.hour_utc=date_trunc('hour',h.observed)) order by observed limit 1`
if(!row)return Response.json({idle:true})
hour=row.t.toISOString()
const [data]=await db`select count(*)::int n,json_agg(h order by observed,fid,kick,market,model)::text payload from scanner.market_history h where observed>=${hour}::timestamptz and observed<${hour}::timestamptz+interval '1 hour'`
raw=data.payload;n=data.n;if(!n||!raw)throw Error()
}
stage='gzip'
const body=new TextEncoder().encode(raw)
const gzip=await new Response(new Blob([body]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer()
const hash=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',body)),x=>x.toString(16).padStart(2,'0')).join('')
const path=test?'health/betags-v1.json.gz':'market/v1/'+hour.slice(0,13)+'-'+hash+'.json.gz'
const url=endpoint+'/'+bucket+'/'+path
for(const method of ['PUT','GET']){
stage=method
const res=await client.fetch(url,{method,redirect:'error',signal:AbortSignal.timeout(15000),...(method==='PUT'?{body:gzip,headers:{'content-type':'application/gzip'}}:{})})
if(!res.ok)return Response.json({stage,status:res.status,code:(await res.text()).match(/<Code>([A-Za-z0-9]+)<\/Code>/)?.[1]},{status:502})
if(method==='GET'){
stage='verify'
if(await new Response(res.body!.pipeThrough(new DecompressionStream('gzip'))).text()!==raw)throw Error()
}else await res.arrayBuffer()
}
stage='registry'
if(!test)await db`insert into scanner.r2_registry(hour_utc,object_path,row_count,raw_bytes,gzip_bytes,sha256) values(${hour},${path},${n},${body.length},${gzip.byteLength},${hash}) on conflict do nothing`
if(test)return Response.json({verified:true,test})}
return Response.json({verified:true})
}catch{return Response.json({error:stage},{status:500})}
})