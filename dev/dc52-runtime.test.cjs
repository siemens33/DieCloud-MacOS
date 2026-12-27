'use strict';
// Exercise the exact injected script. Nothing crosses the local route handler.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {chromium} = require('playwright');

const settings = {modernDesign:true, appearance:'dark', adBlock:true, volume:0.6, isMuted:false};
const script = fs.readFileSync(path.join(__dirname,'../resources/theme-engine.js'),'utf8')
  .replace('__SETTINGS__',JSON.stringify(settings));
const root = 'https://soundcloud.com/__diecloud_local_runtime__';
const dock = `<section class="playControls">
  <button class="playControls__play" data-action="play">Play</button>
  <button class="skipControl__next" data-action="next">Next</button>
  <button class="playbackSoundBadge__like" data-action="like">Like</button>
  <div class="playbackSoundBadge">
    <a class="playbackSoundBadge__titleLink" href="/local/track">BonBon</a>
    <span class="playbackSoundBadge__artist">Тест</span>
  </div>
</section>`;
const html = `<!doctype html><meta charset="utf-8"><body>
  <button class="playControl" data-action="hero">Preview</button>
  <button aria-label="Next page" data-action="page">Next page</button>
  <button class="playbackSoundBadge__like" data-action="other">Like a different song</button>
  <article class="trackItem" id="promo"><span>Sponsored</span></article>
  <article id="banner" class="adBanner">Banner</article>
  ${dock}`;
const init = `
  window.messages = [];
  window.actions = [];
  window.webkit = {messageHandlers:{diecloudeBridge:{postMessage:m => messages.push(m)}}};
  document.addEventListener('click', event => actions.push(event.target.dataset.action));
  window.currentHooks = () => [Audio, HTMLAudioElement.prototype.play, Document.prototype.createElement,
    HTMLAudioElement.prototype.setAttribute, Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype,'src').set];
  window.originalHooks = currentHooks();
  // Twelve seconds of digital silence in a local WAV, seekable in Chromium.
  window.silentSource = () => {
    const n = 12 * 8000 * 2, bytes = new ArrayBuffer(44 + n), v = new DataView(bytes);
    const text = (offset, word) => [...word].forEach((ch,i)=>v.setUint8(offset+i,ch.charCodeAt(0)));
    text(0,'RIFF'); v.setUint32(4,36+n,true); text(8,'WAVEfmt ');
    v.setUint32(16,16,true); v.setUint16(20,1,true); v.setUint16(22,1,true);
    v.setUint32(24,8000,true); v.setUint32(28,16000,true);
    v.setUint16(32,2,true); v.setUint16(34,16,true); text(36,'data'); v.setUint32(40,n,true);
    return URL.createObjectURL(new Blob([bytes],{type:'audio/wav'}));
  };
  window.loadedAudio = async () => {
    const a = new Audio(silentSource());
    await new Promise((resolve,reject) => { a.oncanplay=resolve; a.onerror=()=>reject(a.error.message); });
    return a;
  };`;

