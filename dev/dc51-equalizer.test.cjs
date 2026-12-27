'use strict';
// Optional CHROMIUM_EXECUTABLE=/path/to/chromium. All web requests are intercepted.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { chromium } = require('playwright');
const engine = fs.readFileSync(path.join(__dirname, '../resources/theme-engine.js'), 'utf8');
const example = Buffer.alloc(44 + 2 * 48000);
example.write('RIFF', 0); example.writeUInt32LE(example.length - 8, 4); example.write('WAVEfmt ', 8);
example.writeUInt32LE(16, 16); example.writeUInt16LE(1, 20); example.writeUInt16LE(1, 22);
example.writeUInt32LE(48000, 24); example.writeUInt32LE(96000, 28);
example.writeUInt16LE(2, 32); example.writeUInt16LE(16, 34); example.write('data', 36);
example.writeUInt32LE(example.length - 44, 40);
for (let i = 0; i < 48000; i++) example.writeInt16LE(Math.round(1250 * Math.sin(2 * Math.PI * 1000 * i / 48000)), 44 + 2 * i);

const bands = [32,64,125,250,500,1000,2000,4000,8000,16000];
const flat = bands.map(() => 0);

for (const rate of [48000,16000]) test('production equalizer on '+rate+' Hz output boosts a real local 1 kHz input without reattachment', {timeout:45000}, async (t) => {
  const browser = await chromium.launch({headless:true, executablePath:process.env.CHROMIUM_EXECUTABLE || undefined, args:['--disable-dev-shm-usage']});
  t.after(() => browser.close());
  const context = await browser.newContext();
  await context.route('**/*', async (route) => {
    const url = new URL(route.request().url());
    if (url.origin !== 'https://soundcloud.com') return route.abort();
    if (url.pathname === '/__diecloud_eq.wav') return route.fulfill({contentType:'audio/wav', body:example});
    if (url.pathname === '/__diecloud_eq_test__') return route.fulfill({contentType:'text/html',body:`
      <!doctype html><title>Synthetic equalizer smoke</title>
      <button id="start">Run 1 kHz</button><audio id="tone" loop preload="none" src="/__diecloud_eq.wav"></audio>
      <script>document.getElementById('start').onclick=()=>document.getElementById('tone').play().catch(e=>{window.playError=e.message;});</script>
    `});
    return route.abort();
  });
  // Fix only the test device rate; all nodes, samples, filters and measurements are real.
  await context.addInitScript({content:`{const Native=window.AudioContext;
    window.AudioContext=class extends Native {constructor(options={}){super({...options,sampleRate:${rate}});}};}
  `+engine.replace('__SETTINGS__',JSON.stringify({
    modernDesign:false,adBlock:false, equalizerEnabled:true, equalizerNormalization:false,
    equalizerBands:flat, volume:0.8, isMuted:false,
  }))});
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', e => errors.push(String(e)));
  await page.goto('https://soundcloud.com/__diecloud_eq_test__');
  await page.click('#start');
  await page.waitForFunction(() => window.playError || (window.__diecloudeEqualizer?.context?.state==='running'
    && window.__diecloudeEqualizer.graphs.has(document.getElementById('tone')) && document.getElementById('tone').currentTime>0.05));
  await page.evaluate(() => {
    if (window.playError) throw new Error(window.playError);
    const eq = window.__diecloudeEqualizer, media = document.getElementById('tone'), graph = eq.graphs.get(media);
    const analyser = eq.context.createAnalyser();
    analyser.fftSize = 4096;
    // Measure without sending test audio to a device.
    graph.compressor.disconnect(eq.context.destination);
    graph.compressor.connect(analyser);
    window.eqFixture = {graph,media,analyser};
  });
  const readings = async (settings) => page.evaluate(async (settings) => {
    const {graph,media,analyser} = window.eqFixture;
    window.__diecloude.setAll(settings);
    await new Promise(r => setTimeout(r, 260));
    const values = new Float32Array(analyser.fftSize);
    analyser.getFloatTimeDomainData(values);
    return {rms:Math.sqrt(values.reduce((a,b)=>a+b*b,0)/values.length),
      gains:graph.filters.map(f=>f.gain.value), freqs:graph.filters.map(f=>f.frequency.value),
      threshold:graph.compressor.threshold.value, ratio:graph.compressor.ratio.value,
      playing:!media.paused, sameGraph:window.__diecloudeEqualizer.graphs.get(media)===graph};
  },settings);
  const base = await readings({equalizerEnabled:true,equalizerBands:flat});
  assert.deepEqual(base.freqs,bands.map(f=>Math.min(f,rate/2)));
  const all=await readings({equalizerEnabled:true,equalizerBands:bands.map(()=>2)});
  assert.deepEqual(all.gains,bands.map(f=>f < rate/2 ? 2 : 0));
  assert.ok(base.rms>0.005 && base.playing && base.sameGraph,'non-silent actual audio signal');
  const boostedBands=flat.map((n,i)=>i===5 ? 8 : n);
  const boost = await readings({equalizerBands:boostedBands});
  const delta = 20*Math.log10(boost.rms/base.rms);
  assert.ok(delta>=6.8&&delta<=9.2, `expected roughly +8 dB, got ${delta} dB`);
  const off = await readings({equalizerEnabled:false});
  assert.deepEqual(off.gains,flat);
  assert.ok(Math.abs(20*Math.log10(off.rms/base.rms))<1, 'turning EQ off restores baseline');
  const normalization = await readings({equalizerNormalization:true});
  assert.equal(normalization.threshold,-24);
  assert.equal(normalization.ratio,4);
  assert.ok(normalization.sameGraph && normalization.playing);
  assert.deepEqual(errors,[]);
  console.log(`Synthetic 1 kHz (output ${rate} Hz): measured ${delta.toFixed(2)} dB at +8 dB, real Chromium audio graph`);
});
