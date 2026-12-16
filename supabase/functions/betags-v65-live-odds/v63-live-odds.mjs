// Staged only. Not imported by the UI or scheduled in Supabase.
// This module is intentionally network-free; use with fixtures/mocks until the owner
// approves a nonzero daily cap and a separate server-side budget/dispatch migration.
export function normalizeLiveOdds(payload, context, nowMs) {
 const bad=()=>[];
 const integer=v=>typeof v==='number'&&Number.isSafeInteger(v)&&v>=0;
 const numeric=v=>typeof v==='number'?v:typeof v==='string'&&/^\d+(?:\.\d+)?$/.test(v)?Number(v):NaN;
 const norm=v=>typeof v==='string'?v.trim().toLowerCase():'';
 if(!Number.isFinite(nowMs)||!Array.isArray(context)||payload?.get!=='odds/live'||
  !Array.isArray(payload.response)||!Object.hasOwn(payload,'errors')||payload.errors==null||
  typeof payload.errors!=='object'||Object.keys(payload.errors).length||
  payload.results!==payload.response.length||payload.paging?.current!==1||payload.paging?.total!==1)return bad();
 const results=[];
 for(const c of context){
  if(!integer(c.fixture_id)||!integer(c.home_id)||!integer(c.away_id)||!integer(c.home_goals)||!integer(c.away_goals)||
    !integer(c.minute)||!['1H','2H'].includes(c.phase)||c.minute<1||c.minute>89||
    (c.phase==='1H'&&c.minute>45)||(c.phase==='2H'&&c.minute<46)||
    !Number.isFinite(Date.parse(c.observed_at))||nowMs-Date.parse(c.observed_at)<0||nowMs-Date.parse(c.observed_at)>120000)continue;
  const matches=payload.response.filter(x=>x?.fixture?.id===c.fixture_id);
  if(matches.length!==1)continue;
  const x=matches[0],t=Date.parse(x.update);
  if(!Number.isFinite(t)||t>nowMs||nowMs-t>120000||
    x.status?.stopped!==false||x.status?.blocked!==false||x.status?.finished!==false||
    x.teams?.home?.id!==c.home_id||x.teams?.away?.id!==c.away_id||
    x.teams?.home?.goals!==c.home_goals||x.teams?.away?.goals!==c.away_goals||
    x.fixture?.status?.elapsed!==c.minute||
    norm(x.fixture?.status?.long)!==(c.phase==='1H'?'first half':'second half')||
    !Array.isArray(x.odds))continue;
  const by=new Map(), invalid=new Set(), marketCount=new Map();
  for(const b of x.odds){
   // Conservative exact market names: verify provider IDs against real live catalog before enabling.
   const name=norm(b?.name), market=name==='goals over/under'?'OU':name==='both teams to score'?'BTTS':null;
   if(!market||!Array.isArray(b.values))continue;
   marketCount.set(market,(marketCount.get(market)||0)+1);
   for(const v of b.values){
    const selection=norm(v?.value), line=market==='OU'?numeric(v?.handicap):null;
    if(market==='OU'&&(!['over','under'].includes(selection)||!Number.isFinite(line)||line<0.5||line>6.5||line%1!==0.5))continue;
    if(market==='BTTS'&&(!['yes','no'].includes(selection)||v.handicap!=null))continue;
    const pairKey=market+':'+String(line), key=pairKey+':'+selection, odd=numeric(v.odd);
    if(v.main!==true||v.suspended!==false||!Number.isFinite(odd)||odd<=1||odd>1000||by.has(key)){
     invalid.add(pairKey);continue;
    }
    by.set(key,odd);
   }
  }
  for(const [market,lines,picks] of [['OU',[0.5,1.5,2.5,3.5,4.5,5.5,6.5],['over','under']],['BTTS',[null],['yes','no']]]){
   if(marketCount.get(market)!==1)continue;
   for(const line of lines){
    if(market==='OU'&&c.home_goals+c.away_goals>line||market==='BTTS'&&c.home_goals>0&&c.away_goals>0)continue;
    const pairKey=market+':'+String(line);
    if(invalid.has(pairKey)||!picks.every(k=>by.has(pairKey+':'+k)))continue;
    results.push({fixture_id:c.fixture_id,provider_updated_at:new Date(t).toISOString(),captured_at:new Date(nowMs).toISOString(),
     phase:c.phase,minute:c.minute,home_goals:c.home_goals,away_goals:c.away_goals,market,line,
     selections:picks.map(k=>({selection:k.toUpperCase(),decimal_odds:by.get(pairKey+':'+k)})),
     source:'API_FOOTBALL_LIVE',bookmaker:null});
   }
  }
 }
 return results;
}
