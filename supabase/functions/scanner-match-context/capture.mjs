// Pure provider-response handling; only fixture-scoped facts, not qualitative scores.
const pos=x=>Number.isSafeInteger(x)&&x>0;
const validDate=x=>typeof x==='string'&&Number.isFinite(Date.parse(x));
const sameTime=(a,b)=>validDate(a)&&validDate(b)&&Date.parse(a)===Date.parse(b);
function validItem(c){
 return c&&[c.fid,c.h,c.a,c.lid,c.season].every(pos)&&c.h!==c.a&&validDate(c.kick)&&
 ((c.stage==='early'&&c.kind==='injuries')||(['late','final'].includes(c.stage)&&c.kind==='fixture'));
}
export function endpoint(item){
 if(item?.kind==='coverage'&&item.stage==='coverage'&&pos(item.lid)&&pos(item.season))return 'leagues?id='+item.lid+'&season='+item.season;
 if(!validItem(item))throw Error('Invalid capture claim');
 return item.kind==='injuries'?'injuries?fixture='+item.fid:'fixtures?id='+item.fid;
}
const fail=outcome=>({outcome,payload:null});
function bounded(x,top){
 if(typeof x==='string'&&/^\d+(?:\.\d+)?$/.test(x))x=Number(x);
 return typeof x==='number'&&Number.isFinite(x)&&x>=0&&x<=top?x:null;
}
const statBlock=(r,team)=>{
 const found=Array.isArray(r.statistics)?r.statistics.filter(s=>s?.team?.id===team):[];
 if(found.length!==1||!Array.isArray(found[0].statistics))return null;
 const read=(name,max)=>{
   const hits=found[0].statistics.filter(x=>String(x?.type).toLowerCase()===name);
   return hits.length===1?bounded(hits[0].value,max):null;
 };
 const xg=read('expected_goals',30),shots=read('shots on goal',100);
 if(xg===null||shots===null||!Number.isInteger(shots))return null;
 return {team:{id:team},statistics:[{type:'expected_goals',value:xg},{type:'Shots on Goal',value:shots}]};
};
const lineup=(r,team)=>{
 const found=Array.isArray(r.lineups)?r.lineups.filter(s=>s?.team?.id===team):[];
 if(found.length!==1)return null;
 const row=found[0],ids=Array.isArray(row.startXI)?row.startXI.map(x=>x?.player?.id):[];
 if(ids.length!==11||!ids.every(pos)||new Set(ids).size!==11)return null;
 const fm=String(row.formation??'');
 return {team:{id:team},coach:pos(row.coach?.id)?{id:row.coach.id}:null,
  formation:/^\d(?:-\d){2,4}$/.test(fm)&&fm.split('-').reduce((a,b)=>a+Number(b),0)===10?fm:null,
  startXI:ids.map(id=>({player:{id}}))};
};
export function normalizeCapture(c,body,receivedAt){
 const coverage=c?.kind==='coverage'&&c.stage==='coverage'&&pos(c.lid)&&pos(c.season);
 if((!coverage&&!validItem(c))||!validDate(receivedAt))return fail('invalid');
 if(!coverage&&c.stage!=='final'&&Date.parse(receivedAt)>=Date.parse(c.kick))return fail('invalid');
 if(c.stage==='final'&&Date.parse(receivedAt)<Date.parse(c.kick)+90*60000)return fail('invalid');
 if(!body||!Array.isArray(body.response)||!Number.isInteger(body.results)||body.results!==body.response.length||
    !body.errors||typeof body.errors!=='object'||Object.keys(body.errors).length||
    !body.paging||!Number.isInteger(body.paging.total)||body.paging.total>1||body.paging.current!==1)return fail('provider_error');
 if(coverage){
   if(body.response.length!==1||body.response[0]?.league?.id!==c.lid)return fail('unavailable');
   const seasons=body.response[0]?.seasons;
   const matching=Array.isArray(seasons)?seasons.filter(s=>s.year===c.season):[];
   if(matching.length!==1)return fail('unavailable');
   const cv=matching[0].coverage;
   if(typeof cv?.injuries!=='boolean'||typeof cv?.fixtures?.lineups!=='boolean'||typeof cv?.fixtures?.statistics_fixtures!=='boolean')return fail('unavailable');
   return {outcome:'ok',payload:{kind:'coverage',lid:c.lid,season:c.season,injuries:cv.injuries,lineups:cv.fixtures.lineups,statistics:cv.fixtures.statistics_fixtures}};
 }
 const base={fixtureId:c.fid,kind:c.kind,stage:c.stage};
 if(c.kind==='injuries'){
   if(body.response.length>200)return fail('invalid');
   const rows=[],seen=new Map();
   for(const r of body.response){
     const p=r?.player?.id,t=r?.team?.id,type=r?.player?.type;
     if(r?.fixture?.id!==c.fid||![c.h,c.a].includes(t)||!pos(p)||!['Missing Fixture','Questionable'].includes(type))return fail('invalid');
     const key=t+':'+p;if(seen.has(key)&&seen.get(key)!==type)return fail('invalid');
     if(!seen.has(key))rows.push({fixture:{id:c.fid},team:{id:t},player:{id:p,type}});
     seen.set(key,type);
   }
   // Scope coverage confirmed by the private per-season allowlist before claiming.
   return {outcome:'ok',payload:{...base,response:rows,reportedOnly:true,coverage:true}};
 }
 if(body.response.length!==1)return fail('unavailable');
 const r=body.response[0];
 if(r?.fixture?.id!==c.fid||!sameTime(r.fixture.date,c.kick)||r.league?.id!==c.lid||
    r.league?.season!==c.season||r.teams?.home?.id!==c.h||r.teams?.away?.id!==c.a||
    r.fixture?.status?.short!==(c.stage==='final'?'FT':'NS'))return fail('invalid');
 const ls=[lineup(r,c.h),lineup(r,c.a)].filter(Boolean);
 const ss=c.stage==='final'?[statBlock(r,c.h),statBlock(r,c.a)].filter(Boolean):[];
 const hg=c.stage==='final'?bounded(r.score?.fulltime?.home,30):null,ag=c.stage==='final'?bounded(r.score?.fulltime?.away,30):null;
 if(c.stage==='final'&&(!Number.isInteger(hg)||!Number.isInteger(ag)))return fail('invalid');
 if(c.stage==='late'&&ls.length!==2)return fail('unavailable');
 return {outcome:'ok',payload:{...base,fixture:{fixture:{id:c.fid,date:new Date(Date.parse(c.kick)).toISOString(),
  status:{short:c.stage==='final'?'FT':'NS'}},league:{id:c.lid,season:c.season},teams:{home:{id:c.h},away:{id:c.a}},
  score:{fulltime:{home:hg,away:ag}},lineups:ls,statistics:ss}}};
}
export function remainingHeader(s){
 return typeof s==='string'&&/^\d+$/.test(s)&&Number.isSafeInteger(Number(s))?Number(s):null;
}

