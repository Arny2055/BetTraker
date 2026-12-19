const assert=require('node:assert/strict'), callbacks={},notices=[],clicks=[]
const self={registration:{scope:'https://arny2055.github.io/BetTraker/',showNotification:(title,options)=>notices.push({title,...options})},location:{origin:'https://arny2055.github.io'},addEventListener:(k,f)=>callbacks[k]=f},clients={openWindow:url=>clicks.push(url)}
require('node:vm').runInNewContext(require('node:fs').readFileSync(require('node:path').join(__dirname,'../match-sw.js'),'utf8'),{self,clients,URL,URLSearchParams})
;(async()=>{
let wait
const waitUntil=p=>{wait=p}
callbacks.push({data:{json:()=>({fid:32,lid:8,day:'2026-12-19',title:'Gol',body:'A 1 - 0 B',id:'event'})},waitUntil})
await wait
assert.equal(notices[0].tag,'betags-event')
callbacks.notificationclick({notification:{...notices[0],close(){}},waitUntil});await wait
assert.equal(clicks[0],'https://arny2055.github.io/BetTraker/?partido=32&liga=8&fecha=2026-12-19')
callbacks.notificationclick({notification:{data:{url:'https://example.org'},close(){}},waitUntil})
assert.equal(clicks.length,1)
console.log('SW OK')
})()