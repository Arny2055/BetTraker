// Pure contextual inference prototype (Issue #141). No network, database writes or signal emission.
// Inputs must be persisted provider observations, not reconstructed future information.
export const CONTEXT_SCHEMA = 'api-football-context-v1';
export const CONTEXT_BLEND = 'context-blend-v2';
export const CONTEXT_MODEL = 'context-xg-squad-poisson-v2';
const MARKETS = ['1','X','2','O','U','Y','N'];
const BASE_MODELS = new Set(['geo_poisson_v1','force_poisson_v1','table_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1']);
const DAY = 86400000;
const num = x => typeof x === 'number' && Number.isFinite(x) ? x : typeof x === 'string' && /^\d+(?:\.\d+)?$/.test(x.trim()) ? Number(x) : null;
const id = x => Number.isSafeInteger(num(x)) && num(x) > 0 ? num(x) : null;
const timestamp = x => typeof x === 'string' && Number.isFinite(Date.parse(x)) && /(?:Z|[+-]\d\d:\d\d)$/.test(x) ? Date.parse(x) : null;
const when = x => new Date(x).toISOString();
const sameTime = (a,b) => timestamp(a) !== null && timestamp(a) === timestamp(b);
const sum = xs => xs.reduce((a,b)=>a+b,0);
const average = xs => sum(xs)/xs.length;
const finiteRange = (v,min,max) => typeof v === 'number' && Number.isFinite(v) && v >= min && v <= max;
const goal = x => Number.isSafeInteger(num(x)) && finiteRange(num(x),0,30) ? num(x) : null;
const unique = xs => [...new Set(xs)];
const fail = reason => ({state:'blocked',reason});

