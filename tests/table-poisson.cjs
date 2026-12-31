const assert=require('node:assert/strict')
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const start=html.indexOf('// Independent, current-table Poisson.')
const end=html.indexOf('const leagueTableTtl=',start)
assert.ok(start>=0&&end>start)
const {tablePoissonCalculate:calc,tablePoissonPmf:pmf,tablePoissonUpcoming:eligible,tablePoissonHtml:render}=vm.runInNewContext(
 html.slice(start,end)+'\n;({tablePoissonCalculate,tablePoissonPmf,tablePoissonUpcoming,tablePoissonHtml})',
 {leagueTableWindows:[['season','Temp.'],['5','Últ. 5'],['10','Últ. 10'],['15','Últ. 15']],esc:v=>String(v??'').replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;'),date:v=>v.slice(0,10),time:v=>v.slice(11,16)})
const close=(v,e,eps=1e-11)=>assert.ok(Math.abs(v-e)<eps,`${v} versus ${e}`)
const now=Date.parse('2026-12-31T12:00:00Z'),cut='2026-12-31T11:59:00Z'
function fixture(n=10){
 const home={id:1,name:'Alpha <test>',gp:n,gf:n*2,ga:n},away={id:2,name:'Beta',gp:n,gf:n,ga:n*2}
 return {home:{rows:[home],summary:{gp:100,gf:160,ga:120,avg_gf:99}},away:{rows:[away],summary:{gp:100,gf:120,ga:160,avg_gf:99}},model_pool:{games:100,mu_home:99,mu_away:99}}
}
const tables={lid:9,season:2026,as_of:cut,tables:{season:fixture(),'5':fixture(5),'10':fixture(10),'15':fixture(15)}}
const season=calc(tables,'season',1,2)
assert.ok(season.ok)
close(season.muH,1.6);close(season.muA,1.2)
close(season.attackH,1.25);close(season.defenseH,1/1.2)
close(season.attackA,1/1.2);close(season.defenseA,1.25)
close(season.lambdaH,2.5);close(season.lambdaA,1/1.2)
close(season.matrix[0][0],Math.exp(-2.5-1/1.2))
close(season.matrix[2][1],Math.exp(-2.5-1/1.2)*2.5**2/2/1.2)
close(season.probabilities.Y,(1-Math.exp(-2.5))*(1-Math.exp(-1/1.2)))
close(season.probabilities.U25,Math.exp(-10/3)*(1+10/3+(10/3)**2/2))
for(const w of ['season','5','10','15']){
 const pure=calc(tables,w,1,2,false),smoothed=calc(tables,w,1,2,true)
 for(const m of [pure,smoothed]){
  assert.ok(m.ok);const p=m.probabilities
  close(p['1']+p.X+p['2'],1)
  for(const k of ['15','25','35'])close(p['O'+k]+p['U'+k],1)
  close(p.Y+p.N,1)
  assert.ok(p.O15>=p.O25&&p.O25>=p.O35)
  close(m.matrix.flat().reduce((sum,v)=>sum+v,0)+m.outside,1)
  assert.ok(m.matrix.flat().every(v=>v>=0&&v<=1))
 }
 close(pure.lambdaH,2.5);close(pure.lambdaA,1/1.2)
 if(w==='season')assert.equal(smoothed.prior,0)
 else{assert.equal(smoothed.prior,2);assert.ok(smoothed.lambdaH<pure.lambdaH&&smoothed.lambdaA>pure.lambdaA)}
}
// Independent brute-force pmf, factorial, full support reference for 1X2.
const direct=(l,k)=>Math.exp(-l)*l**k/Array.from({length:k},(_,i)=>i+1).reduce((v,x)=>v*x,1)
let h=0,d=0,a=0
for(let i=0;i<40;i++)for(let j=0;j<40;j++){const p=direct(2.5,i)*direct(1/1.2,j);if(i>j)h+=p;else if(i===j)d+=p;else a+=p}
close(season.probabilities['1'],h);close(season.probabilities.X,d);close(season.probabilities['2'],a)
assert.equal(pmf(0).p[0],1);assert.ok(pmf(100).mass>1-1e-12);assert.equal(pmf(-1),null);assert.equal(pmf(Infinity),null)
const zero=structuredClone(tables);zero.tables.season.home.rows[0].gf=0;zero.tables['5'].home.rows[0].gf=0
assert.equal(calc(zero,'season',1,2).lambdaH,0)
assert.equal(calc(zero,'season',1,2).probabilities.Y,0)
assert.ok(calc(zero,'5',1,2).lambdaH>0)
const partial=structuredClone(tables);partial.tables['5'].away.rows[0].gp=4
assert.match(calc(partial,'5',1,2).reason,/Muestra insuficiente/)
const missing=structuredClone(tables);missing.tables.season.home.rows[0].gf=null
assert.equal(calc(missing,'season',1,2).ok,false)
const invalid=structuredClone(tables);invalid.tables.season.home.summary.gf=0
assert.equal(calc(invalid,'season',1,2).ok,false)
assert.equal(calc(tables,'season',1,1).ok,false)
const g={id:33,lid:9,season:2026,status:'NS',kick:'2026-12-31T13:00:00Z',h:1,a:2,home:'Alpha <test>',away:'Beta'}
assert.ok(eligible(g,9,tables,now))
for(const bad of [{...g,status:'FT'},{...g,status:'1H'},{...g,lid:10},{...g,season:2025},{...g,kick:cut},{...g,kick:'bad'}])assert.equal(eligible(bad,9,tables,now),false)
assert.equal(eligible(g,9,{...tables,as_of:g.kick},now),false)
const rendered=render(tables,'season',[g],{fixture:'33'},false,now)
assert.match(rendered,/DIST.POISSON/);assert.match(rendered,/Alpha &lt;test&gt;/);assert.match(rendered,/Más de 1.5/);assert.match(rendered,/Menos de 3.5/);assert.match(rendered,/Masa fuera/)
assert.equal((rendered.match(/<td(?: class=tpPeak)?>[\d.]+%<\/td>/g)||[]).length,92) // 81 score cells + 11 markets
for(const s of [render(tables,'season',[{...g,status:'FT'}],{fixture:'33'},false,now),render(tables,'season',[g],{fixture:'33'},true,now),render(tables,'season',[g],{fixture:'33'},false,Date.parse(g.kick))]){
 assert.doesNotMatch(s,/class=tpMatrix/);assert.match(s,/role=status/)
}
assert.match(render(tables,'5',[g],{fixture:'simulation',home:'1',away:'2'},false,now),/Simulación hipotética/)
assert.doesNotMatch(render(tables,'season',[g],{fixture:'simulation'},false,now),/class=tpMatrix/)
console.log('PASS: table Poisson exact math, all markets, smoothing, invalid and incomplete samples, cutoff and matrix')
