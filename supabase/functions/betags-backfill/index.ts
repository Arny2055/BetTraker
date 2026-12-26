// One-off historical backfill worker (isolated tables, see migration betags_historical_backfill_v1).
// Auth: header x-backfill must equal vault secret betags_backfill_worker (validated inside the RPCs).
// kind=odds     -> rescues pre-match odds (API-Football only keeps 7 days) for finished fixtures without stored odds.
// kind=fixtures -> imports previous-season fixtures/results (no odds) per active league.
import {createClient} from "npm:@supabase/supabase-js@2";
const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const BASE="https://v3.football.api-sports.io/";
const MARKETS:Record<string,string>={"1:Home":"1","1:Draw":"X","1:Away":"2","5:Over 2.5":"O","5:Under 2.5":"U","8:Yes":"Y","8:No":"N"};
const sleep=(ms:number)=>new Promise(r=>setTimeout(r,ms));
class Stop extends Error{}
let remaining=9999;
async function api(path:string,key:string){
  const res=await fetch(BASE+path,{headers:{"x-apisports-key":key},signal:AbortSignal.timeout(16000)});
  remaining=+(res.headers.get("x-ratelimit-requests-remaining")??remaining);
  if(res.status===429)throw new Stop("http 429");
  if(!res.ok)throw Error("http "+res.status);
  const j=await res.json();
  if(Object.keys(j.errors||{}).length){const e=Object.keys(j.errors).join(",");if(/rateLimit|requests/i.test(e+JSON.stringify(j.errors)))throw new Stop("provider "+e);throw Error("provider "+e)}
  return j;
}
async function odds(fid:number,key:string){
  const best:Record<string,number>={},books:Record<string,Record<string,number>>={},stamps:(number|null)[]=[];
  let page=1,total=1,seen=0;
  do{
    const j=await api(`odds?fixture=${fid}&page=${page}`,key);
    total=j.paging?.total??1;
    for(const x of j.response||[]){
      if(Number(x.fixture?.id)!==fid)continue;
      seen++;
      const raw=x.update;
      const ms=typeof raw==="string"&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(raw)?Date.parse(raw):NaN;
      stamps.push(Number.isFinite(ms)?ms:null);
      for(const b of x.bookmakers||[])for(const m of b.bets||[])for(const v of m.values||[]){
        const market=MARKETS[m.id+":"+v.value],price=Number(v.odd);
        if(!market||!Number.isFinite(price)||price<=1||typeof b.name!=="string"||!b.name.trim())continue;
        const p=books[b.name]??={};p[market]=Math.max(p[market]||0,price);
        if(price>(best[market]||0))best[market]=price;
      }
    }
    page++;
    if(page<=total)await sleep(1050);
  }while(page<=total);
  const provider_at=stamps.length&&stamps.every((v):v is number=>v!==null)?new Date(Math.min(...stamps as number[])).toISOString():null;
  return {has:seen>0&&Object.keys(best).length>0,data:{markets:best,books,provider_at}};
}
async function fixtures(lid:number,season:number,key:string){
  const j=await api(`fixtures?league=${lid}&season=${season}`,key);
  const m=new Map<number,any>();
  for(const x of j.response||[])if(Number(x.league?.id)===lid)m.set(x.fixture.id,x);
  const AP=["AET","PEN"];
  return [...m.values()].map((x:any)=>({id:x.fixture.id,kick:x.fixture.date,status:x.fixture.status.short,h:x.teams.home.id,a:x.teams.away.id,home:x.teams.home.name,away:x.teams.away.name,
    hg:x.score?.fulltime?.home??(AP.includes(x.fixture.status.short)?null:x.goals.home),ag:x.score?.fulltime?.away??(AP.includes(x.fixture.status.short)?null:x.goals.away)}));
}
Deno.serve(async req=>{
  const token=req.headers.get("x-backfill");if(!token)return new Response("Denied",{status:403});
  const key=Deno.env.get("API_FOOTBALL_KEY");if(!key)return new Response("missing key",{status:500});
  let body:any={};try{body=await req.json()}catch{}
  const kind=body.kind==="fixtures"?"fixtures":"odds",n=Math.min(Math.max(Number(body.n)||30,1),60);
  const claim=await db.rpc("bf_claim",{p_token:token,p_kind:kind,p_n:n});
  if(claim.error)return new Response("Denied",{status:403});
  const items:any[]=claim.data||[];
  const out={kind,claimed:items.length,done:0,empty:0,error:0,rows:0,stopped:null as string|null,remaining:0};
  const started=Date.now();
  for(const it of items){
    if(out.stopped||Date.now()-started>105000||remaining<100){
      out.stopped??=remaining<100?"quota":"time";
      // release: mark as retryable error without burning more calls
      const r=kind==="odds"?await db.rpc("bf_save_odds",{p_token:token,p_fid:it.fid,p_state:"error",p_err:"released:"+out.stopped,p_data:null}):await db.rpc("bf_save_fixtures",{p_token:token,p_lid:it.lid,p_season:it.season,p_state:"error",p_err:"released:"+out.stopped,p_rows:null});
      if(r.error)console.log("release failed",r.error.message);
      continue;
    }
    try{
      if(kind==="odds"){
        const o=await odds(it.fid,key);
        const r=await db.rpc("bf_save_odds",{p_token:token,p_fid:it.fid,p_state:o.has?"done":"empty",p_err:o.has?null:"provider returned no odds",p_data:o.has?o.data:null});
        if(r.error)throw Error("db "+r.error.message);
        o.has?out.done++:out.empty++;
      }else{
        const rows=await fixtures(it.lid,it.season,key);
        const r=await db.rpc("bf_save_fixtures",{p_token:token,p_lid:it.lid,p_season:it.season,p_state:rows.length?"done":"empty",p_err:rows.length?null:"provider returned no fixtures",p_rows:rows.length?rows:null});
        if(r.error)throw Error("db "+r.error.message);
        out.rows+=Number(r.data)||0;
        rows.length?out.done++:out.empty++;
      }
    }catch(e){
      const msg=String((e as Error).message||e);
      out.error++;
      if(e instanceof Stop)out.stopped=msg;
      const r=kind==="odds"?await db.rpc("bf_save_odds",{p_token:token,p_fid:it.fid,p_state:"error",p_err:msg,p_data:null}):await db.rpc("bf_save_fixtures",{p_token:token,p_lid:it.lid,p_season:it.season,p_state:"error",p_err:msg,p_rows:null});
      if(r.error)console.log("save error failed",r.error.message);
    }
    await sleep(1050);
  }
  out.remaining=remaining;
  return Response.json(out);
});