// Convert persisted rows (trusted server read only) to Phase A's fixture-shaped inputs.
// Do not substitute later lineup details into an early injury-only observation.
export function archivedInput(row){
 if(!row||!validDate(row.observed_at)||!validDate(row.kick)||!pos(row.fid)||!pos(row.h)||!pos(row.a)||!pos(row.lid))return null;
 const identity={fixture:{id:row.fid,date:row.kick,status:{short:'NS'}},league:{id:row.lid,season:row.season},
  teams:{home:{id:row.h},away:{id:row.a}}};
 if(row.stage==='early'&&row.kind==='injuries'&&row.outcome==='ok'&&row.payload?.coverage===true&&
   Array.isArray(row.payload.response)&&Date.parse(row.observed_at)<Date.parse(row.kick)){
   return {mode:'prematch',raw:identity,receivedAt:row.observed_at,injurySnapshot:{requestedFixtureId:row.fid,
    success:true,coverage:true,receivedAt:row.observed_at,response:row.payload.response}};
 }
 if(['late','final'].includes(row.stage)&&row.kind==='fixture'&&row.outcome==='ok'&&row.payload?.fixture){
   return {mode:row.stage==='late'?'prematch':'finished',raw:row.payload.fixture,receivedAt:row.observed_at};
 }
 if(!row.stage&&validDate(row.source_fetched_at)&&Date.parse(row.source_fetched_at)<=Date.parse(row.observed_at)&&
   Date.parse(row.source_fetched_at)>=Date.parse(row.kick)+90*60000&&Array.isArray(row.payload?.teams)&&
   Number.isInteger(row.hg)&&row.hg>=0&&Number.isInteger(row.ag)&&row.ag>=0){
   identity.fixture.status.short='FT';
   return {mode:'finished',raw:{...identity,score:{fulltime:{home:row.hg,away:row.ag}},statistics:row.payload.teams},
    receivedAt:row.observed_at}; // safe archive date, not historical result availability
 }
 return null;
}
