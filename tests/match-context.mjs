import assert from 'node:assert/strict';
import {
 CONTEXT_SCHEMA, CONTEXT_MODEL, CONTEXT_BLEND, CONTEXT_FEATURE_NAMES,
 normalizeFinishedFixture, normalizePrematchFixture, assemblePrematchContext, buildContextFeatures,
 scoreMarkets, fitContextModel, predictContext, strategyKey, blendForBot, marketEv, evaluateContext
} from '../supabase/functions/_shared/match-context.mjs';

const iso=x=>new Date(x).toISOString(), day=86400000;
const kickoff=Date.parse('2027-01-01T20:00:00Z');
const decision=iso(kickoff-3*3600000);
const line=(team,coach=team)=>{
  return {team:{id:team},coach:{id:coach},formation:'4-3-3',startXI:Array.from({length:11},(_,i)=>({player:{id:team*100+i+1}}))};
};
const stats=(team,xg)=>({team:{id:team},statistics:[{type:'expected_goals',value:String(xg)},{type:'Shots on Goal',value:4}]});
function raw(fid,k,h,a,status='FT'){
 return {fixture:{id:fid,date:iso(k),status:{short:status},venue:{id:2}},league:{id:39,round:'Regular Season - 17'},
 teams:{home:{id:h},away:{id:a}},score:{fulltime:{home:status==='FT'?2:null,away:status==='FT'?1:null}},
 lineups:[line(h),line(a)],statistics:[stats(h,1.8),stats(a,1.1)]};
}
const target=raw(999,kickoff,11,22,'NS');
const injury={requestedFixtureId:999,success:true,coverage:true,receivedAt:decision,response:[
 {fixture:{id:999},team:{id:11},player:{id:1101,type:'Missing Fixture'}},
 {fixture:{id:999},team:{id:22},player:{id:2201,type:'Questionable'}}
]};
const oldRaw=[];
for(let i=1;i<=15;i++){
 oldRaw.push(raw(100+i,kickoff-i*day*4,11,40+i));
 oldRaw.push(raw(200+i,kickoff-i*day*4-3600000,60+i,22));
}
const historic=oldRaw.map(r=>normalizeFinishedFixture(r,iso(Date.parse(r.fixture.date)+2*3600000)));
const pre=normalizePrematchFixture(target,decision,injury);
const frozen=assemblePrematchContext([pre],decision);
const calendar={fixtureId:pre.fixtureId,home:pre.home,away:pre.away,league:pre.league,kickoff:pre.kickoff,completeThrough:decision,venueComplete:true,allCompetitionsComplete:true,fixtures:historic.map(({fixtureId,home,away,league,kickoff,status,knownAt})=>({fixtureId,home,away,league,kickoff,status,knownAt}))};
const leagueCalendar={...calendar,allCompetitionsComplete:false};
const features=(obs=pre,history=historic,options={})=>buildContextFeatures(assemblePrematchContext([obs],decision),history,{calendar:leagueCalendar,...options});
assert.equal(pre.injuries.home.confirmedMissing[0],1101);
assert.deepEqual(pre.injuries.away.confirmedMissing,[]);
assert.deepEqual(pre.injuries.away.questionable,[2201]);
assert.equal(normalizePrematchFixture(target,iso(kickoff)),null);
assert.equal(normalizeFinishedFixture(target,iso(kickoff+day)),null);
assert.equal(normalizeFinishedFixture(oldRaw[0],oldRaw[0].fixture.date),null);
assert.equal(normalizePrematchFixture(target,decision,{...injury,coverage:false}).injuries,null);
assert.equal(normalizePrematchFixture(target,decision,{...injury,receivedAt:iso(kickoff-day*2)}).injuries,null);
assert.equal(normalizePrematchFixture(target,decision,{...injury,response:[{...injury.response[0],fixture:{id:123}}]}).injuries,null);
assert.deepEqual(normalizePrematchFixture(target,decision,{...injury,response:[]}).injuries.home.confirmedMissing,[]);
const f=features(pre,historic,{window:5,calendar});
assert.equal(f.state,'ready');
assert.deepEqual(f.homeSample,[101,102,103,104,105]);
assert.deepEqual(f.awaySample,[201,202,203,204,205]);
assert.equal(f.homeFeatures.absenceStartsShare,1/11);
assert.equal(f.awayFeatures.doubtfulStartsShare,1/11);
assert.equal(f.homeFeatures.restDays,4);
assert.equal(f.homeFeatures.lineupContinuity,1);
assert.equal(f.homeFeatures.reportedMissingCount,1);
assert.equal(f.awayFeatures.reportedMissingCount,0);
assert.equal(f.homeVector.length,CONTEXT_FEATURE_NAMES.length);
assert.equal(features(pre,historic,{window:10}).homeSample.length,10);
assert.equal(features(pre,historic,{window:15}).awaySample.length,15);
assert.equal(features(pre,historic.slice(0,8)).state,'blocked');
const duplicate=features(pre,[...historic,historic[0]],{window:5});
assert.deepEqual(duplicate.homeSample,f.homeSample);
assert.equal(features(pre,[...historic,{...historic[0],hg:9}]).reason,'home_conflicting_fixture_observations');
const future={...historic[0],fixtureId:888,kickoff:iso(kickoff-day),knownAt:iso(kickoff+day)};
assert.deepEqual(features(pre,[future,...historic]).homeSample,f.homeSample);
const missing=[{...historic[0],homeStats:null},...historic.slice(1)];
assert.equal(features(pre,missing).reason,'home_missing_xg_or_shots');
const noExtras=normalizePrematchFixture({...target,lineups:[]},decision);
assert.equal(features(noExtras,historic).reason,'context_facts_missing');
const early=features(normalizePrematchFixture({...target,lineups:[]},decision,injury),historic);
assert.equal(early.state,'ready');
assert.equal(early.homeFeatures.lineupContinuity,null);
assert.equal(early.homeFeatures.restDays,null);
assert.equal(early.homeFeatures.absenceStartsShare,1/11);
const coachChanged=features(normalizePrematchFixture({...target,lineups:[line(11,89),line(22)]},decision,injury),historic,{calendar});
assert.equal(coachChanged.homeFeatures.coachChanged,1);