function fixtureIdentity(raw) {
  const fixtureId=id(raw?.fixture?.id),home=id(raw?.teams?.home?.id),away=id(raw?.teams?.away?.id);
  const kick=timestamp(raw?.fixture?.date),league=id(raw?.league?.id);
  return fixtureId && home && away && home!==away && league && kick!==null
    ? {fixtureId,home,away,league,kickoff:when(kick),status:raw.fixture.status?.short??null,round:typeof raw.league?.round==='string'?raw.league.round:null,venue:id(raw.fixture?.venue?.id)} : null;
}
function oneLineup(raw,team) {
  const entries=Array.isArray(raw?.lineups)?raw.lineups.filter(x=>id(x?.team?.id)===team):[];
  if(entries.length!==1)return null;
  const entry=entries[0],players=(Array.isArray(entry.startXI)?entry.startXI:[]).map(x=>id(x?.player?.id));
  if(players.length!==11||players.includes(null)||unique(players).length!==11)return null;
  const fm=typeof entry.formation==='string'&&/^\d(?:-\d){2,4}$/.test(entry.formation)?entry.formation.split('-').map(Number):[];
  const formation=fm.length&&sum(fm)===10&&fm.every(n=>n>0)?entry.formation:null;
  return {starters:[...players].sort((a,b)=>a-b),formation,defenders:formation?fm[0]:null,coach:id(entry.coach?.id)};
}
function oneStats(raw,team) {
  const blocks=Array.isArray(raw?.statistics)?raw.statistics.filter(t=>id(t?.team?.id)===team):[];
  if(blocks.length!==1||!Array.isArray(blocks[0].statistics))return null;
  const read=(kind,hi)=>{
    const entries=blocks[0].statistics.filter(s=>String(s?.type||'').toLowerCase()===kind);
    const value=entries.length===1?num(entries[0].value):null;
    return finiteRange(value,0,hi)?value:null;
  };
  const xg=read('expected_goals',30),shotsOnGoal=read('shots on goal',100);
  return xg!==null&&shotsOnGoal!==null?{xg,shotsOnGoal}:null;
}
// A historical result is visible only after the provider confirmed FT and this observation was received.
export function normalizeFinishedFixture(raw,receivedAt) {
  const f=fixtureIdentity(raw),at=timestamp(receivedAt);
  if(!f||f.status!=='FT'||at===null||at<timestamp(f.kickoff)+90*60000)return null;
  const hg=goal(raw?.score?.fulltime?.home),ag=goal(raw?.score?.fulltime?.away);
  if(hg===null||ag===null)return null;
  return {...f,schema:CONTEXT_SCHEMA,source:'api-football:fixtures',knownAt:when(at),hg,ag,
    homeStats:oneStats(raw,f.home),awayStats:oneStats(raw,f.away),
    homeLineup:oneLineup(raw,f.home),awayLineup:oneLineup(raw,f.away)};
}
// The caller must attest successful, fixture-scoped API request and actual coverage.
// [] means no reported absences, never proof that every player is fit.
function injuriesForFixture(f,snapshot,asOf) {
  if(!snapshot||snapshot.success!==true||snapshot.coverage!==true||id(snapshot.requestedFixtureId)!==f.fixtureId||
      timestamp(snapshot.receivedAt)===null||timestamp(snapshot.receivedAt)>asOf||
      asOf-timestamp(snapshot.receivedAt)>24*60*60000||!Array.isArray(snapshot.response))return null;
  const perTeam=new Map([[f.home,new Map()],[f.away,new Map()]]);
  for(const row of snapshot.response){
    const team=id(row?.team?.id),player=id(row?.player?.id),fid=id(row?.fixture?.id);
    if(fid!==f.fixtureId||!perTeam.has(team)||player===null)return null;
    const type=String(row?.player?.type||'').trim().toLowerCase();
    if(!['missing fixture','questionable'].includes(type))return null;
    const map=perTeam.get(team);
    if(map.has(player)&&map.get(player)!==type)return null;
    map.set(player,type);
  }
  const report=team=>{
    const items=[...perTeam.get(team)];
    return {confirmedMissing:items.filter(([,v])=>v==='missing fixture').map(([p])=>p).sort((a,b)=>a-b),
      questionable:items.filter(([,v])=>v==='questionable').map(([p])=>p).sort((a,b)=>a-b)};
  };
  return {observedAt:when(timestamp(snapshot.receivedAt)),home:report(f.home),away:report(f.away)};
}
export function normalizePrematchFixture(raw,receivedAt,injurySnapshot=null) {
  const f=fixtureIdentity(raw),at=timestamp(receivedAt);
  if(!f||f.status!=='NS'||at===null||at>=timestamp(f.kickoff))return null;
  return {...f,schema:CONTEXT_SCHEMA,source:'api-football:fixtures',observedAt:when(at),
    homeLineup:oneLineup(raw,f.home),awayLineup:oneLineup(raw,f.away),
    injuries:injuriesForFixture(f,injurySnapshot,at)};
}
// Freeze independently received observations as of a common decision cutoff.
// Inputs are normalized trusted archive rows for the same fixture/kickoff, never future data.
export function assemblePrematchContext(observations,decisionCutoff) {
  const cut=timestamp(decisionCutoff);
  if(cut===null||!Array.isArray(observations)||!observations.length)return fail('invalid_decision_cutoff');
  if(observations.some(o=>!o||o.schema!==CONTEXT_SCHEMA||o.status!=='NS'||o.decisionCutoff!==undefined||
    id(o.fixtureId)!==o.fixtureId||id(o.home)!==o.home||id(o.away)!==o.away||o.home===o.away||id(o.league)!==o.league||timestamp(o.observedAt)===null||
    timestamp(o.kickoff)===null||timestamp(o.observedAt)>=timestamp(o.kickoff)))return fail('invalid_prematch_observation');
  const visible=observations.filter(o=>timestamp(o.observedAt)<=cut).sort((a,b)=>timestamp(b.observedAt)-timestamp(a.observedAt));
  const last=visible[0];
  if(!last||cut>=timestamp(last.kickoff))return fail('no_prematch_observation');
  if(visible.some(o=>o.fixtureId!==last.fixtureId||o.home!==last.home||o.away!==last.away||o.league!==last.league||!sameTime(o.kickoff,last.kickoff)))
    return fail('conflicting_prematch_identity');
  const lineups=visible.filter(o=>o.homeLineup||o.awayLineup);
  const newestLineup=lineups[0];
  if(newestLineup&&lineups.some(o=>sameTime(o.observedAt,newestLineup.observedAt)&&
    JSON.stringify([o.homeLineup,o.awayLineup])!==JSON.stringify([newestLineup.homeLineup,newestLineup.awayLineup])))
    return fail('conflicting_lineup_observations');
  if(visible.some(o=>o.injuries&&(timestamp(o.injuries.observedAt)===null||timestamp(o.injuries.observedAt)>timestamp(o.observedAt))))
    return fail('invalid_injury_timestamp');
  const injuries=visible.map(o=>o.injuries).filter(i=>i&&cut-timestamp(i.observedAt)<=24*60*60000)
    .sort((a,b)=>timestamp(b.observedAt)-timestamp(a.observedAt));
  const newestInjury=injuries[0];
  if(newestInjury&&injuries.some(i=>sameTime(i.observedAt,newestInjury.observedAt)&&JSON.stringify(i)!==JSON.stringify(newestInjury)))
    return fail('conflicting_injury_observations');
  return {...last,decisionCutoff:when(cut),homeLineup:newestLineup?.homeLineup??null,
    awayLineup:newestLineup?.awayLineup??null,lineupObservedAt:newestLineup?.observedAt??null,injuries:newestInjury??null};
}
const sameFixture=(a,b)=>a.fixtureId===b.fixtureId&&a.home===b.home&&a.away===b.away&&a.league===b.league&&sameTime(a.kickoff,b.kickoff);
const chronological=(a,b)=>timestamp(b.kickoff)-timestamp(a.kickoff)||b.fixtureId-a.fixtureId;
// The trusted server must attest completeness from a calendar INDEPENDENT of the stats archive.
// completeThrough is the decision cutoff, not a source receipt time. All entries must be known FT by that cutoff.
function checkedCalendar(calendar,fixture) {
  const cut=timestamp(fixture.decisionCutoff);
  if(!calendar||calendar.venueComplete!==true||!sameFixture(calendar,fixture)||!sameTime(calendar.completeThrough,fixture.decisionCutoff)||
    !Array.isArray(calendar.fixtures))return null;
  const ids=new Set();
  for(const x of calendar.fixtures){
    if(!x||id(x.fixtureId)!==x.fixtureId||id(x.home)!==x.home||id(x.away)!==x.away||x.home===x.away||id(x.league)!==x.league||
      x.fixtureId===fixture.fixtureId||ids.has(x.fixtureId)||x.status!=='FT'||timestamp(x.kickoff)===null||
      timestamp(x.knownAt)===null||timestamp(x.knownAt)>cut||timestamp(x.knownAt)<timestamp(x.kickoff)+90*60000||
      ![x.home,x.away].some(t=>t===fixture.home||t===fixture.away))return null;
    ids.add(x.fixtureId);
  }
  return calendar;
}
function lineupOf(row,team){return row.home===team?row.homeLineup:row.awayLineup;}
function teamEvidence(team,venue,fixture,history,window,calendar){
  const cut=timestamp(fixture.decisionCutoff),kick=timestamp(fixture.kickoff);
  const relevant=history.filter(x=>x?.schema===CONTEXT_SCHEMA&&x.status==='FT'&&x.fixtureId!==fixture.fixtureId&&
    (x.home===team||x.away===team)&&timestamp(x.knownAt)!==null&&timestamp(x.knownAt)<=cut&&
    timestamp(x.kickoff)!==null&&timestamp(x.kickoff)+90*60000<=timestamp(x.knownAt));
  // Use the last capture available before the cutoff for a fixture. A conflicting result/calendar is not usable.
  const byId=new Map(),conflict=new Set();
  for(const x of relevant){
    const old=byId.get(x.fixtureId);
    if(old&&(!sameTime(old.kickoff,x.kickoff)||old.hg!==x.hg||old.ag!==x.ag||old.home!==x.home||old.away!==x.away||old.league!==x.league)){
      conflict.add(x.fixtureId);continue;
    }
    // For equally timed duplicate records, reject inconsistent data rather than choosing by input order.
    if(old&&sameTime(old.knownAt,x.knownAt)&&JSON.stringify(old)!==JSON.stringify(x)){conflict.add(x.fixtureId);continue;}
    if(!old||timestamp(x.knownAt)>timestamp(old.knownAt))byId.set(x.fixtureId,x);
  }
  if(conflict.size)return fail('conflicting_fixture_observations');
  const expected=calendar.fixtures.filter(x=>x.home===team||x.away===team).sort(chronological);
  const expectedVenue=expected.filter(x=>x.league===fixture.league&&(venue==='home'?x.home===team:x.away===team)).slice(0,window);
  if(expectedVenue.length!==window)return fail('insufficient_venue_history');
  const availableVenue=[...byId.values()].filter(x=>x.league===fixture.league&&(venue==='home'?x.home===team:x.away===team)).sort(chronological).slice(0,window);
  const cohort=expectedVenue.map(x=>byId.get(x.fixtureId));
  if(cohort.some((x,i)=>!x||!sameFixture(x,expectedVenue[i])))return fail('missing_expected_venue_observation');
  if(availableVenue.some((x,i)=>!sameFixture(x,expectedVenue[i])))return fail('calendar_history_mismatch');
  const perf=cohort.map(x=>x.home===team?[x.homeStats,x.awayStats]:[x.awayStats,x.homeStats]);
  if(perf.some(([a,b])=>!a||!b||![a.xg,b.xg].every(v=>finiteRange(v,0,30))||![a.shotsOnGoal,b.shotsOnGoal].every(v=>finiteRange(v,0,100))))return fail('missing_xg_or_shots');
  const recentLineups=cohort.map(x=>lineupOf(x,team));
  const current=(venue==='home'?fixture.homeLineup:fixture.awayLineup);
  // A league-only calendar cannot prove the most recent match across competitions.
  const lastExpected=calendar.allCompetitionsComplete===true?expected[0]:null;
  const lastGame=lastExpected?byId.get(lastExpected.fixtureId):null;
  const last=lastGame&&sameFixture(lastGame,lastExpected)?lineupOf(lastGame,team):null;
  if(lastExpected&&[...byId.values()].some(x=>chronological(x,lastExpected)<0))return fail('calendar_history_mismatch');
  const injury=fixture.injuries?.[venue]??null;
  const availabilityValid=injury&&recentLineups.every(l=>Array.isArray(l?.starters)&&l.starters.length===11);
  const share=ids=>sum(recentLineups.map(l=>l.starters.filter(p=>ids.includes(p)).length))/(window*11);
  const rest=lastExpected?(kick-timestamp(lastExpected.kickoff))/DAY:null;
  return {state:'ready',sample:cohort.map(x=>x.fixtureId),lastFixture:lastExpected?.fixtureId??null,
    features:{xgFor:average(perf.map(([a])=>a.xg)),xgAgainst:average(perf.map(([,b])=>b.xg)),
      shotsFor:average(perf.map(([a])=>a.shotsOnGoal)),shotsAgainst:average(perf.map(([,b])=>b.shotsOnGoal)),
      restDays:finiteRange(rest,0,365)?rest:null,
      reportedMissingCount:injury?injury.confirmedMissing.length:null,reportedQuestionableCount:injury?injury.questionable.length:null,
      absenceStartsShare:availabilityValid?share(injury.confirmedMissing):null,
      doubtfulStartsShare:availabilityValid?share(injury.questionable):null,
      lineupContinuity:current&&last?current.starters.filter(p=>last.starters.includes(p)).length/11:null,
      formationDefenders:current?.defenders??null,coachChanged:current?.coach&&last?.coach?Number(current.coach!==last.coach):null}};
}
const FEATURES=['xgFor','xgAgainst','shotsFor','shotsAgainst','restDays','reportedMissingCount','reportedQuestionableCount','absenceStartsShare','doubtfulStartsShare','lineupContinuity','formationDefenders','coachChanged'];
export const CONTEXT_FEATURE_NAMES=['homeSide',...['own','opponent'].flatMap(side=>FEATURES.flatMap(k=>[side+'.'+k,side+'.'+k+'.missing']))];
function vector(own,opponent,home) {
  return [home?1:0,...[own,opponent].flatMap(f=>FEATURES.flatMap(k=>[f[k],f[k]===null?1:0]))];
}
export function buildContextFeatures(fixture,history,{window=5,calendar=null}={}) {
  if(!fixture||fixture.schema!==CONTEXT_SCHEMA||fixture.status!=='NS'||!Array.isArray(history)||
      ![5,10,15].includes(window)||timestamp(fixture.observedAt)===null||timestamp(fixture.kickoff)===null||
      timestamp(fixture.decisionCutoff)===null||timestamp(fixture.observedAt)>timestamp(fixture.decisionCutoff)||
      timestamp(fixture.decisionCutoff)>=timestamp(fixture.kickoff)||
      ((fixture.homeLineup||fixture.awayLineup)&&(timestamp(fixture.lineupObservedAt)===null||timestamp(fixture.lineupObservedAt)>timestamp(fixture.observedAt)))||
      (fixture.injuries&&(timestamp(fixture.injuries.observedAt)===null||timestamp(fixture.injuries.observedAt)>timestamp(fixture.observedAt)||
        timestamp(fixture.decisionCutoff)-timestamp(fixture.injuries.observedAt)>24*60*60000)))return fail('invalid_prematch_context');
  if(!checkedCalendar(calendar,fixture))return fail('unverified_venue_calendar');
  const h=teamEvidence(fixture.home,'home',fixture,history,window,calendar);
  const a=teamEvidence(fixture.away,'away',fixture,history,window,calendar);
  if(h.state!=='ready'||a.state!=='ready')return fail(h.state!=='ready'?'home_'+h.reason:'away_'+a.reason);
  // A context score must contain actual contextual information for BOTH teams, not only xG/shots.
  const hasContext=f=>['restDays','reportedMissingCount','lineupContinuity','formationDefenders','coachChanged'].some(k=>f[k]!==null);
  if(!hasContext(h.features)||!hasContext(a.features))return fail('context_facts_missing');
  const base={schema:CONTEXT_SCHEMA,fixtureId:fixture.fixtureId,league:fixture.league,home:fixture.home,away:fixture.away,kickoff:fixture.kickoff,observedAt:fixture.observedAt,decisionCutoff:fixture.decisionCutoff,window};
  return {...base,state:'ready',homeFeatures:h.features,awayFeatures:a.features,homeSample:h.sample,awaySample:a.sample,
    homeVector:vector(h.features,a.features,true),awayVector:vector(a.features,h.features,false),
    coverage:{homeLineup:!!fixture.homeLineup,awayLineup:!!fixture.awayLineup,reportedInjuries:!!fixture.injuries,venueCalendarComplete:true,calendarComplete:calendar.allCompetitionsComplete===true,
      injuryObservedAt:fixture.injuries?.observedAt??null,lineupObservedAt:fixture.lineupObservedAt??null}};
}
function marketVector(p) {
  if(!p||MARKETS.some(k=>!finiteRange(p[k],0,1)))return null;
  if(Math.abs(p['1']+p.X+p['2']-1)>1e-7||Math.abs(p.O+p.U-1)>1e-7||Math.abs(p.Y+p.N-1)>1e-7)return null;
  return Object.fromEntries(MARKETS.map(k=>[k,p[k]]));
}
export function scoreMarkets(homeLambda,awayLambda) {
  if(!finiteRange(homeLambda,0,12)||!finiteRange(awayLambda,0,12))return null;
  let h=Math.exp(-homeLambda),a=Math.exp(-awayLambda),hc=0,ac=0,hw=0,aw=0,draw=0;
  for(let i=0;i<=100;i++){
    hw+=h*ac;aw+=a*hc;draw+=h*a;hc+=h;ac+=a;
    h*=homeLambda/(i+1);a*=awayLambda/(i+1);
  }
  const mass=hw+aw+draw;
  if(!finiteRange(mass,1-1e-10,1+1e-10))return null;
  const total=homeLambda+awayLambda,under=Math.exp(-total)*(1+total+total*total/2);
  const yes=(-Math.expm1(-homeLambda))*(-Math.expm1(-awayLambda));
  return marketVector({'1':hw/mass,X:draw/mass,'2':aw/mass,O:1-under,U:under,Y:yes,N:1-yes});
}
function validVectors(f) {
  return f?.state==='ready'&&f.schema===CONTEXT_SCHEMA&&[5,10,15].includes(f.window)&&f.coverage?.venueCalendarComplete===true&&
    [f.homeSample,f.awaySample].every(s=>Array.isArray(s)&&s.length===f.window&&unique(s).length===f.window&&s.every(v=>id(v)===v))&&
    id(f.fixtureId)!==null&&timestamp(f.kickoff)!==null&&timestamp(f.observedAt)!==null&&timestamp(f.decisionCutoff)!==null&&timestamp(f.observedAt)<=timestamp(f.decisionCutoff)&&timestamp(f.decisionCutoff)<timestamp(f.kickoff)&&
    [f.homeVector,f.awayVector].every(v=>Array.isArray(v)&&v.length===CONTEXT_FEATURE_NAMES.length&&v.every(x=>x===null||typeof x==='number'&&Number.isFinite(x)));
}
const dot=(a,b)=>sum(a.map((x,i)=>x*b[i]));
// Mean imputation is fitted solely to training rows; missing flags remain explicit features.
function standardize(rows) {
  return CONTEXT_FEATURE_NAMES.map((_,i)=>{
    const known=rows.map(r=>r.x[i]).filter(x=>x!==null);
    const mean=known.length?average(known):0;
    const sd=known.length?Math.sqrt(average(known.map(x=>(x-mean)**2))):0;
    return {mean,scale:sd>1e-8?sd:1};
  });
}
function applyScale(x,scaler){return [1,...x.map((v,i)=>v===null?0:(v-scaler[i].mean)/scaler[i].scale)];}
function checkedResult(features,result,limit){
  return result&&id(result.fixtureId)===features.fixtureId&&sameTime(result.kickoff,features.kickoff)&&
    goal(result.hg)!==null&&goal(result.ag)!==null&&timestamp(result.knownAt)!==null&&
    timestamp(result.knownAt)>=timestamp(features.kickoff)+90*60000&&timestamp(result.knownAt)<=limit;
}
// For offline research only. Eligibility is not inferred merely from fitting a model.
export function fitContextModel(records,{artifactId,trainedAt,minFixtures=300,iterations=800,l2=.1,learningRate=.03}={}) {
  const at=timestamp(trainedAt);
  if(!Array.isArray(records)||typeof artifactId!=='string'||!/^[-a-zA-Z0-9_.]{1,80}$/.test(artifactId)||at===null||
    !Number.isSafeInteger(minFixtures)||minFixtures<3||!Number.isSafeInteger(iterations)||iterations<1||iterations>5000||
    !finiteRange(l2,.0001,10)||!finiteRange(learningRate,.0001,.1))return fail('invalid_training_parameters');
  if(records.length<minFixtures)return fail('insufficient_training_fixtures');
  if(records.some(r=>!validVectors(r?.features)||!checkedResult(r.features,r.result,at)))return fail('invalid_or_future_training_observation');
  if(unique(records.map(r=>r.features.fixtureId)).length!==records.length)return fail('duplicate_training_fixture');
  const windows=unique(records.map(r=>r.features.window));
  if(windows.length!==1)return fail('mixed_context_windows');
  const raw=records.flatMap(({features:f,result:r})=>[{x:f.homeVector,y:goal(r.hg)},{x:f.awayVector,y:goal(r.ag)}]);
  const scaler=standardize(raw),rows=raw.map(r=>({x:applyScale(r.x,scaler),y:r.y}));
  const coefficients=Array(CONTEXT_FEATURE_NAMES.length+1).fill(0);
  coefficients[0]=Math.log(Math.max(.05,average(rows.map(r=>r.y))));
  // Ridge-regularized log-link Poisson regression; the coefficients are fitted, not hand-picked.
  for(let step=0;step<iterations;step++){
    const g=Array(coefficients.length).fill(0);
    for(const r of rows){
      const eta=dot(coefficients,r.x);
      if(!Number.isFinite(eta)||Math.abs(eta)>20)return fail('training_diverged');
      const residual=Math.exp(eta)-r.y;
      for(let j=0;j<g.length;j++)g[j]+=residual*r.x[j];
    }
    for(let j=0;j<g.length;j++)coefficients[j]-=learningRate*(g[j]/rows.length+(j===0?0:l2*coefficients[j]));
  }
  if(!coefficients.every(Number.isFinite))return fail('training_diverged');
  return {state:'research_candidate',version:CONTEXT_MODEL,artifactId,trainedAt:when(at),trainingFixtures:records.length,
    contextWindow:windows[0],features:CONTEXT_FEATURE_NAMES.slice(),scaler,coefficients};
}
export function predictContext(features,artifact) {
  if(!validVectors(features)||artifact?.state!=='research_candidate'||artifact.version!==CONTEXT_MODEL||
    artifact.contextWindow!==features.window||timestamp(artifact.trainedAt)===null||timestamp(artifact.trainedAt)>timestamp(features.decisionCutoff)||
    JSON.stringify(artifact.features)!==JSON.stringify(CONTEXT_FEATURE_NAMES)||!Array.isArray(artifact.scaler)||artifact.scaler.length!==CONTEXT_FEATURE_NAMES.length||
    !artifact.scaler.every(s=>Number.isFinite(s?.mean)&&Number.isFinite(s?.scale)&&s.scale>0)||
    !Array.isArray(artifact.coefficients)||artifact.coefficients.length!==CONTEXT_FEATURE_NAMES.length+1||!artifact.coefficients.every(Number.isFinite))return fail('unusable_context_artifact');
  const predict=x=>{
    const v=applyScale(x,artifact.scaler);
    if(v.some(z=>!Number.isFinite(z)||Math.abs(z)>8))return null;
    const lambda=Math.exp(dot(artifact.coefficients,v));
    return finiteRange(lambda,0,12)?lambda:null;
  };
  const homeLambda=predict(features.homeVector),awayLambda=predict(features.awayVector),probabilities=scoreMarkets(homeLambda,awayLambda);
  if(!probabilities)return fail('outside_context_model_support');
  return {state:'research_candidate',schema:CONTEXT_SCHEMA,version:CONTEXT_MODEL,artifactId:artifact.artifactId,trainedAt:artifact.trainedAt,
    fixtureId:features.fixtureId,kickoff:features.kickoff,observedAt:features.observedAt,decisionCutoff:features.decisionCutoff,window:features.window,
    homeLambda,awayLambda,probabilities,coverage:features.coverage};
}
const validWeight=w=>Number.isInteger(w)&&w>0&&w<10000;
export function strategyKey(baseModel,window,{enabled,artifactId,contextWindow,contextWeightBps}={}){
  if(!BASE_MODELS.has(baseModel)||![0,5,10,15].includes(window))return null;
  const base=baseModel+(window?':w'+window:'');
  if(enabled!==true)return base;
  return typeof artifactId==='string'&&/^[-a-zA-Z0-9_.]{1,80}$/.test(artifactId)&&[5,10,15].includes(contextWindow)&&validWeight(contextWeightBps)
    ?base+':'+CONTEXT_BLEND+':cw'+contextWindow+':b'+contextWeightBps+':'+artifactId:null;
}
// The future server must supply approval from its trusted private artifact registry (never a browser field).
// A research candidate alone can NEVER enable a hybrid strategy. OFF preserves the exact base vector.
export function blendForBot({enabled,base,context,registryApproval,asOf,contextWeightBps}) {
  const at=timestamp(asOf);
  if(!base||!marketVector(base.probabilities))return fail('invalid_base_probabilities');
  const rawKey=strategyKey(base.model,base.window,{enabled:false});
  if(rawKey===null)return fail('unsupported_base_model');
  if(enabled!==true)return {state:'base',strategyKey:rawKey,probabilities:base.probabilities,weights:{poisson:1,context:0}};
  if(!validWeight(contextWeightBps))return fail('invalid_context_weight');
  if(at===null||id(base.fixtureId)===null||timestamp(base.kickoff)===null||at>=timestamp(base.kickoff)||
    timestamp(base.observedAt)===null||timestamp(base.observedAt)>at||!sameTime(base.decisionCutoff,asOf))return fail('invalid_base_capture');
  if(context?.state!=='research_candidate'||context.schema!==CONTEXT_SCHEMA||context.version!==CONTEXT_MODEL||!marketVector(context.probabilities)||
    context.fixtureId!==base.fixtureId||!sameTime(context.kickoff,base.kickoff)||timestamp(context.observedAt)===null||timestamp(context.trainedAt)===null||
    timestamp(context.trainedAt)>at||timestamp(context.observedAt)>at||!sameTime(context.decisionCutoff,asOf))return fail('missing_or_mismatched_context');
  if(at-timestamp(context.observedAt)>6*60*60000||at-timestamp(base.observedAt)>6*60*60000)return fail('stale_context');
  // Registry approval must come from independent prospective validation and precede the decision.
  if(registryApproval?.approved!==true||registryApproval.modelVersion!==CONTEXT_MODEL||registryApproval.artifactId!==context.artifactId||registryApproval.contextWeightBps!==contextWeightBps||
    timestamp(registryApproval.approvedAt)===null||timestamp(registryApproval.approvedAt)<timestamp(context.trainedAt)||
    timestamp(registryApproval.approvedAt)>at)return fail('context_not_validated');
  const key=strategyKey(base.model,base.window,{enabled:true,artifactId:context.artifactId,contextWindow:context.window,contextWeightBps});
  const w=contextWeightBps/10000;
  const probabilities=marketVector(Object.fromEntries(MARKETS.map(k=>[k,(1-w)*base.probabilities[k]+w*context.probabilities[k]])));
  if(!key||!probabilities)return fail('incoherent_hybrid');
  return {state:'hybrid',strategyKey:key,probabilities,weights:{poisson:1-w,context:w},base:base.probabilities,context:context.probabilities,artifactId:context.artifactId};
}
export function marketEv(result,market,price) {
  if(!['base','hybrid'].includes(result?.state)||!MARKETS.includes(market)||!finiteRange(result?.probabilities?.[market],0,1)||!finiteRange(price,1.000001,1000))return null;
  return 100*(result.probabilities[market]*price-1);
}

