'use strict';
// Manual, transport-isolated retention probe. Reports post-GC object counts,
// not total app RAM. Pass one or more exact engine versions for comparison.
const fs=require('node:fs'),path=require('node:path');
const {chromium}=require('playwright');
const files=process.argv.slice(2);
if(!files.length) files.push(path.resolve(__dirname,'../resources/theme-engine.js'));
const url='https://soundcloud.com/__diecloud_lifecycle__';
(async()=>{
  const browser=await chromium.launch({executablePath:process.env.CHROMIUM_EXECUTABLE||undefined});
  try {
    for(const file of files) {
      const code=fs.readFileSync(file,'utf8').replace('__SETTINGS__',JSON.stringify({modernDesign:true,equalizerEnabled:true,volume:.5}));
      const c=await browser.newContext();
      try {
        await c.route('**/*',r=>r.request().url()===url?r.fulfill({contentType:'text/html',body:'<!doctype html><body><div class="playControls"></div></body>'}):r.abort());
        await c.addInitScript({content:code});
        const p=await c.newPage(),cdp=await c.newCDPSession(p);
        await p.goto(url);
        await p.evaluate(()=>{
          window.refs=[];window.historyRefs=[];
          const b=new ArrayBuffer(16044),v=new DataView(b),w=(off,s)=>[...s].forEach((ch,i)=>v.setUint8(off+i,ch.charCodeAt(0)));
          w(0,'RIFF');v.setUint32(4,b.byteLength-8,true);w(8,'WAVEfmt ');v.setUint32(16,16,true);
          v.setUint16(20,1,true);v.setUint16(22,1,true);v.setUint32(24,8000,true);v.setUint32(28,16000,true);
          v.setUint16(32,2,true);v.setUint16(34,16,true);w(36,'data');v.setUint32(40,b.byteLength-44,true);
          window.fixtureWav=new Blob([b],{type:'audio/wav'});
        });
        const samples=[];
        for(let batch=0;batch<5;batch++){
          for(let index=0;index<10;index++){
            await p.evaluate(async()=>{
              const src=URL.createObjectURL(fixtureWav),a=new Audio(src);
              await new Promise((ok,fail)=>{a.oncanplay=ok;a.onerror=()=>fail(new Error('silent local WAV failed'));});
              await a.play();a.pause();URL.revokeObjectURL(src);refs.push(new WeakRef(a));historyRefs.push(new WeakRef(window.__diecloude));
            });
            if(index%2===0) await p.addScriptTag({content:code}).then(script=>script.evaluate(n=>n.remove()));
          }
          await p.waitForTimeout(550);
          await cdp.send('HeapProfiler.collectGarbage');await cdp.send('HeapProfiler.collectGarbage');
          samples.push(await p.evaluate(()=>({tracksCreated:refs.length,stillHeld:refs.filter(r=>r.deref()).length,
            enginesHeld:new Set(historyRefs.map(r=>r.deref()).filter(Boolean)).size,activeGraphEntries:window.__diecloudeEqualizer.elements.size})));
        }
        console.log(JSON.stringify({source:file,samples}));
      } finally {await c.close();}
    }
  } finally {await browser.close();}
})().catch(err=>{console.error(err);process.exitCode=1;});