// The calendar certifies the actual latest venue games even when the stats archive is sparse.
assert.equal(buildContextFeatures(frozen,historic).reason,'unverified_venue_calendar');
assert.equal(features(pre,historic,{calendar:{...calendar,completeThrough:iso(kickoff-4*3600000)}}).reason,'unverified_venue_calendar');
assert.equal(features(pre,historic,{calendar:{...calendar,fixtureId:123}}).reason,'unverified_venue_calendar');
assert.equal(features(pre,historic,{calendar:{...calendar,fixtures:[...calendar.fixtures,{...calendar.fixtures[0],fixtureId:500,knownAt:iso(kickoff+day)}]}}).reason,'unverified_venue_calendar');
for(const window of [5,10,15]){
 const complete=features(pre,historic,{window});
 assert.equal(complete.state,'ready');
 assert.deepEqual(complete.homeSample,Array.from({length:window},(_,i)=>101+i));
 assert.deepEqual(complete.awaySample,Array.from({length:window},(_,i)=>201+i));
 for(const fid of [101,103,201,203]){
  const absent=features(pre,historic.filter(x=>x.fixtureId!==fid),{window});
  assert.match(absent.reason,/missing_expected_venue_observation/);
 }
}
const mismatchedCalendar={...calendar,fixtures:calendar.fixtures.filter(x=>x.fixtureId!==101)};
assert.equal(features(pre,historic,{calendar:mismatchedCalendar}).reason,'home_calendar_history_mismatch');
const late=iso(kickoff-25*60000),laterCut=iso(kickoff-20*60000);
const earlyOnly=normalizePrematchFixture({...target,lineups:[]},decision,injury);
const lateOnly=normalizePrematchFixture(target,late);
const earlyFrozen=assemblePrematchContext([lateOnly,earlyOnly],decision);
assert.equal(earlyFrozen.homeLineup,null);
assert.equal(earlyFrozen.injuries.observedAt,decision);
const joined=assemblePrematchContext([lateOnly,earlyOnly],laterCut);
assert.equal(joined.decisionCutoff,laterCut);
assert.equal(joined.observedAt,late);
assert.equal(joined.lineupObservedAt,late);
assert.equal(joined.injuries.observedAt,decision);
const joinedFeatures=buildContextFeatures(joined,historic,{calendar:{...calendar,completeThrough:laterCut}});
assert.equal(joinedFeatures.state,'ready');
assert.equal(joinedFeatures.homeFeatures.lineupContinuity,1);
assert.equal(joinedFeatures.homeFeatures.reportedMissingCount,1);
assert.equal(joinedFeatures.coverage.injuryObservedAt,decision);
assert.equal(joinedFeatures.coverage.lineupObservedAt,late);
assert.equal(assemblePrematchContext([lateOnly,{...earlyOnly,home:99}],laterCut).reason,'conflicting_prematch_identity');
assert.equal(assemblePrematchContext([lateOnly,{...lateOnly,homeLineup:{...lateOnly.homeLineup,coach:999}}],laterCut).reason,'conflicting_lineup_observations');
assert.equal(assemblePrematchContext([lateOnly],decision).reason,'no_prematch_observation');
assert.equal(assemblePrematchContext([joined],laterCut).reason,'invalid_prematch_observation');
assert.equal(features(pre,historic,{calendar:{...calendar,fixtures:[...calendar.fixtures,calendar.fixtures[0]]}}).reason,'unverified_venue_calendar');
assert.equal(features(pre,historic.filter(x=>x.fixtureId!==101).concat({...historic[0],knownAt:iso(kickoff+day)})).reason,'home_missing_expected_venue_observation');
assert.equal(features(pre,historic).homeFeatures.restDays,null);
assert.equal(features(pre,historic).homeFeatures.lineupContinuity,null);

