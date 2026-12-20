const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const part=(a,b)=>html.slice(html.indexOf(a),html.indexOf(b,html.indexOf(a)))
const signed=x=>String(x),fmt=x=>Number(x).toFixed(2),esc=x=>String(x)
eval(part('function validClose(','function clvSummary(')+part('function stats(','const marketFamilies=')+part('function upcoming(','function pickCard(')+`
const kick=new Date(Date.now()+3600000).toISOString()
const row={sc_games:{kick,status:'NS'},book:'Casa',close_book:'Casa',close_kick:kick,clv_pct:5,profit:1}
const excluded={...row,eval_state:'rescheduled',profit:4}
const held={...row,eval_state:'postponed',profit:null}
const current={...row,eval_state:'eligible',profit:null}
const s=stats([row,excluded,held,current],1)
assert.equal(s.n,1);assert.equal(s.profit,1);assert.equal(s.pending,1);assert.equal(s.rescheduled,1);assert.equal(s.postponed,1)
assert.equal(validClose(excluded),false);assert.equal(validClose(held),false)
assert.equal(upcoming(held),false);assert.equal(upcoming({...excluded,profit:null}),false);assert.equal(upcoming(current),true)
assert(clvLine([row,excluded,held]).includes('1 de 1'))
assert(html.includes('entry_kick,eval_state,rescheduled_to'))
console.log('Reschedule statistics, CLV and selection history passed')
`)
