import assert from 'node:assert/strict';
import {evaluateLateGoals} from '../supabase/staged/v64-late-goals.mjs';
const now=Date.parse('2026-12-16T16:00:00Z');
const context={fixture_id:1,home_id:2,away_id:3,home_goals:2,away_goals:0,phase:'2H',minute:75,observed_at:new Date(now-20000).toISOString(),
 strategy_version:'LATE_GOALS_70_80_V1',strategies:[
 {strategy:'ONE_MORE_GOAL',market:'OU',line:2.5,selection:'OVER',probability:0.4},
 {strategy:'BTTS_YES',market:'BTTS',line:null,selection:'YES',probability:0.25}
 ]};
const val=(value,handicap,odd)=>({value,handicap,odd,main:true,suspended:false});
const payload={get:'odds/live',errors:[],results:1,paging:{current:1,total:1},response:[{
 fixture:{id:1,status:{long:'Second Half',elapsed:75}},teams:{home:{id:2,goals:2},away:{id:3,goals:0}},
 status:{stopped:false,blocked:false,finished:false},update:new Date(now-10000).toISOString(),odds:[
 {name:'Goals Over/Under',values:[val('Over','2.5','2.8'),val('Under','2.5','1.5'),val('Over','3.5','5'),val('Under','3.5','1.1')]},
 {name:'Both Teams To Score',values:[val('Yes',null,'3.5'),val('No',null,'1.3')]}]}]};
let x=evaluateLateGoals(payload,[context],now);
assert.equal(x.length,2);assert.equal(x[0].line,2.5);assert.ok(Math.abs(x[0].ev-.12)<1e-9);assert.equal(x[0].value_status,'EV_POSITIVO_EXPERIMENTAL');
assert.ok(Math.abs(x[1].ev-(-.125))<1e-9);assert.equal(x[1].value_status,'EV_NO_POSITIVO');assert.equal(x[0].recommendation,false);
for(const minute of [69,70,80,81]){const p=structuredClone(payload);p.response[0].fixture.status.elapsed=minute;assert.equal(evaluateLateGoals(p,[{...context,minute}],now).length,minute>=70&&minute<=80?2:0);}
assert.deepEqual(evaluateLateGoals(payload,[{...context,observed_at:new Date(now-61000).toISOString()}],now),[]);
const p=structuredClone(payload);p.response[0].update=new Date(now-31000).toISOString();assert.deepEqual(evaluateLateGoals(p,[context],now),[]);
const bad=structuredClone(context);bad.strategies[0].line=3.5;assert.equal(evaluateLateGoals(payload,[bad],now).length,1);
assert.deepEqual(evaluateLateGoals(payload,[context,context],now),[]);
const zero=structuredClone(context);zero.home_goals=0;zero.strategies=[context.strategies[1]];const z=structuredClone(payload);z.response[0].teams.home.goals=0;assert.deepEqual(evaluateLateGoals(z,[zero],now),[]);
console.log('PASS: late goals strategy/EV, boundaries, quote freshness, wrong line and BTTS guards');