// Different source receipt times are not manufactured into an identical timestamp.
const close=(a,b)=>assert.ok(Math.abs(a-b)<1e-10,`${a} != ${b}`);
const p=scoreMarkets(1.7,1.2);
close(p['1']+p.X+p['2'],1);close(p.O+p.U,1);close(p.Y+p.N,1);
close(p.Y,(1-Math.exp(-1.7))*(1-Math.exp(-1.2)));
assert.deepEqual(scoreMarkets(0,0),{'1':0,'2':0,X:1,O:0,U:1,Y:0,N:1});
assert.equal(scoreMarkets(-1,2),null);
assert.equal(scoreMarkets(null,2),null);

// Toy data deliberately demonstrates mechanics only, not real predictive performance.
const records=Array.from({length:6},(_,i)=>{
 const k=kickoff-(30+i)*day, features={...f,fixtureId:300+i,kickoff:iso(k),observedAt:iso(k-3*3600000),decisionCutoff:iso(k-3*3600000)};
 return {features,result:{fixtureId:300+i,kickoff:features.kickoff,knownAt:iso(k+3*3600000),hg:1+i%3,ag:i%2}};
});
const trainOpts={artifactId:'synthetic-only',trainedAt:iso(kickoff-day*15),minFixtures:6};
assert.equal(fitContextModel(records,{...trainOpts,minFixtures:300}).reason,'insufficient_training_fixtures');
assert.equal(fitContextModel([...records,records[0]],trainOpts).reason,'duplicate_training_fixture');
assert.equal(fitContextModel(records,{...trainOpts,trainedAt:iso(kickoff-day*45)}).reason,'invalid_or_future_training_observation');
const artifact=fitContextModel(records,trainOpts);
assert.equal(artifact.state,'research_candidate');
assert.equal(artifact.trainingFixtures,6);
assert.equal(artifact.contextWindow,5);
const context=predictContext(f,artifact);
assert.equal(context.state,'research_candidate');
assert.equal(context.fixtureId,999);
assert.equal(predictContext(f,{...artifact,trainedAt:iso(kickoff+day)}).state,'blocked');
assert.equal(predictContext({...f,homeSample:[101,102,103,104,104]},artifact).state,'blocked');

const base={model:'table_poisson_v1',window:5,fixtureId:999,kickoff:pre.kickoff,observedAt:iso(kickoff-3*3600000-60000),decisionCutoff:decision,
 probabilities:{'1':.45,X:.25,'2':.30,O:.60,U:.40,Y:.60,N:.40}};