// Paired prospective evaluation, at a common timestamp and on identical matches.
// This returns evidence, never registry authorization. No odds or profit assumptions.
export function evaluateContext(records,{artifact,validationCutoff,minFixtures=100,contextWeightBps}={}){
  const cutoff=timestamp(validationCutoff),trained=timestamp(artifact?.trainedAt);
  if(artifact?.state!=='research_candidate'||artifact.version!==CONTEXT_MODEL||cutoff===null||trained===null||
    cutoff<=trained||!validWeight(contextWeightBps)||!Array.isArray(records)||!Number.isSafeInteger(minFixtures)||minFixtures<3)return fail('invalid_validation_parameters');
  if(records.length<minFixtures)return fail('insufficient_validation_fixtures');
  const w=contextWeightBps/10000,seen=new Set(),pairs=[];
  for(const r of records){
    const f=r?.features,b=r?.base,outcome=r?.result;
    if(!validVectors(f)||seen.has(f.fixtureId)||!checkedResult(f,outcome,cutoff)||
      timestamp(f.decisionCutoff)<trained||!b||b.fixtureId!==f.fixtureId||!sameTime(b.kickoff,f.kickoff)||
      !sameTime(b.decisionCutoff,f.decisionCutoff)||timestamp(b.observedAt)===null||timestamp(b.observedAt)>timestamp(f.decisionCutoff)||
      timestamp(f.decisionCutoff)-timestamp(b.observedAt)>6*60*60000||timestamp(f.decisionCutoff)-timestamp(f.observedAt)>6*60*60000||!marketVector(b.probabilities)||!strategyKey(b.model,b.window))
      return fail('invalid_paired_validation_observation');
    seen.add(f.fixtureId);
    const c=predictContext(f,artifact);
    if(c.state!=='research_candidate')return fail('unscorable_validation_fixture');
    const g=goal(outcome.hg),a=goal(outcome.ag),y=g>0&&a>0,o=g+a>2;
    const truth={'1':Number(g>a),X:Number(g===a),'2':Number(g<a),O:Number(o),U:Number(!o),Y:Number(y),N:Number(!y)};
    pairs.push({base:b.probabilities,hybrid:Object.fromEntries(MARKETS.map(k=>[k,(1-w)*b.probabilities[k]+w*c.probabilities[k]])),truth,baseKey:strategyKey(b.model,b.window)});
  }
  if(unique(pairs.map(x=>x.baseKey)).length!==1)return fail('mixed_base_strategies');
  const epsilon=1e-12;
  const metrics=mode=>Object.fromEntries(MARKETS.map(k=>{
    const ps=pairs.map(x=>x[mode][k]),ys=pairs.map(x=>x.truth[k]);
    return [k,{brier:average(ps.map((p,i)=>(p-ys[i])**2)),
      logLoss:average(ps.map((p,i)=>-ys[i]*Math.log(Math.max(epsilon,p))-(1-ys[i])*Math.log(Math.max(epsilon,1-p)))),
      meanForecast:average(ps),observedFrequency:average(ys)}];
  }));
  return {state:'research_evidence',artifactId:artifact.artifactId,baseKey:pairs[0].baseKey,contextWeightBps,fixtures:pairs.length,
    validationCutoff:when(cutoff),base:metrics('base'),hybrid:metrics('hybrid')};
}
