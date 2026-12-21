import {createClient} from "npm:@supabase/supabase-js@2";
const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const ids=[39,140,135,78,61,2,3,848,40,94,88,203,262,71,128,253,307,179,144,197,207,235,119,113,103,106,169,345,218,210,283,98,292,188,17,141,136,79,62,41,42,43,95,89,204,145,180,72,129,239,265,268,242,281,240,250,11,13,16,45,48,143,137,81,66,40,164,172,271,286,333,357,318,332,233,244,383,342,301,323,114,104,107,208,219,99,293,189,12,15,20,6,5,1,4,9,10,32,34,37,30,31,29,33,36,35,254,263,73,130,243,269,266,399,373,305,288,200,201,116,329,283,390,169,407,373,357,281,255,254,164,172,244,250,268,113,114,116,165,166,181,182,186,192,193,194,220,236,237,284,287,319,334,346,356,365,372,392,362,363,346,347,211,162,163,244,375,504,378,371,377];
function liveClock(status:any){
 const live=['1H','2H','LIVE','ET'].includes(status.short);
 const elapsed=live&&Number.isInteger(status.elapsed)&&status.elapsed>=0&&status.elapsed<=200?status.elapsed:null;
 const added=elapsed!==null&&Number.isInteger(status.extra)&&status.extra>0&&status.extra<=99?status.extra:null;
 return {elapsed,added};
}
function parse(path:string,j:any){
 let rows=j.response;if(path.startsWith("fixtures"))rows=Array.from(new Map(rows.map((x:any)=>[x.fixture.id,x])).values());
 if(path.startsWith("leagues")){
 let list=rows.map((x:any)=>({...x,s:x.seasons.find((s:any)=>s.current)})).filter((x:any)=>x.s?.coverage?.odds && (x.league.type==="League"));
 const priorityCountries=["England","Spain","Germany","Italy","France","Portugal","Netherlands","Belgium","Scotland","Turkey","Austria","Switzerland","Denmark","Norway","Sweden","Poland","Czech-Republic","Greece","Croatia","Serbia","Romania","Ukraine","Finland","Ireland","Hungary","Slovakia","Slovenia","Israel","Cyprus","Mexico","Argentina","Brazil","USA","Colombia","Chile","Japan","South-Korea","Saudi-Arabia","Australia","Uruguay","Ecuador","Peru"];
 const score=(x:any)=>{if(ids.includes(x.league.id))return ids.indexOf(x.league.id);const i=priorityCountries.indexOf(x.country.name);return 1000+(i<0?priorityCountries.length:i)*5-2*Number(x.s.coverage.predictions===true)-Number(x.s.coverage.fixtures?.statistics_fixtures===true);};
 list.sort((a:any,b:any)=>score(a)-score(b)||a.league.id-b.league.id);
 return {catalog_version:2,rows:list.filter((x:any,i:number)=>list.findIndex((y:any)=>+y.league.id===+x.league.id)===i).slice(0,500).map((x:any,i:number)=>({id:x.league.id,name:x.league.name,country:x.country.name,season:x.s.year,rank:i+1}))}
 }
 if(path.startsWith("fixtures"))return {rows:rows.map((x:any)=>({id:x.fixture.id,lid:x.league.id,season:x.league.season??(Number(path.split('season=')[1])||null),kick:x.fixture.date,status:x.fixture.status.short,...liveClock(x.fixture.status),h:x.teams.home.id,a:x.teams.away.id,home:x.teams.home.name,away:x.teams.away.name,hg:x.score?.fulltime?.home??(["AET","PEN"].includes(x.fixture.status.short)?null:x.goals.home),ag:x.score?.fulltime?.away??(["AET","PEN"].includes(x.fixture.status.short)?null:x.goals.away)}))};
 const best=new Map(),books=new Map<string,Record<string,number>>(),sources=new Map<any,number|null>();
 const fixture=Number(path.match(/^odds\?fixture=(\d+)/)?.[1]);
 for(const x of rows)for(const b of x.bookmakers)for(const m of b.bets)for(const v of m.values){
 let market=({"1:Home":"1","1:Draw":"X","1:Away":"2","5:Over 2.5":"O","5:Under 2.5":"U","8:Yes":"Y","8:No":"N"} as Record<string,string>)[m.id+":"+v.value];
 let fid=x.fixture.id,k=fid+":"+market,price=Number(v.odd);
 if(!market||!Number.isFinite(price)||price<=1||typeof b.name!=="string"||!b.name.trim()|| (Number.isFinite(fixture)&&Number(fid)!==fixture))continue;
 if(Number(fid)===fixture){
 if(!sources.has(x)){
 const raw=x.update;
 const ms=typeof raw==="string"&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(raw)?Date.parse(raw):NaN;
 sources.set(x,Number.isFinite(ms)?ms:null);
 }
 const prices=books.get(b.name)??{};
 prices[market]=Math.max(prices[market]||0,price);books.set(b.name,prices);
 }
 if(price>(best.get(k)?.price||0))best.set(k,{fid,market,price,book:b.name})
 }
 const stamps=[...sources.values()];
 const provider_at=stamps.length&&stamps.every((v):v is number=>v!==null)?new Date(Math.min(...stamps as number[])).toISOString():null;
 return {rows:[...best.values()],books:Object.fromEntries(books),provider_checked:Number.isFinite(fixture),provider_at,next:j.paging.current<j.paging.total?path.replace(/page=\d+$/,"page="+(j.paging.current+1)):null}
}
Deno.serve(async req=>{
 const token=req.headers.get("x-scanner");if(!token)return new Response("Denied",{status:403});
 async function sync(task:string|null=null,data:any=null){let r=await db.rpc("sc_sync",{token,task,data});if(r.error)throw Error("db "+r.error.code+" "+r.error.message);return r.data}
 const key=Deno.env.get("API_FOOTBALL_KEY");
 let done=0;
 try{
 for(;done<24;done++){
 let path=await sync();if(!path)break;
 try{
 if(!key)throw Error("missing key");
 let res=await fetch("https://v3.football.api-sports.io/"+path,{headers:{"x-apisports-key":key},signal:AbortSignal.timeout(16000)});
 if(!res.ok)throw Error("http "+res.status);
 let j=await res.json();if(Object.keys(j.errors||{}).length)throw Error("provider "+Object.keys(j.errors).join(","));
 let d=parse(path,j);if(path.startsWith("fixtures?league") && (!d.rows.length || !path.includes("league="+d.rows[0].lid+"&season="+d.rows[0].season)))throw Error("counts "+j.results+" "+d.rows.length+" "+d.rows[0]?.lid+" "+d.rows[0]?.season);if(path.startsWith("leagues")&&d.rows.length<200)throw Error("eligible "+d.rows.length);
 const saved=await sync(path,d);
 if(saved?.match_push_ready===true){
   const dispatch=(async()=>{
     try{
       const secret=await db.rpc("sc_push_dispatch_secret");
       if(secret.error||typeof secret.data!=="string")return;
       const response=await fetch(Deno.env.get("SUPABASE_URL")!+"/functions/v1/betags-match-push",{
         method:"POST",headers:{"Content-Type":"application/json","x-betags-worker":secret.data},
         body:"{}",signal:AbortSignal.timeout(25000)
       });
       await response.body?.cancel();
     }catch{ /* The durable queue and its cron retry remain available. */ }
   })();
   (globalThis as any).EdgeRuntime.waitUntil(dispatch);
 }
 if(+(res.headers.get('x-ratelimit-requests-remaining')??9999)<100)break;
 }catch(e){let error=String(e).slice(0,120);await sync(path,{error});if(error.includes("counts")||error.includes("Empty season")){await new Promise(r=>setTimeout(r,1100));continue}return Response.json({done,error})}
 await new Promise(r=>setTimeout(r,1050))
 }
 return Response.json({done})
 }catch{return new Response("Denied or DB error",{status:403})}
})