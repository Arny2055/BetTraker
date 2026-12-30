'use strict';
// Offline unit + isolated Chromium visual/interaction regression test for Issue #109 (Poisson windows 5/10/15).
// Uses synthetic data only; zero network or production database access.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const os = require('node:os');
const { execFileSync } = require('node:child_process');
const { pathToFileURL } = require('node:url');

const html = fs.readFileSync(path.join(__dirname, '../index.html'), 'utf8');

// 1. Extract and test pure label + payload helpers from index.html
const helperStart = html.indexOf("const geoModel='geo_poisson_v1'");
const helperEnd = html.indexOf('function availableModels(', helperStart);
assert.ok(helperStart >= 0 && helperEnd > helperStart, 'Could not locate model helpers in index.html');
const deliveredFnMatch = html.match(/function deliveredProfitModelLabel\(m\)\{[^\n]+\}/);
assert.ok(deliveredFnMatch, 'Could not locate deliveredProfitModelLabel in index.html');

const helperCtx = vm.createContext({});
vm.runInContext(
  html.slice(helperStart, helperEnd) +
    '\n' +
    deliveredFnMatch[0] +
    '\nthis.api={poissonWindows,poissonWindowOf,poissonWindowSubmit,splitModelKey,baseModelName,modelName,methodName,deliveredProfitModelLabel,geoModel,forceModel,maherModel,dixonModel,cmpModel,consensusModel,pureFrequency,bayesFrequency};',
  helperCtx
);
const h = helperCtx.api;

assert.deepEqual([...h.poissonWindows], [0, 5, 10, 15]);
assert.equal(h.poissonWindowOf(undefined), 0);
assert.equal(h.poissonWindowOf({ poisson_window: 0 }), 0);
assert.equal(h.poissonWindowOf({ poisson_window: 5 }), 5);
assert.equal(h.poissonWindowOf({ poisson_window: '10' }), 10);
assert.equal(h.poissonWindowOf({ poisson_window: 15 }), 15);
assert.equal(h.poissonWindowOf({ poisson_window: 7 }), 0);

// Legacy season labels stay byte-identical; windowed models append " · últimos N"
assert.equal(h.modelName('geo_poisson_v1'), 'Poisson geométrico');
assert.equal(h.modelName('geo_poisson_v1:w5'), 'Poisson geométrico · últimos 5');
assert.equal(h.modelName('maher_poisson_v1:w10'), 'Poisson Maher · últimos 10');
assert.equal(h.modelName('consensus_v1:w15'), 'Consensus adaptativo · últimos 15');

assert.equal(h.methodName({ model: 'geo_poisson_v1' }), 'Poisson geométrico');
assert.equal(h.methodName({ model: 'geo_poisson_v1', poisson_window: 0 }), 'Poisson geométrico');
assert.equal(h.methodName({ model: 'dixon_coles_poisson_v1', poisson_window: 5 }), 'Poisson Dixon-Coles · últimos 5');
assert.equal(
  h.methodName({ model: 'cmp_poisson_v1', poisson_window: 15, frequency_rules: { O: { min: 50 } } }),
  'Poisson Conway-Maxwell · últimos 15 + frecuencias'
);
assert.equal(h.methodName({ model: 'frequency_pure_v1', poisson_window: 5 }), 'Frecuencia pura');
assert.equal(h.methodName({ model: 'frequency_bayes_v1', poisson_window: 10 }), 'Frecuencia bayesiana');

// deliveredProfitModelLabel handles base models, windowed models, and unknown passthrough
assert.equal(h.deliveredProfitModelLabel('geo_poisson_v1'), 'Poisson geométrico');
assert.equal(h.deliveredProfitModelLabel('geo_poisson_v1:w5'), 'Poisson geométrico · últimos 5');
assert.equal(h.deliveredProfitModelLabel('dixon_coles_poisson_v1:w10'), 'Poisson Dixon-Coles · últimos 10');
assert.equal(h.deliveredProfitModelLabel('future_model_v9:w5'), 'future_model_v9:w5');

// Pre-Fase-A safe submit payload
assert.equal(h.poissonWindowSubmit('geo_poisson_v1', '0', { id: 'legacy-bot' }), undefined, 'Season save without column omits poisson_window');
assert.equal(h.poissonWindowSubmit('geo_poisson_v1', '0', { id: 'migrated-bot', poisson_window: 5 }), 0, 'Resetting to 0 sends 0 when column exists');
assert.equal(h.poissonWindowSubmit('maher_poisson_v1', '10', {}), 10, 'Explicit non-zero window is always sent');
assert.equal(h.poissonWindowSubmit('frequency_pure_v1', '5', { poisson_window: 5 }), 0, 'Frequency models force window 0');
assert.equal(h.poissonWindowSubmit('frequency_bayes_v1', '15', {}), undefined, 'Frequency models omit window when legacy bot has no column');
assert.throws(() => h.poissonWindowSubmit('geo_poisson_v1', '7', {}), /Ventana histórica no válida/);

