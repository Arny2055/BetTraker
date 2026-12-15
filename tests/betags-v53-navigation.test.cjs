'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),path=require('node:path');
const base=path.resolve(__dirname,'..');
const j=fs.readFileSync(path.join(base,'assets/v24/app-shell-v53.js'),'utf8'),h=fs.readFileSync(path.join(base,'index.html'),'utf8'),sw=fs.readFileSync(path.join(base,'sw.js'),'utf8'),mf=JSON.parse(fs.readFileSync(path.join(base,'manifest.webmanifest'),'utf8'));
new vm.Script(j);new vm.Script(sw);
const nav=j.slice(j.indexOf('const v53Primary='),j.indexOf('sections.find(s=>s.id===\'home\').name='));
const n=vm.runInNewContext(nav+';({primary:v53Primary,home:v53Calendar("home"),day:v53Calendar("day"),bots:v53Calendar("bots")})');
assert.equal(n.primary.join(','),'home,day,bots,backtesting,personal');assert(n.home&&n.day&&!n.bots);
const classification=j.slice(j.indexOf("const groups=['LIVE','UPCOMING','FINAL','PENDING','DISRUPTED']"),j.indexOf('const counts=Object.fromEntries',j.indexOf("const groups=['LIVE','UPCOMING','FINAL','PENDING','DISRUPTED']")));
const group=vm.runInNewContext(classification+';groupOf');
for(const s of ['PST','CANC','SUSP','ABD','INT','AWD','WO'])assert.equal(group({status:s,r:{display_group:'PENDING'}}),'DISRUPTED');
for(const [s,g] of [['NS','UPCOMING'],['FT','FINAL'],['1H','LIVE'],['NS_PAST','PENDING'],['TBD','PENDING']]) assert.equal(group({status:s,r:{display_group:g}}),g);
assert(j.includes("[[-2,'Anteayer'],[-1,'Ayer'],[0,'Hoy'],[1,'Mañana'],[2,'Pasado mañana']]"));
assert(j.includes("const dayTask=v53Calendar(m.id)?rpc(s,'betags_v43_read_day_fast'"));
assert(j.includes("d.setAttribute('aria-pressed',String(selected))"));
assert(h.includes('manifest-src')&&h.includes('worker-src')&&h.includes('manifest.webmanifest'));
assert.equal(mf.scope,'./');assert.equal(mf.display,'standalone');
for(const i of mf.icons){const p=fs.readFileSync(path.join(base,i.src));assert.equal(p.readUInt32BE(16),Number(i.sizes.split('x')[0]));assert.equal(p.readUInt32BE(20),Number(i.sizes.split('x')[1]));}
const events={},self={registration:{scope:'https://example.test/BetTraker/'},addEventListener:(name,fn)=>events[name]=fn};
vm.runInNewContext(sw,{self,URL,Request,Response,caches:{},fetch:()=>Promise.resolve(new Response('online'))});
function intercept(request){let handled=false;events.fetch({request,respondWith:()=>handled=true});return handled}
assert(intercept({method:'GET',mode:'navigate',url:'https://example.test/BetTraker/'}));
for(const request of [{method:'POST',mode:'navigate',url:'https://example.test/BetTraker/'},{method:'GET',mode:'navigate',url:'https://example.test/BetTraker/?token=x'},{method:'GET',mode:'cors',url:'https://example.test/BetTraker/'},{method:'GET',mode:'navigate',url:'https://api.test/data'},{method:'GET',mode:'navigate',url:'https://example.test/other/'}])assert(!intercept(request));
console.log('V53 navigation, classification, 5 days, PWA manifest and cache scope: PASS');
