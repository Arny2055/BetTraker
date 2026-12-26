const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const source=html.slice(html.indexOf('function botSectionNav('),html.indexOf('const scanHours='))
assert.ok(source.includes('async function botList('))
function setup(owner=true,initial='pre'){
 const calls=[],buttons=['pre','live'].map(botSection=>({dataset:{botSection}})),nodes={}
 let markup='',children=[]
 const app={set innerHTML(v){markup=v;children=[];nodes.add={};nodes.botListStatus={remove(){}}},get innerHTML(){return markup},append(...n){children.push(...n)}}
 const ctx=vm.createContext({session:{email:'test@example.com'},botSection:initial,version:1,reviewing:null,app,
  document:{createElement(tag){return {tagName:tag,className:'',innerHTML:'',open:false,isConnected:true,querySelector:()=>({disabled:false,textContent:'',innerHTML:'',querySelectorAll:()=>[],addEventListener(){}})}}},
  $:id=>id==='botSectionNav'?(markup.includes('id=botSectionNav')?{querySelectorAll:()=>buttons}:null):nodes[id],
  esc:String,
  api:async p=>{calls.push(p);if(p==='bots?order=name')return [];throw Error(p)},
  request:async p=>{calls.push(p);return {manage_accounts:owner,bot_limit:50,permissions:{}}},
  liveResearchPanel:v=>{calls.push('live-panel');return {live:true,version:v}},
  render:()=>{ctx.version++;return ctx.botList(ctx.version)},
  edit:()=>calls.push('edit')
 })
 vm.runInContext(source,ctx)
 return {ctx,calls,buttons,nodes,app,get children(){return children}}
}
;(async()=>{
 const owner=setup()
 await owner.ctx.botList(1)
 assert.match(owner.app.innerHTML,/data-bot-section="pre" aria-pressed="true"/)
 assert.match(owner.app.innerHTML,/data-bot-section="live" aria-pressed="false"/)
 assert.ok(owner.app.innerHTML.includes('Crear bot'))
 assert.ok(!owner.calls.includes('live-panel'))
 assert.equal(owner.children.length,1)
 assert.equal(owner.children[0].className,'league')
 assert.ok(owner.children[0].innerHTML.includes('BETAGS Copilot'))
 assert.equal(owner.nodes.botListStatus.textContent,'No tienes bots de prepartido.')
 owner.calls.length=0
 await owner.buttons[1].onclick()
 // The click initiates a new render; wait for its async microtasks.
 await new Promise(setImmediate)
 assert.match(owner.app.innerHTML,/data-bot-section="live" aria-pressed="true"/)
 assert.ok(!owner.app.innerHTML.includes('Crear bot'))
 assert.deepEqual(owner.calls,['rest/v1/rpc/sc_capacity','live-panel'])
 assert.equal(owner.children.length,2)
 assert.equal(owner.children[0].className,'league')
 assert.ok(owner.children[0].innerHTML.includes('BETAGS Copilot'))
 assert.equal(owner.children[1].live,true)
 await owner.buttons[0].onclick()
 await new Promise(setImmediate)
 assert.match(owner.app.innerHTML,/data-bot-section="pre" aria-pressed="true"/)
 assert.equal(owner.children.length,1)
 assert.equal(owner.children[0].className,'league')
 assert.ok(owner.children[0].innerHTML.includes('BETAGS Copilot'))
 assert.equal(owner.nodes.add.disabled,false)
 owner.nodes.add.onclick()
 assert.ok(owner.calls.includes('edit'))
 const guest=setup(false,'live')
 await guest.ctx.botList(1)
 assert.ok(!guest.app.innerHTML.includes('id=botSectionNav'))
 assert.ok(!guest.calls.includes('live-panel'))
 assert.deepEqual(guest.children,[])
 assert.ok(guest.calls.includes('bots?order=name'))
 assert.equal(guest.ctx.botSection,'pre')
 const pending=setup(true,'pre')
 let finish
 pending.ctx.api=()=>new Promise(resolve=>{finish=resolve})
 const old=pending.ctx.botList(1)
 pending.ctx.botSection='live';pending.ctx.version++
 await pending.ctx.botList(2)
 finish([])
 await old
 assert.match(pending.app.innerHTML,/data-bot-section="live" aria-pressed="true"/)
 assert.equal(pending.children[1].live,true)
 console.log('PASS: prepartido/live, acceso propietario, carga separada, creación prepartido y navegación concurrente.')
})().catch(e=>{console.error(e);process.exitCode=1})
