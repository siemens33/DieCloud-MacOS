'use strict';
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
const {chromium}=require('playwright');
const source=process.argv[2]; const pngDir=process.argv[3];
const initial={modernDesign:true,theme:true,roundedCards:true,artworkHover:true,adBlock:false,equalizerEnabled:false,appearance:'system',accent:'mono',volume:0.7};
const engine=fs.readFileSync(path.join(source,'resources/theme-engine.js'),'utf8').replace('__SETTINGS__',JSON.stringify(initial));
const fixture=fs.readFileSync(path.join(source,'dev/dc51-pages.html'),'utf8');
(async()=>{
 const browser=await chromium.launch({executablePath:process.env.CHROMIUM_EXECUTABLE,headless:true,args:['--disable-dev-shm-usage']});
 let passed=0;
 const scenarios=[];
 try {
  for(const dpr of [1,1.25,1.5,2]) for(const colorScheme of ['light','dark']) {
    const context=await browser.newContext({deviceScaleFactor:dpr,viewport:{width:1000,height:720},colorScheme,reducedMotion:'reduce'});
    try {
      await context.route('**/*',r=>new URL(r.request().url()).pathname==='/__local_fixture__'?r.fulfill({contentType:'text/html',body:fixture}):r.abort());
      await context.addInitScript({content:engine});
      const p=await context.newPage(),errs=[]; p.on('pageerror',e=>errs.push(String(e)));
      await p.goto('https://soundcloud.com/__local_fixture__');
      for(const width of [760,1000]) for(const route of ['track','artist','collection']){
        await p.setViewportSize({width,height:720});
        await p.evaluate(id=>location.hash=id,route);
        await p.locator('#'+route).waitFor({state:'visible'});
        await p.waitForFunction(()=>{const n=document.querySelector('[data-dc-playerbar]');return n&&Math.abs(parseFloat(getComputedStyle(document.body).paddingBottom)-n.offsetHeight)<2;});
        const found=await p.evaluate(()=>{
           const bar=document.querySelector('[data-dc-playerbar]');
           const actions=Array.from(bar.querySelectorAll('button,input,a[href]'),e=>{
              const r=e.getBoundingClientRect();
              const t=document.elementFromPoint(r.left+r.width/2,r.top+r.height/2);
              return r.width>0&&r.height>0&&r.left>=-1&&r.right<=innerWidth+1&&!!t&&(t===e||e.contains(t));
           });
           return {dpr:devicePixelRatio,scheme:getComputedStyle(document.documentElement).colorScheme,scroll:document.documentElement.scrollWidth,
             controls:actions.length,blocked:actions.filter(x=>!x).length,blur:getComputedStyle(bar).backdropFilter};
        });
        assert.equal(found.dpr,dpr);assert.equal(found.scheme,colorScheme);assert.ok(found.scroll<=width+1);assert.equal(found.controls,12);assert.equal(found.blocked,0);assert.equal(found.blur,'none');
        if(pngDir&&width===1000&&route!=='collection'){const file=path.join(pngDir,route+'-'+colorScheme+'-dpr'+dpr+'.png');fs.mkdirSync(pngDir,{recursive:true});await p.screenshot({path:file});}
        scenarios.push({dpr,colorScheme,width,route,...found});passed++;
      }
      assert.deepEqual(errs,[]);
    } finally {await context.close();}
  }
 } finally {await browser.close();}
 console.log(JSON.stringify({environment:'Linux Chromium, off-origin traffic blocked; DPR emulation is not Windows per-monitor DPI',passed,scenarios},null,2));
})().catch(e=>{console.error(e);process.exitCode=1;});
