const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm')
const html=fs.readFileSync('index.html','utf8')
new vm.Script(html.match(/<script[^>]*>([\s\S]*?)<\/script>/)[1])
const stats=html.slice(html.indexOf('function stats('),html.indexOf('const marketFamilies='))
const labels=html.slice(html.indexOf('const evBucketLabels='),html.indexOf('function renderEvFilterPanel('))
const render=html.slice(html.indexOf('function evProfitKey('),html.indexOf('function profitPanel('))
const ctx={esc:String,signed:n=>(n>0?'+':'')+Number(n).toFixed(2),fmt:n=>Number(n).toFixed(2),profitEvolutionPanel:(row)=>'chart:'+row.key,request:async()=>[]}
vm.runInNewContext(stats+labels+render+'\nthis.exports={evProfitGroups,evProfitInterval,evStrategyProfit,loadEvProfitDecisions}',ctx)
const {evProfitGroups,evProfitInterval,evStrategyProfit,loadEvProfitDecisions}=ctx.exports
const base={fid:1,market:'O',entry_kick:'2026-12-28T00:00:00+00:00',model:'x',price:2,book:'A',seen:'2026-12-27T00:00:00+00:00',ev:7,eval_state:'eligible'}
const picks=[{...base,profit:1},{...base,fid:2,profit:-1},{...base,fid:3,profit:2},{...base,fid:4,profit:99},{...base,fid:5,profit:-1,eval_state:'rescheduled'},{...base,fid:6,profit:null}]
const d=(p,decision)=>({...p,decision,last_decision:decision,last_revision:1,last_decided_at:p.seen})
const decisions=[d(picks[0],'pass'),d(picks[1],'silent'),d(picks[2],'silent'),{...d(picks[3],'pass'),price:3},d(picks[4],'pass'),d(picks[5],'pass')]
const g=evProfitGroups(picks,decisions)
assert.equal(g.unknown,1);assert.equal(g.evaluated.length,5);assert.equal(g.pass.length,3);assert.equal(g.silent.length,2)
assert.equal(evProfitInterval(-30),'-30_-20');assert.equal(evProfitInterval(0),'0_3');assert.equal(evProfitInterval(30),'gte_30');assert.equal(evProfitInterval(null),'unknown')
let out=evStrategyProfit({},picks,decisions,2,'u',new Set())
assert.ok(out.includes('Pérdidas evitadas 2.00 u · Ganancias omitidas 4.00 u'));assert.ok(!out.includes('198.00'));assert.ok(out.includes('1 señales sin clasificación'));assert.ok(out.includes('chart:ev-pass'));assert.ok(out.includes('No incluye simulaciones'))
assert.ok(evStrategyProfit({},picks,[],1,'u').includes('Esperando señales'));assert.ok(evStrategyProfit({},picks,false,1,'u').includes('No se pudo consultar'))
assert.equal(evProfitGroups(picks,[{...decisions[0],seen:'changed'}]).evaluated.length,0)
const changed={...d(picks[1],'pass'),last_decision:'silent',last_revision:2}
const transition=evProfitGroups([picks[1]],[changed])
assert.equal(transition.firstPass.length,1);assert.equal(transition.pass.length,0);assert.equal(transition.silent.length,1)
out=evStrategyProfit({},[picks[1]],[changed],1,'u')
assert.ok(out.includes('Pérdidas evitadas 1.00 u'));assert.ok(out.includes('Primera evaluación EV'));assert.ok(out.includes('Bot original · misma muestra'));assert.ok(out.includes('no equivale a ahorro real'))
const legacy={...d(picks[0],'pass'),last_decision:null,last_revision:null,last_decided_at:null}
const mixed=evProfitGroups([picks[0],picks[1]],[legacy,changed])
assert.equal(mixed.firstOnly,1);assert.equal(mixed.first.length,2);assert.equal(mixed.evaluated.length,1);assert.equal(mixed.unknown,0)
out=evStrategyProfit({},[picks[0]],[legacy],1,'u')
assert.ok(out.includes('1 solo con primera evaluación'));assert.ok(out.includes('Primera evaluación EV'));assert.ok(!out.includes('chart:ev-pass'))
assert.ok(html.includes('b.canEvFilter&&b.model!==pureFrequency?evStrategyProfit'))
;(async()=>{let n=0;ctx.request=async(path,args)=>{assert.equal(path,'rest/v1/rpc/sc_bot_ev_profit');n++;if(n===1||n===3){assert.equal(args.target,'bot');return Array.from({length:500},(_,i)=>({...base,fid:i+1}))}assert.equal(args.after_fid,500);return [{...base,fid:501}]};assert.equal((await loadEvProfitDecisions({id:'bot'},()=>true)).length,501);assert.equal(await loadEvProfitDecisions({id:'bot'},()=>false),null);console.log('PASS EV profit: cohort, unknown, exclusions, stake, intervals and pagination')})().catch(e=>{console.error(e);process.exitCode=1})
