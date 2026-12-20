import assert from 'node:assert/strict';
import {evaluate} from '../research/live-intelligence.mjs';
assert.equal(evaluate([],'HT').stage,'insufficient_data');
const base=Date.parse('2025-01-01T00:00:00Z');
const rows=Array.from({length:340},(_,i)=>{
 const kick=base+i*86400000,captured=kick+35*60000,stat=captured-20000;
 return {fid:i+1,odds_feed:i+1,stats_feed:i+1000,kick:new Date(kick).toISOString(),period:'HT',minute:35,stats_minute:35,
 captured_at:new Date(captured).toISOString(),stats_at:new Date(stat).toISOString(),provider_at:new Date(captured-10000).toISOString(),
 settled_at:new Date(kick+120*60000).toISOString(),result_state:i%3?'won':'lost',p_dynamic:0.4,price:2.5,stats_lag_seconds:20,xg_h:i%3?0.9:0.1,xg_a:0.3,shots_h:4,sot_h:2};
});
const future=rows.map(r=>({...r,stats_at:new Date(Date.parse(r.provider_at)+1).toISOString()}));
assert.equal(evaluate(future,'HT').matches,0);
const m=evaluate(rows,'HT');
assert.equal(m.stage,'evaluated_shadow');assert.equal(m.active,false);assert.ok(m.test.baseline.matches>=45);assert.ok(Number.isFinite(m.test.consensus.brier));assert.ok(m.blend>=0&&m.blend<=1);
assert.equal(evaluate(rows,'FT').stage,'insufficient_data');
console.log('offline hazard research and temporal leakage guards passed (synthetic only)');