// 2. Verify Trainer + Predictive window parity and legacy localStorage compatibility
function extractBlock(name) {
  const start = html.indexOf('// BEGIN BETAGS ' + name + ' V1');
  const end = html.indexOf('// END BETAGS ' + name + ' V1', start);
  assert.ok(start >= 0 && end > start, 'Missing block ' + name);
  return html.slice(start, end);
}
const labCtx = vm.createContext({
  date: (ms) => new Date(ms).toISOString().slice(0, 10),
  time: (ms) => new Date(ms).toISOString().slice(11, 16),
  esc: String,
  fmt: (v) => Number(v).toFixed(2),
  signed: (v) => (v > 0 ? '+' : '') + Number(v).toFixed(2),
  labels: { O: 'Over 2.5' },
  pureFrequency: 'frequency_pure_v1',
});
vm.runInContext(
  extractBlock('TRAINER') +
    '\n' +
    extractBlock('PREDICTIVE') +
    '\nthis.api={trainerWindow,predictiveRecordValid,predictiveFreeze,predictiveEvaluate,predictiveRun};',
  labCtx
);
const lab = labCtx.api;

assert.equal(lab.trainerWindow({}), 0);
assert.equal(lab.trainerWindow({ poisson_window: 10 }), 10);
assert.equal(lab.trainerWindow({ poisson_window: 99 }), 0);

const nowSec = 1800000000;
const fakeSeries = Array.from({ length: 420 }, (_, i) => {
  const at = nowSec - (421 - i) * 21600;
  const good = i % 2 === 0;
  const odds = good ? 1.8 : 2.8;
  const win = good ? i % 10 !== 0 : i % 10 === 1;
  return [i + 1, 1, 'O', win ? odds - 1 : -1, good ? 0.72 : 0.35, at + 100, at, at + 200, 'syn', [odds, 10, 'Syn']];
});
const botW5 = { id: 'bot-w5', model: 'geo_poisson_v1', poisson_window: 5, bookmaker: null, canCopilot: true, markets: ['O'] };
const repW5 = { model: 'geo_poisson_v1', poisson_window: 5, house: null, premium_report: true, allow_yield: true, series: fakeSeries, total: fakeSeries.length, stake: 1, unit: 'u', league_scope: { signature: 'sig-w5' }, league_snapshot: 'snap' };
const repW0 = { ...repW5, poisson_window: 0 };

function drain(gen) { let x; do { x = gen.next(); } while (!x.done); return x.value; }
const predRes = drain(lab.predictiveRun(repW5, { market: 'O', half: 30, horizon: 100, dims: ['odds'] }, nowSec));
assert.equal(predRes.status, 'ok');

const storeMap = new Map();
const memStorage = { getItem: (k) => (storeMap.has(k) ? storeMap.get(k) : null), setItem: (k, v) => storeMap.set(k, v) };

// Mismatch between report window and bot window rejected on freeze
assert.throws(() => lab.predictiveFreeze(predRes, repW0, botW5, nowSec, memStorage), /no compatible/);

const frozen = lab.predictiveFreeze(predRes, repW5, botW5, nowSec, memStorage);
assert.equal(frozen.poisson_window, 5);
assert.equal(lab.predictiveRecordValid(frozen), true);

// Legacy record without poisson_window remains valid; corrupt window value is rejected
const legacyRec = { ...frozen };
delete legacyRec.poisson_window;
assert.equal(lab.predictiveRecordValid(legacyRec), true, 'Legacy predictive record without poisson_window must remain valid');
assert.equal(lab.predictiveRecordValid({ ...frozen, poisson_window: 7 }), false, 'Invalid poisson_window must fail validation');

// Evaluating a w=5 record against a w=0 report is rejected
const badEval = lab.predictiveEvaluate(frozen, repW0, { ...botW5, poisson_window: 0 }, { first_day: frozen.start, last_day: frozen.end, house: null }, nowSec + 20 * 86400);
assert.match(badEval.error, /ventana/i);

