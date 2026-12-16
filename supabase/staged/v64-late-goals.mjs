// Staged, network-free. No dispatch or budget activation.
// Input context must be obtained server-side from verified fixture and model data.
import { normalizeLiveOdds } from './v63-live-odds.mjs';
export function evaluateLateGoals(payload, contexts, nowMs) {
 if(!Array.isArray(contexts)||!Number.isFinite(nowMs))return [];
 const eligible=contexts.filter(c=>c?.phase==='2H'&&Number.isInteger(c.minute)&&c.minute>=70&&c.minute<=80&&
  Number.isFinite(Date.parse(c.observed_at))&&nowMs-Date.parse(c.observed_at)>=0&&nowMs-Date.parse(c.observed_at)<=60000&&
  c.strategy_version==='LATE_GOALS_70_80_V1'&&Array.isArray(c.strategies)&&
  Number.isSafeInteger(c.home_goals)&&Number.isSafeInteger(c.away_goals)&&c.home_goals>=0&&c.away_goals>=0);
 const pairs=normalizeLiveOdds(payload,eligible,nowMs), rows=[];
 for(const c of eligible){
  if(eligible.filter(x=>x.fixture_id===c.fixture_id).length!==1)continue;
  for(const m of c.strategies){
   const sum=c.home_goals+c.away_goals;
   const valid=(m?.strategy==='ONE_MORE_GOAL'&&m.market==='OU'&&m.selection==='OVER'&&m.line===sum+0.5&&sum<=6)||
    (m?.strategy==='BTTS_YES'&&m.market==='BTTS'&&m.selection==='YES'&&m.line===null&&((c.home_goals>0&&c.away_goals===0)||(c.away_goals>0&&c.home_goals===0)));
   if(!valid||typeof m.probability!=='number'||!Number.isFinite(m.probability)||m.probability<=0||m.probability>=1||
    c.strategies.filter(x=>x.strategy===m.strategy).length!==1)continue;
   const found=pairs.filter(p=>p.fixture_id===c.fixture_id&&p.market===m.market&&p.line===m.line&&
    p.phase==='2H'&&p.minute===c.minute&&p.home_goals===c.home_goals&&p.away_goals===c.away_goals&&
    nowMs-Date.parse(p.provider_updated_at)>=0&&nowMs-Date.parse(p.provider_updated_at)<=30000&&
    Math.abs(Date.parse(p.provider_updated_at)-Date.parse(c.observed_at))<=30000);
   if(found.length!==1)continue;
   const pair=found[0],selection=pair.selections.find(s=>s.selection===m.selection);
   if(!selection||!Number.isFinite(selection.decimal_odds)||selection.decimal_odds<=1)continue;
   const ev=m.probability*selection.decimal_odds-1;
   rows.push({...pair,strategy:m.strategy,selection:m.selection,probability:m.probability,
    fair_odds:1/m.probability,decimal_odds:selection.decimal_odds,ev,calibrated:false,
    value_status:ev>0?'EV_POSITIVO_EXPERIMENTAL':'EV_NO_POSITIVO',recommendation:false});
  }
 }
 return rows;
}
