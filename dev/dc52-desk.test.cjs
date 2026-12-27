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
const url = 'https://soundcloud.com/__diecloud_local_desk__';
test('Listening desk: real browser / local silent media', {timeout:60000}, async t=>{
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
  const open=()=>page.evaluate(()=>__diecloude.openCommands());
  const close=()=>page.evaluate(()=>__diecloude.closeCommands());
  const lookup=el('#dc-cmd-filter');
  const range=page.getByRole('slider',{name:'Позиция воспроизведения'});
  await t.test('track identity, keyboard seek and scrubber commit',async()=>{
    assert.equal(await open(),true);
    assert.match(await el('.dc-desk-trackname').innerText(),/Сторона тишины/);
    assert.equal(await el('.dc-desk-timeline').isVisible(),true);
    await lookup.fill('перемотка плюс');await lookup.press('Enter');
    await page.waitForFunction(()=>Math.abs(current.currentTime-10)<0.05);
    await open();await range.focus();await range.press('ArrowRight');
    await page.waitForFunction(()=>Math.abs(current.currentTime-11)<0.05);
    await lookup.fill('перемотка минус');await lookup.press('Enter');
    await page.waitForFunction(()=>Math.abs(current.currentTime-1)<0.05);
    // Previous/next media, UI filtering and scrubbing must never change playback speed.
    assert.equal(await page.evaluate(()=>current.playbackRate),1);
  });
  await t.test('in-place metadata changes propagate without a playback tick',async()=>{
    await open();
    await page.evaluate(()=>document.querySelector('.playbackSoundBadge__titleLink').setAttribute('title','Тестовый трек Б'));
    await page.waitForFunction(()=>document.querySelector('.dc-desk-trackname').textContent==='Тестовый трек Б');
    await page.evaluate(()=>document.querySelector('.playbackSoundBadge__artist').firstChild.data='Тестовый автор');
    await page.waitForFunction(()=>document.querySelector('.dc-desk-artist').textContent==='Тестовый автор');
    assert.equal(await page.evaluate(()=>msg.filter(m=>m.type==='meta').at(-1).title),'Тестовый трек Б');
  });
  await t.test('no live-control rediscovery while typing, no metadata DOM scans on position reports',async()=>{
    await lookup.focus();
    await page.evaluate(()=>{
      window.lookups={controls:0, titles:0};
      const one=Document.prototype.querySelector, all=Document.prototype.querySelectorAll;
      Document.prototype.querySelector=function(s){if(s==='.playbackSoundBadge__titleLink')lookups.titles++;return one.call(this,s);};
      Document.prototype.querySelectorAll=function(s){if(s==='.playControls, [data-testid="play-controls"]')lookups.controls++;return all.call(this,s);};
      window.restore=()=>{Document.prototype.querySelector=one;Document.prototype.querySelectorAll=all;};
    });
    await lookup.pressSequentially('playback');
    await page.evaluate(()=>{for(let i=0;i<32;i++)current.dispatchEvent(new Event('timeupdate'));});
    assert.deepEqual(await page.evaluate(()=>lookups),{controls:0,titles:0});
    await page.evaluate(()=>restore());await close();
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
  await t.test('teardown and reinjection restore prototype, actions, one dialog and one style',async()=>{
    const result=await page.evaluate(()=>{
      let site=()=>{};window.site=site;
      navigator.mediaSession?.setActionHandler('nexttrack',site);
      window.priorEngine=window.__diecloude;priorEngine.destroy();
      return !window.beforeDesc || MediaSession.prototype.setActionHandler===beforeDesc.value;
    });
    assert.equal(result,true);
    await page.addScriptTag({content:script});
    await open();
    await page.evaluate(()=>priorEngine.destroy()); // A stale reference must not remove the reinstalled UI.
    assert.equal(await el('#dc-player-commands').count(),1);
    assert.equal(await el('#diecloude-theme-engine').count(),1);
    assert.equal(await page.evaluate(()=>__diecloude._scNext===window.site),true);
    if (process.env.DC51_SCREENSHOTS) {
      await page.evaluate(()=>{
        document.querySelector('.playbackSoundBadge__titleLink').setAttribute('title','Сторона тишины');
        document.querySelector('.playbackSoundBadge__artist').firstChild.data='Вереск';
        // Mark this specific media active on reinjection before recording the paused preview.
        current.dispatchEvent(new Event('playing'));current.currentTime=21;
        current.dispatchEvent(new Event('timeupdate'));
      });
      await page.waitForFunction(()=>document.querySelector('.dc-desk-trackname').textContent==='Сторона тишины');
      await page.mouse.move(5,5);
      await lookup.focus();
      fs.mkdirSync(process.env.DC51_SCREENSHOTS,{recursive:true});
      await page.screenshot({path:path.join(process.env.DC51_SCREENSHOTS,'DieCloud-5.2-player.png')});
    }
    await page.evaluate(()=>URL.revokeObjectURL(testSource));
  });
  assert.deepEqual(errors,[]);
});