test('DieCloud runtime ownership, lifecycle and trust boundaries', {timeout:60000}, async t=>{
  const browser = await chromium.launch({executablePath:process.env.CHROMIUM_EXECUTABLE || undefined});
  t.after(()=>browser.close());
  const context = await browser.newContext();
  await context.route('**/*',r=>new URL(r.request().url()).pathname===new URL(root).pathname
    ? r.fulfill({contentType:'text/html',body:html}) : r.abort());
  await context.addInitScript({content:init+'\n'+script});
  const page = await context.newPage(), errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  const start = () => page.goto(root);
  const wait = condition => page.waitForFunction(condition,null,{timeout:2500});

  await t.test('shortcuts target only enabled controls in a visible player', async()=>{
    await start();
    assert.deepEqual(await page.evaluate(()=>{
      const api=window.__diecloude, dock=document.querySelector('.playControls');
      api.toggleLike();
      dock.querySelector('.skipControl__next').setAttribute('aria-disabled','true');
      api.next();
      dock.hidden=true;
      api.togglePlay();
      dock.remove();
      api.togglePlay(); api.next(); api.toggleLike();
      return actions;
    }),['like']);
  });

  await t.test('preloading while paused keeps seek, native state and volume on the active detached track',async()=>{
    await start();
    await page.evaluate(async()=>{
      const track=window.track=await loadedAudio();
      await track.play(); track.pause(); track.currentTime=2;
    });
    await wait(()=>!track.seeking && track.paused);
    await page.evaluate(async()=>{
      messages.length=0;
      const other=window.other=await loadedAudio();
      other.volume=0.15; other.muted=true;
      document.body.append(other);
    });
    await page.waitForTimeout(280);
    assert.deepEqual(await page.evaluate(()=>{
      const api=window.__diecloude;
      const before=[api.settings.volume, api.settings.isMuted, messages.filter(m=>m.type==='state').length];
      api.seekBy(4); api.setVolume(0.35);
      return [...before,api._activeMediaForEqualizer()===track,track.currentTime,other.currentTime,track.volume];
    }),[0.6,false,0,true,6,0,0.35]);
  });

  await t.test('one native seek report and zero duplicates for 32 identical paused ticks',async()=>{
    await start();
    await page.evaluate(async()=>{window.track=await loadedAudio();});
    assert.deepEqual(await page.evaluate(()=>{
      messages.length=0;
      __diecloude.seek(4);
      for (let i=0;i<32;i++) track.dispatchEvent(new Event('timeupdate'));
      return messages.filter(m=>m.type==='state').map(m=>m.position);
    }),[4]);
  });

  await t.test('a rapid seek reaches the system session even inside the playback throttle',async()=>{
    await start();
    await page.evaluate(async()=>{window.track=await loadedAudio(); await track.play();});
    assert.equal(await page.evaluate(()=>{
      messages.length=0;
      __diecloude.seek(7);
      return messages.find(m=>m.type==='state' && m.playing && Math.abs(m.position-7)<0.05)!=null;
    }),true);
  });

  await t.test('reinjection reuses the active graph, then restores hooks and unsubscribes',async()=>{
    await start();
    await page.evaluate(async()=>{
      __diecloude.set('equalizerEnabled',true);
      window.track=await loadedAudio();
      await track.play();
      window.graph=__diecloudeEqualizer.graphs.get(track);
    });
    await page.addScriptTag({content:script});
    assert.equal(await page.evaluate(()=>{
      const api=window.__diecloude;
      api.set('equalizerEnabled',true);
      return api._activeMediaForEqualizer()===track && !track.paused && graph &&
        __diecloudeEqualizer.graphs.get(track)===graph;
    }),true);
    await page.evaluate(()=>{
      __diecloude.destroy();
      messages.length=0;
      track.pause(); track.volume=0.2; track.dispatchEvent(new Event('timeupdate'));
    });
    await page.waitForTimeout(280);
    assert.deepEqual(await page.evaluate(()=>[
      currentHooks().every((hook,i)=>hook===originalHooks[i]),
      __diecloudeEqualizer.elements.size, messages.length
    ]),[true,0,0]);
  });

  await t.test('sequential detached tracks release inactive graph references without DOM changes',async()=>{
    await start();
    await page.evaluate(()=>__diecloude.set('equalizerEnabled',true));
    await page.waitForTimeout(250);
    assert.equal(await page.evaluate(async()=>{
      for (let i=0;i<10;i++) {
        const track=await loadedAudio();
        await track.play(); track.pause();
        URL.revokeObjectURL(track.src);
      }
      return __diecloudeEqualizer.elements.size;
    }),1);
  });

  await t.test('video previews do not take over music controls or stored volume',async()=>{
    await start();
    assert.deepEqual(await page.evaluate(async()=>{
      window.track=await loadedAudio(); await track.play();
      const video=document.createElement('video'); video.muted=true;
      video.src=silentSource(); await video.play();
      return [__diecloude._activeMediaForEqualizer()===track,video.muted,video.crossOrigin];
    }),[true,true,null]);
  });

  await t.test('advertising controls are reversible and never persist a temporary mute',async()=>{
    await start();
    await page.evaluate(async()=>{
      const ad=window.ad=await loadedAudio();
      ad.setAttribute('data-ad','');
      document.body.append(ad);
      __diecloude.refresh();
    });
    await page.waitForTimeout(250);
    assert.deepEqual(await page.evaluate(()=>{
      const visible=id=>!!document.getElementById(id)?.getClientRects().length;
      const before=[visible('promo'),visible('banner'),ad.muted,__diecloude.settings.isMuted];
      __diecloude.set('adBlock',false);
      return [...before,visible('promo'),visible('banner'),ad.muted];
    }),[false,false,true,false,true,true,false]);
  });

  await t.test('real repeated title is preserved and sensitive or oversized links stay on the page',async()=>{
    await start();
    await wait(()=>messages.some(m=>m.type==='meta'));
    assert.equal(await page.evaluate(()=>messages.filter(m=>m.type==='meta').at(-1).title),'BonBon');
    await page.evaluate(()=>{
      const link=document.querySelector('.playbackSoundBadge__titleLink');
      link.title='Changed';
      link.href='/artist/track?secret_token=local_test_value';
      const img=document.createElement('img'); img.src='data:image/png;base64,'+'A'.repeat(34000);
      const avatar=document.createElement('span'); avatar.className='playbackSoundBadge__avatar';
      avatar.append(img); link.parentElement.append(avatar);
    });
    await wait(()=>messages.some(m=>m.title==='Changed'));
    const meta=await page.evaluate(()=>messages.filter(m=>m.type==='meta').at(-1));
    assert.equal(meta.trackURL,'');
    assert.equal(meta.artwork,'');
    assert.equal(meta.artworkFallback,'');
  });

  await t.test('late mounting and removal restore player diagnostics even with custom design off',async()=>{
    await start();
    await page.clock.install();
    await page.evaluate(()=>{__diecloude.set('modernDesign',false); document.querySelector('.playControls').remove();});
    await page.clock.runFor(5500);
    await page.evaluate(markup=>document.body.insertAdjacentHTML('beforeend',markup),dock);
    await page.clock.runFor(400);
    assert.deepEqual(await page.evaluate(()=>messages.filter(m=>m.type.startsWith('player')).map(m=>m.type)),
      ['playerMissing','playerFound']);
  });

  await t.test('same hostname on another port is not a trusted origin',async()=>{
    await page.goto(root.replace('.com/','.com:444/'));
    assert.equal(await page.evaluate(()=>typeof window.__diecloude),'undefined');
  });
  assert.deepEqual(errors,[]);
});
