const assert = require('node:assert/strict')
const fs = require('node:fs')
const vm = require('node:vm')
const html = fs.readFileSync(require('node:path').join(__dirname, '../index.html'), 'utf8')
const source = html.slice(html.indexOf('async function request(path,'), html.indexOf('const api=(path,'))
assert.ok(source.startsWith('async function request'))
const routes = [
  'rest/v1/sc_leagues?active=eq.true&order=rank',
  'rest/v1/sc_board?kick=gte.synthetic',
  'rest/v1/sc_games?select=id,status',
  'rest/v1/sc_prices?select=fid,market,price'
]
const owner = () => ({email:'synthetic-owner',access_token:'synthetic-token'})
function harness(session = owner()) {
  const calls = []
  let entered = 0
  const ctx = {
    session, url:'https://offline.invalid', key:'synthetic-publishable',
    accountPage:()=>{entered++},
    ensureSession:async()=>!!ctx.session,
    fetch:async (url, opts)=>{
      calls.push({url, ...opts})
      // Synthetic RLS: all scanner relations are invisible without a session.
      return {ok:true,status:200,text:async()=>JSON.stringify(opts.headers.Authorization ? [{id:1}] : [])}
    }
  }
  vm.createContext(ctx)
  vm.runInContext(source,ctx)
  return {ctx,calls,entered:()=>entered}
}
;(async()=>{
  const h=harness()
  for(const route of routes){
    assert.equal((await h.ctx.request(route)).length,1,route)
    assert.equal(h.calls.at(-1).headers.Authorization,'Bearer synthetic-token')
  }
  const guest=harness(null)
  for(const route of routes){
    assert.equal((await guest.ctx.request(route)).length,0)
    assert.ok(!Object.hasOwn(guest.calls.at(-1).headers,'Authorization'))
  }
  for(const route of ['rest/v1/rpc/sc_capacity','rest/v1/sc_bots?order=name','rest/v1/sc_picks?select=bot','functions/v1/betags-r2-history']){
    const before=guest.calls.length
    await assert.rejects(guest.ctx.request(route),/Entra a tu cuenta/)
    assert.equal(guest.calls.length,before)
  }
  const renewal=harness()
  let reads=0
  renewal.ctx.fetch=async(url,opts)=>{
    renewal.calls.push(opts)
    if(++reads===1)return {ok:false,status:401,text:async()=>'{}'}
    return {ok:true,status:200,text:async()=>'[{"id":1}]'}
  }
  renewal.ctx.ensureSession=async(rejected)=>{
    if(rejected)renewal.ctx.session={...owner(),access_token:'renewed'}
    return true
  }
  assert.equal((await renewal.ctx.request(routes[0])).length,1)
  assert.deepEqual(renewal.calls.map(x=>x.headers.Authorization),['Bearer synthetic-token','Bearer renewed'])
  const revoked=harness()
  revoked.ctx.ensureSession=async()=>{revoked.ctx.session=null;return false}
  await assert.rejects(revoked.ctx.request(routes[0]),/Entra a tu cuenta/)
  assert.equal(revoked.calls.length,0)
  const switched=harness()
  switched.ctx.fetch=async()=>{switched.ctx.session={email:'other',access_token:'other'};return {ok:true,status:200,text:async()=>'[{"id":1}]'}}
  await assert.rejects(switched.ctx.request(routes[2]),/La cuenta cambió/)
  assert.equal(h.entered(),0)
  console.log('PASS scanner REST session: authenticated league/board/game/price reads, guest restrictions, retry, revocation and account isolation')
})().catch(e=>{console.error(e);process.exitCode=1})
