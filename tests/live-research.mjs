import assert from 'node:assert/strict';
import {oneMoreGoal, fit} from '../research/live-dixon-robinson.mjs';
import {readFileSync} from 'node:fs';
const saved=JSON.parse(readFileSync(new URL('../research/live-dixon-robinson-validation.json',import.meta.url),'utf8'));
for(const beta of [[],saved.fit.beta,saved.time.beta])for(const l of [0.05,0.5,1.2,3,8])for(const h of [0,1,3])for(const a of [0,1,3])for(const [p,t0,t1] of [["HT",30,44],["FT",70,89]]){
 let prev=1;
 for(let t=t0;t<=t1;t++){const n=oneMoreGoal(l,l,t,h,a,p,beta);assert.ok(n>0&&n<1&&n<=prev+1e-12);prev=n;}
}
assert.throws(()=>oneMoreGoal(1,1,45,0,0,'HT',saved.fit.beta));
assert.throws(()=>oneMoreGoal(1,1,90,0,0,'FT',saved.fit.beta));
assert.throws(()=>oneMoreGoal(0,1,30,0,0,'HT',saved.fit.beta));
assert.ok(Math.abs(oneMoreGoal(1.3,1.2,35,0,0,'HT',[])-(1-Math.exp(-2.5*10/90)))<1e-12);
assert.equal(saved.train+saved.test,509);
assert.equal(saved.results.HT.games,153);
assert.equal(saved.results.FT.games,153);
assert.ok(saved.results.HT.p.brier>saved.results.HT.q.brier);
for(const p of ['HT','FT'])assert.ok(saved.results[p].dynamic_minus_time_brier_ci95[0]<0&&saved.results[p].dynamic_minus_time_brier_ci95[1]>0);
const html=readFileSync(new URL('../index.html',import.meta.url),'utf8');
assert.ok(html.includes("if(capacity.manage_accounts===true&&botSection==='live')")&&html.includes("app.append(copilotShadowPanel(v,'live'),liveResearchPanel(v))"));
assert.ok(html.includes('Sin dinero real ni Telegram'));
console.log('Live research: probability range, monotonicity, invalid states, holdout and owner-only UI passed.');

assert.ok(html.includes("sc_live_paper_status"));
assert.ok(html.includes("sc_live_paper_config"));
assert.ok(html.includes("One More Goal "));
assert.ok(html.includes("API-Football · Casa no identificada"));

assert.ok(html.includes("sc_live_paper_config_v3"));
for(const field of ["minute_min","minute_max","price_min","price_max"])assert.ok(html.includes("field('"+field+"'"));
assert.ok(!html.includes("Ventana fuera de la validación histórica inicial"));
assert.ok(html.includes(" · EXPERIMENTAL"));

assert.ok(html.includes("sc_live_paper_push_config"));
assert.ok(html.includes("sc_live_paper_push_status"));
assert.ok(html.includes("Avisos experimentales, independientes de los goles y Telegram."));

assert.ok(html.includes("sc_live_paper_status_v3"));
assert.ok(html.includes("p_model:b.model,p_min_probability:rules.min_probability,p_period:b.period"));
assert.ok(html.includes("return b.model+'-'+b.period"));
assert.ok(html.includes("field('min_probability'"));
assert.ok(html.includes("Poisson Cox dinámico"));
assert.ok(html.includes("Consensus Live"));
assert.ok(html.includes("Todas las ligas activas"));
assert.ok(html.includes("Parámetros provisionales sin calibrar"));
