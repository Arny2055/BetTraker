const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const marker='/* BOT VISUAL THEME'
const css=html.slice(html.indexOf(marker),html.indexOf('</style>'))
assert.ok(css.startsWith(marker))
const scope=':where(body:has(#tabs #bots.on):not(:has(#scores))) #app'
for(const token of ['#091c27','#10303a','#0c2936','#59f3c2','.marketGroupHead','.selectionStats','#reviewNav','#editor','.lpLeague','[data-bots]']){
 assert.ok(css.includes(token),'missing bot theme coverage: '+token)
}
for(const line of css.split('\n').filter(x=>x && !x.startsWith('/*') && !x.startsWith('@media'))){
 assert.ok(line.startsWith(scope)||line.startsWith('body:has(#tabs #bots.on):not(:has(#scores))'),'unscoped bot theme: '+line)
}
assert.ok(css.includes('grid-template-columns:repeat(5,minmax(0,1fr))'))
assert.ok(!css.includes('display:none'),'CSS should not hide existing data or controls')
assert.ok(!css.includes('pointer-events:none'),'CSS should not disable controls')
console.log('PASS: bot theme scoped to Bots, matching scores palette and responsive controls; data and actions remain present.')