const approval={approved:true,modelVersion:CONTEXT_MODEL,artifactId:'synthetic-only',contextWeightBps:7500,approvedAt:iso(kickoff-day)};
const off=blendForBot({enabled:false,base});
assert.equal(off.state,'base');assert.equal(off.probabilities,base.probabilities);
assert.equal(off.strategyKey,strategyKey(base.model,base.window));
const adjusted={...context,probabilities:{'1':.5,X:.2,'2':.3,O:.7,U:.3,Y:.65,N:.35}};
const args={enabled:true,base,context:adjusted,registryApproval:approval,asOf:decision,contextWeightBps:7500};
const on=blendForBot(args);
assert.equal(on.state,'hybrid');
assert.ok(on.strategyKey.includes(CONTEXT_BLEND));
assert.notEqual(on.strategyKey,off.strategyKey);
close(on.probabilities.O,.675);close(on.probabilities.U,.325);
close(on.probabilities.Y,.6375);close(marketEv(on,'O',2),35);
close(on.probabilities['1']+on.probabilities.X+on.probabilities['2'],1);
assert.equal(blendForBot({...args,contextWeightBps:5000}).reason,'context_not_validated');
assert.equal(blendForBot({...args,registryApproval:null}).reason,'context_not_validated');
assert.equal(blendForBot({...args,registryApproval:{...approval,artifactId:'different'}}).reason,'context_not_validated');
assert.equal(blendForBot({...args,context:null}).state,'blocked');
assert.equal(blendForBot({...args,context:{...adjusted,fixtureId:8}}).state,'blocked');
assert.equal(blendForBot({...args,context:{...adjusted,observedAt:iso(kickoff-10*3600000)}}).reason,'stale_context');
assert.equal(blendForBot({...args,context:{...adjusted,observedAt:iso(kickoff-2*3600000)}}).state,'blocked');
assert.equal(blendForBot({...args,asOf:iso(kickoff)}).state,'blocked');
assert.equal(blendForBot({...args,context:{...adjusted,probabilities:{...adjusted.probabilities,O:.9}}}).state,'blocked');
assert.equal(marketEv(blendForBot({...args,context:null}),'O',2),null);
assert.equal(strategyKey('unknown',5),null);
const validation=Array.from({length:4},(_,i)=>{
 const k=kickoff-(i+1)*day,features={...f,fixtureId:800+i,kickoff:iso(k),observedAt:iso(k-3*3600000),decisionCutoff:iso(k-3*3600000)};
 return {features,base:{...base,fixtureId:features.fixtureId,kickoff:features.kickoff,observedAt:iso(k-3*3600000-60000),decisionCutoff:features.decisionCutoff},
 result:{fixtureId:features.fixtureId,kickoff:features.kickoff,knownAt:iso(k+3*3600000),hg:i%3,ag:i%2}};
});
const evalOpts={artifact,validationCutoff:decision,minFixtures:4,contextWeightBps:7500};
const metrics=evaluateContext(validation,evalOpts);
assert.equal(metrics.state,'research_evidence');
assert.equal(metrics.fixtures,4);
assert.equal(evaluateContext(validation.map((r,i)=>i===0?{...r,base:{...r.base,decisionCutoff:iso(Date.parse(r.base.decisionCutoff)+60000)}}:r),evalOpts).reason,'invalid_paired_validation_observation');
assert.equal(evaluateContext(validation.map((r,i)=>i===0?{...r,base:{...r.base,observedAt:iso(Date.parse(r.base.decisionCutoff)+60000)}}:r),evalOpts).reason,'invalid_paired_validation_observation');
assert.equal(metrics.base.O.observedFrequency,0);
assert.ok(Number.isFinite(metrics.hybrid.O.brier));
assert.equal(evaluateContext(validation,{...evalOpts,minFixtures:100}).reason,'insufficient_validation_fixtures');
assert.equal(evaluateContext([...validation,validation[0]],evalOpts).reason,'invalid_paired_validation_observation');
assert.equal(evaluateContext(records.map((r,i)=>({...r,base:{...validation[0].base,fixtureId:r.features.fixtureId,kickoff:r.features.kickoff,observedAt:r.features.observedAt}})),evalOpts).reason,'invalid_paired_validation_observation');
console.log('match-context: all synthetic unit assertions passed; no real-data validation or production approval.');
