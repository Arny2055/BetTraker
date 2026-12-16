import assert from 'node:assert/strict';
import {normalizeLiveOdds} from '../supabase/staged/v63-live-odds.mjs';
const now=Date.parse('2026-12-16T16:00:00Z');
const c={fixture_id:1,home_id:2,away_id:3,home_goals:0,away_goals:1,phase:'2H',minute:60,observed_at:new Date(now-30000).toISOString()};
const val=(value,handicap,odd)=>({value,handicap,odd,main:true,suspended:false});
const payload={get:'odds/live',errors:[],results:1,paging:{current:1,total:1},response:[{
 fixture:{id:1,status:{long:'Second Half',elapsed:60}},
 teams:{home:{id:2,goals:0},away:{id:3,goals:1}},
 status:{stopped:false,blocked:false,finished:false},
 update:new Date(now-10000).toISOString(),odds:[
 {name:'Goals Over/Under',values:[val('Over','2.5','1.85'),val('Under','2.5','1.96')]},
 {name:'Both Teams To Score',values:[val('Yes',null,'1.8'),val('No',null,'2.1')]}
 ]}]};
let r=normalizeLiveOdds(payload,[c],now);
assert.equal(r.length,2); assert.equal(r[0].line,2.5);assert.equal(r[1].bookmaker,null);
for(const update of [
 p=>p.get='odds',
 p=>p.response[0].status.blocked=true,
 p=>p.response[0].update=new Date(now-121000).toISOString(),
 p=>p.response[0].teams.home.goals=1,
 p=>p.response[0].fixture.status.elapsed=61,
 p=>p.errors={rateLimit:'exceeded'},
 p=>p.paging.total=2,
 p=>p.response[0].status.finished=true
]){let p=structuredClone(payload);update(p);assert.deepEqual(normalizeLiveOdds(p,[c],now),[]);}
let p=structuredClone(payload);p.response[0].odds[0].values[0].suspended=true;
assert.equal(normalizeLiveOdds(p,[c],now).length,1);
p=structuredClone(payload);p.response[0].odds[0].values.push({...p.response[0].odds[0].values[0]});
assert.equal(normalizeLiveOdds(p,[c],now).length,1);
assert.deepEqual(normalizeLiveOdds(payload,[{...c,observed_at:new Date(now-121000).toISOString()}],now),[]);
console.log('PASS: 12 live-odds fixture/guard tests (synthetic, no network)');