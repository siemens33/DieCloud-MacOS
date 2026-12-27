'use strict';
// No SoundCloud account, downloads or copyrighted audio. The only document is a
// locally fulfilled HTML fixture; all other HTTPS requests are blocked.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), path = require('node:path');
const {chromium} = require('playwright');
const fixture = fs.readFileSync(path.join(__dirname,'dc51-pages.html'),'utf8');
const script = fs.readFileSync(path.join(__dirname,'../resources/theme-engine.js'),'utf8')
  .replace('__SETTINGS__',JSON.stringify({modernDesign:true,theme:true,appearance:'dark',volume:0.6}));
const url = 'https://soundcloud.com/__diecloud_local_player__';
test('Native player controls: real browser / local silent media', {timeout:60000}, async t=>{
  const browser=await chromium.launch({executablePath:process.env.CHROMIUM_EXECUTABLE || undefined,args:['--disable-dev-shm-usage']});
  t.after(()=>browser.close());
  const context=await browser.newContext({viewport:{width:980,height:740}});
  await context.route('**/*',r=>r.request().url()===url?r.fulfill({contentType:'text/html',body:fixture}):r.abort());
  await context.addInitScript({content:`window.msg=[];window.webkit={messageHandlers:{diecloudeBridge:{postMessage:m=>msg.push(m)}}};
    if(window.MediaSession)window.beforeDesc=Object.getOwnPropertyDescriptor(MediaSession.prototype,'setActionHandler');
    `+script});
  const page=await context.newPage(), errors=[];
  page.on('pageerror',e=>errors.push(String(e)));
  await page.goto(url);
  await page.evaluate(()=>{
    // Silent one-minute PCM fixture. Do not fetch a real track.
    const n=60*8000*2, b=new ArrayBuffer(44+n), v=new DataView(b);
    const word=(o,s)=>[...s].forEach((c,i)=>v.setUint8(o+i,c.charCodeAt(0)));
    word(0,'RIFF');v.setUint32(4,36+n,true);word(8,'WAVE');word(12,'fmt ');
    v.setUint32(16,16,true);v.setUint16(20,1,true);v.setUint16(22,1,true);v.setUint32(24,8000,true);
    v.setUint32(28,16000,true);v.setUint16(32,2,true);v.setUint16(34,16,true);word(36,'data');v.setUint32(40,n,true);
    window.testSource=URL.createObjectURL(new Blob([b],{type:'audio/wav'}));
    const a=window.current=new Audio(testSource);a.id='local-track';document.body.append(a);
  });
  await page.waitForFunction(()=>current.readyState>=2 && current.seekable.length);
  const el=s=>page.locator(s);
  await t.test('removed shortcuts do not capture keyboard or create a dialog',async()=>{
    assert.equal(await page.evaluate(()=>typeof __diecloude.openCommands),'undefined');
    assert.equal(await page.evaluate(()=>typeof __diecloude.closeCommands),'undefined');
    const search=page.getByRole('searchbox',{name:'Поиск',exact:true});
    await search.fill('Моя музыка');
    await page.keyboard.press('Control+Shift+P');
    await page.keyboard.press('Meta+Shift+P');
    assert.equal(await search.inputValue(),'Моя музыка');
    assert.equal(await search.evaluate(node=>document.activeElement===node),true);
    assert.equal(await el('#dc-player-commands').count(),0);
    await page.keyboard.press('Escape');
    await page.waitForFunction(()=>msg.some(m=>m.type==='escape'));
  });
  await t.test('seeking and track identity still work through the native bridge',async()=>{
    assert.equal(await page.evaluate(()=>__diecloude.seek(10)),true);
    await page.waitForFunction(()=>Math.abs(current.currentTime-10)<0.05);
    assert.equal(await page.evaluate(()=>__diecloude.seekBy(-9)),true);
    await page.waitForFunction(()=>Math.abs(current.currentTime-1)<0.05);
    assert.equal(await page.evaluate(()=>current.playbackRate),1);
    await page.evaluate(()=>document.querySelector('.playbackSoundBadge__titleLink').setAttribute('title','Тестовый трек Б'));
    await page.waitForFunction(()=>msg.filter(m=>m.type==='meta').at(-1)?.title==='Тестовый трек Б');
    await page.evaluate(()=>document.querySelector('.playbackSoundBadge__artist').firstChild.data='Тестовый автор');
    await page.waitForFunction(()=>msg.filter(m=>m.type==='meta').at(-1)?.artist==='Тестовый автор');
  });
  await t.test('position reports avoid full metadata DOM scans',async()=>{
    const result=await page.evaluate(()=>{
      let titles=0;
      const one=Document.prototype.querySelector;
      Document.prototype.querySelector=function(s){if(s==='.playbackSoundBadge__titleLink')titles++;return one.call(this,s);};
      try { for(let i=0;i<32;i++) current.dispatchEvent(new Event('timeupdate')); return titles; }
      finally { Document.prototype.querySelector=one; }
    });
    assert.equal(result,0);
  });
  await t.test('loading another element cannot pause the live native session or steal volume',async()=>{
    await page.getByRole('button',{name:'Воспроизвести',exact:true}).first().click();
    await page.evaluate(()=>current.play());
    await page.waitForFunction(()=>!current.paused);
    await page.evaluate(()=>{window.msg=[];window.preloader=new Audio(testSource);document.body.append(preloader);});
    await page.waitForFunction(()=>preloader.readyState>=2);
    await page.evaluate(()=>{preloader.volume=.2;preloader.dispatchEvent(new Event('ended'));});
    await page.waitForTimeout(300);
    assert.equal(await page.evaluate(()=>__diecloude.settings.volume),0.6);
    assert.equal(await page.evaluate(()=>msg.some(m=>m.type==='state' && !m.playing)),false);
    assert.equal(await page.evaluate(()=>__diecloude._activeMediaForEqualizer()===current),true);
    await page.evaluate(()=>current.pause());
  });
  await t.test('teardown and reinjection restore prototype, actions and one style',async()=>{
    const result=await page.evaluate(()=>{
      let site=()=>{};window.site=site;
      navigator.mediaSession?.setActionHandler('nexttrack',site);
      window.priorEngine=window.__diecloude;priorEngine.destroy();
      return !window.beforeDesc || MediaSession.prototype.setActionHandler===beforeDesc.value;
    });
    assert.equal(result,true);
    await page.addScriptTag({content:script});
    await page.evaluate(()=>priorEngine.destroy()); // A stale reference must not remove the reinstalled UI.
    assert.equal(await el('#dc-player-commands').count(),0);
    assert.equal(await el('#diecloude-theme-engine').count(),1);
    assert.equal(await page.evaluate(()=>__diecloude._scNext===window.site),true);
    await page.evaluate(()=>URL.revokeObjectURL(testSource));
  });
  assert.deepEqual(errors,[]);
});
