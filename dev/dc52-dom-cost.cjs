'use strict';
// Compare selected DOM operations (NOT wall-clock speed) with a previous engine.
// node dev/dc52-dom-cost.cjs /path/to/old/theme-engine.js resources/theme-engine.js
const {chromium}=require('playwright');
const fs=require('node:fs'),path=require('node:path');
const sources=process.argv.slice(2);
if(!sources.length) throw Error('Pass one or more paths to theme-engine.js');
const fixture=fs.readFileSync(path.join(__dirname,'dc51-pages.html'),'utf8');
const buf=Buffer.alloc(1644);buf.write('RIFF');buf.writeUInt32LE(buf.length-8,4);
buf.write('WAVEfmt ',8);buf.writeUInt32LE(16,16);buf.writeUInt16LE(1,20);buf.writeUInt16LE(1,22);
buf.writeUInt32LE(8000,24);buf.writeUInt32LE(16000,28);buf.writeUInt16LE(2,32);buf.writeUInt16LE(16,34);
buf.write('data',36);buf.writeUInt32LE(buf.length-44,40);
const url='https://soundcloud.com/__local_cost__';
(async()=>{
 const browser=await chromium.launch({executablePath:process.env.CHROMIUM_EXECUTABLE||undefined});
 try{
  for(const file of sources){
   const context=await browser.newContext();
   try{
    await context.route('**/*',r=>r.request().url()===url?r.fulfill({contentType:'text/html',body:fixture}):r.abort());
    await context.addInitScript({content:fs.readFileSync(file,'utf8').replace('__SETTINGS__','{"modernDesign":true,"theme":true}')});
    const p=await context.newPage();await p.goto(url);
    await p.evaluate(src=>{const a=window.sample=new Audio(src);document.body.append(a);},'data:audio/wav;base64,'+buf.toString('base64'));
    await p.waitForFunction(()=>sample.readyState>=2);await p.evaluate(()=>__diecloude.openCommands());
    await p.waitForTimeout(650);
    await p.evaluate(()=>{
     const one=Document.prototype.querySelector,all=Document.prototype.querySelectorAll;
     window.probes={dock:0,title:0};
     Document.prototype.querySelector=function(s){if(s==='.playbackSoundBadge__titleLink')probes.title++;return one.call(this,s);};
     Document.prototype.querySelectorAll=function(s){if(s==='.playControls, [data-testid="play-controls"]')probes.dock++;return all.call(this,s);};
    });
    await p.locator('#dc-cmd-filter').pressSequentially('playback');
    const dock=await p.evaluate(()=>probes.dock);
    const title=await p.evaluate(()=>{probes.title=0;for(let i=0;i<32;i++)sample.dispatchEvent(new Event('timeupdate'));return probes.title;});
    console.log(JSON.stringify({source:file,dockQueriesFor8Keystrokes:dock,titleQueriesFor32PausedPositionEvents:title}));
   } finally {await context.close();}
  }
 } finally {await browser.close();}
})().catch(err=>{console.error(err);process.exitCode=1;});