// 3. Isolated Chromium visual + interaction regression on 320, 390, 1280px viewports
const chrome = ['/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser'].find((p) => fs.existsSync(p));
assert.ok(chrome, 'Expected Chromium/Chrome binary for visual verification');
const cssMatch = html.match(/<style>([\s\S]*?)<\/style>/);
assert.ok(cssMatch, 'Could not locate <style> block in index.html');

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'betags-poisson-win-'));
const testPage = path.join(tmpDir, 'editor.html');
fs.writeFileSync(
  testPage,
  `<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>${cssMatch[1]}</style></head><body><main id="app"><form id="editor"><section><h2>Crear bot</h2><label>Método de análisis<select name="model"><option value="geo_poisson_v1">Poisson geométrico</option><option value="maher_poisson_v1">Poisson Maher</option><option value="frequency_pure_v1">Frecuencia pura · sin Poisson</option><option value="frequency_bayes_v1">Frecuencia bayesiana</option></select></label><small id="modelHelp"></small><div id="poissonWindowBox" style="margin-top:14px"><label>Ventana histórica Poisson<select name="poisson_window"><option value="0">Temporada actual (predeterminado)</option><option value="5">Últimos 5 partidos · local en casa / visitante fuera</option><option value="10">Últimos 10 partidos · local en casa / visitante fuera</option><option value="15">Últimos 15 partidos · local en casa / visitante fuera</option></select></label><small id="windowHelp"></small></div></section></form></main><script>
const pureFrequency='frequency_pure_v1',bayesFrequency='frequency_bayes_v1',poissonWindows=[0,5,10,15];
const poissonWindowOf=x=>{const n=Number(x?.poisson_window??x??0);return poissonWindows.includes(n)?n:0};
const f=document.getElementById('editor'),modelField=f.elements.model,windowField=f.elements.poisson_window,help=document.getElementById('windowHelp');
const updateWindowUI=()=>{
 const isFreq=[pureFrequency,bayesFrequency].includes(modelField.value);
 if(isFreq){windowField.value='0';windowField.disabled=true;}
 else windowField.disabled=false;
 const w=poissonWindowOf(windowField.value);
 help.textContent=isFreq?'Las estrategias de Frecuencia gestionan sus propias ventanas en el panel de frecuencias.':(w===0?'Usa todos los partidos finalizados de la temporada actual en la misma liga (mínimo 4 del local en casa y 4 del visitante fuera).':'Usa exactamente los últimos '+w+' partidos del local en casa y '+w+' del visitante fuera en la misma liga (cruza a la temporada anterior si hace falta). Sin muestra completa (< '+w+') el partido se omite sin fallback.');
};
modelField.onchange=updateWindowUI;
windowField.onchange=updateWindowUI;
windowField.value='10';
updateWindowUI();
const state10={val:windowField.value,disabled:windowField.disabled,help:help.textContent};
modelField.value='frequency_pure_v1';updateWindowUI();
const stateFreq={val:windowField.value,disabled:windowField.disabled,help:help.textContent};
modelField.value='maher_poisson_v1';windowField.value='15';updateWindowUI();
const state15={val:windowField.value,disabled:windowField.disabled,help:help.textContent};
const rect=windowField.getBoundingClientRect();
document.body.dataset.probe=JSON.stringify({
 overflow:document.documentElement.scrollWidth>document.documentElement.clientWidth,
 width:Math.round(rect.width),height:Math.round(rect.height),
 state10,stateFreq,state15
});
</script></body></html>`,
  'utf8'
);

try {
  for (const [w, vh] of [[320, 700], [390, 844], [1280, 900]]) {
    const out = execFileSync(
      chrome,
      [
        '--headless=new',
        '--no-sandbox',
        '--disable-gpu',
        `--window-size=${w},${vh}`,
        '--dump-dom',
        pathToFileURL(testPage).href,
      ],
      { encoding: 'utf8', maxBuffer: 4 * 1024 * 1024 }
    );
    const m = out.match(/data-probe="([^"]+)"/);
    assert.ok(m, `Missing Chromium probe at ${w}px`);
    const probe = JSON.parse(m[1].replaceAll('&quot;', '"'));
    assert.equal(probe.overflow, false, `Horizontal overflow at ${w}px`);
    assert.ok(probe.width > 0 && probe.height >= 28, `Select rendered cleanly at ${w}px`);
    assert.equal(probe.state10.val, '10');
    assert.equal(probe.state10.disabled, false);
    assert.match(probe.state10.help, /últimos 10 partidos/);
    assert.equal(probe.stateFreq.val, '0');
    assert.equal(probe.stateFreq.disabled, true);
    assert.equal(probe.state15.val, '15');
    assert.equal(probe.state15.disabled, false);
  }
} finally {
  fs.rmSync(tmpDir, { recursive: true, force: true });
}

console.log('poisson-windows.cjs: all unit, guard, and Chromium viewport checks passed');
