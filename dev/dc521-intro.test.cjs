'use strict';
// Exercise the packed shell, not a component approximation. The routine checks need no network.
const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path');
const {chromium,webkit}=require('playwright');
const html=fs.readFileSync(path.join(__dirname,'../resources/shell.html'),'utf8');
const clip=fs.readFileSync(process.env.DC_INTRO_TEST_MEDIA||path.join(__dirname,'../resources/first-launch.mp4')).toString('base64');
for(const [name,engine] of [['chromium',chromium],['webkit',webkit]]) {
  test('first-launch film / '+name,{timeout:50000},async t=>{
    const browser=await engine.launch({executablePath:name==='chromium'?process.env.CHROMIUM_EXECUTABLE||undefined:undefined});
    t.after(()=>browser.close());
    const page=await browser.newPage({viewport:{width:920,height:522},colorScheme:'dark',reducedMotion:'no-preference'});
    const url='https://ident.invalid/',requests=[],errors=[];
    await page.route(/^https?:\/\//,r=>{requests.push(r.request().url());return r.request().url()===url?r.fulfill({contentType:'text/html',body:html}):r.abort();});
    page.on('pageerror',e=>errors.push(String(e)));
    await page.addInitScript(name=>{
      window.events=[];const bridge={postMessage:m=>events.push(m.action)};
      if(name==='webkit')Object.defineProperty(window,'webkit',{configurable:true,value:{messageHandlers:{diecloud:bridge}}});
      else {window.chrome||={};window.chrome.webview=bridge;}
    },name);
    await page.goto(url);
    const render=view=>page.evaluate(view=>DieCloud.render({view,settings:{appearance:'dark'},vpn:{}}),view);
    const events=()=>page.evaluate(()=>events);
    const reset=async()=>{await render('welcome');await page.evaluate(()=>events.length=0);};
    await page.evaluate(()=>events.length=0);await render('cinematic');
    // Actual codec support differs by host; when supported, require advancing frames, not just play().
    const canPlay=await page.locator('video').evaluate(v=>{
      window.maxFilmTime=0;window.filmEvidence=[];
      v.addEventListener('timeupdate',()=>{window.maxFilmTime=Math.max(maxFilmTime,v.currentTime);});
      for(const type of ['loadedmetadata','error','playing','ended','abort'])v.addEventListener(type,()=>filmEvidence.push([type,v.error?.code,v.currentTime]));
      return v.canPlayType('video/mp4; codecs="avc1.42E01E, mp4a.40.2"');
    });
    if(canPlay){
      await page.evaluate(clip=>DieCloud.playCinematic(clip),clip);
      await page.waitForFunction(()=>window.maxFilmTime>.08||document.querySelector('video').currentTime>.08,undefined,{timeout:2800}).catch(async e=>{
        throw Error(e.message+' '+JSON.stringify(await page.locator('video').evaluate(v=>({events,filmEvidence,paused:v.paused,time:v.currentTime,
          ready:v.readyState,network:v.networkState,err:v.error?.message,hidden:document.hidden,motion:matchMedia('(prefers-reduced-motion: reduce)').matches}))));
      });
      await page.waitForFunction(()=>events.includes('cinematicDone'),undefined,{timeout:7500});
    }else{
      await page.evaluate(clip=>DieCloud.playCinematic(clip),clip);
      await page.waitForFunction(()=>events.includes('cinematicDone'),undefined,{timeout:7800});
      t.diagnostic('Codec unavailable here: verified fail-open path (no playback claim).');
    }
    assert.deepEqual(await events(),['cinematicMedia','cinematicDone']);
    assert.equal(await page.locator('video').getAttribute('src'),null);
    await page.reload();
    for(const mode of ['click','Escape','Enter',' ']){
      await reset();await render('cinematic');
      assert.equal(await page.locator(':focus').getAttribute('id'),'cinematic-skip');
      assert.ok(await page.locator('#cinematic').isVisible());
      assert.equal(await page.locator('#welcome').isVisible(),false);
      if(mode==='click')await page.getByRole('button',{name:'Пропустить заставку'}).click();else await page.keyboard.press(mode);
      await page.evaluate(()=>document.querySelector('#cinematic-skip').click());
      assert.deepEqual(await events(),['cinematicMedia','cinematicDone']);
      // A late async media reply may never start audio after skip.
      await page.evaluate(()=>DieCloud.playCinematic('AAAA'));
      assert.equal(await page.locator('video').getAttribute('src'),null);
      await render('welcome');await page.evaluate(()=>DieCloud.focus());
      assert.equal(await page.locator(':focus').getAttribute('data-action'),'welcomeDone');
    }
    await reset();await page.emulateMedia({reducedMotion:'reduce'});
    await page.waitForFunction(()=>matchMedia('(prefers-reduced-motion: reduce)').matches,undefined,{timeout:1500});
    await render('cinematic');assert.deepEqual(await events(),['cinematicDone']);
    await reset();await page.emulateMedia({reducedMotion:'no-preference'});await render('cinematic');
    await page.emulateMedia({reducedMotion:'reduce'});
    await page.waitForFunction(()=>events.includes('cinematicDone'),undefined,{timeout:1500});
    assert.deepEqual(await events(),['cinematicMedia','cinematicDone']);
    await reset();await page.emulateMedia({reducedMotion:'no-preference'});await render('cinematic');
    await page.evaluate(()=>DieCloud.playCinematic('not-base64!'));
    assert.deepEqual(await events(),['cinematicMedia','cinematicDone']);
    // Deterministically exercise audible autoplay restriction, keyboard mute/unmute and duplicate requests.
    await reset();await render('cinematic');await render('cinematic');
    await page.evaluate(()=>{
      const v=document.querySelector('video');window.playMuted=[];
      v.play=()=>{playMuted.push(v.muted);return playMuted.length===1?Promise.reject(new DOMException('gesture','NotAllowedError')):Promise.resolve();};
    });
    await page.evaluate(clip=>DieCloud.playCinematic(clip),clip);
    assert.deepEqual(await page.evaluate(()=>playMuted),[false,true]);
    assert.deepEqual(await events(),['cinematicMedia']);
    await page.evaluate(clip=>DieCloud.playCinematic(clip),clip);
    await page.getByRole('button',{name:'Включить звук заставки'}).focus();await page.keyboard.press('Enter');
    assert.equal(await page.locator('video').evaluate(v=>v.muted),false);
    await page.keyboard.press('Escape');
    assert.deepEqual(await events(),['cinematicMedia','cinematicDone']);
    assert.equal(await page.locator('video').getAttribute('src'),null);
    // Native hosts actually feed an opaque about:blank document (WK loadHTMLString /
    // WebView2 NavigateToString), not a localhost server. Exercise this precise entry too.
    const native=await browser.newPage({reducedMotion:'no-preference',colorScheme:'dark'});
    await native.evaluate(name=>{
      window.actions=[];const postMessage=m=>actions.push(m.action);
      if(name==='webkit')Object.defineProperty(window,'webkit',{configurable:true,value:{messageHandlers:{diecloud:{postMessage}}}});
      else {window.chrome||={};window.chrome.webview={postMessage};}
    },name);
    await native.setContent(html);
    assert.equal(native.url(),'about:blank');
    await native.evaluate(()=>{DieCloud.render({view:'cinematic',settings:{appearance:'dark'},vpn:{}});});
    await native.evaluate(data=>DieCloud.playCinematic(data),clip);
    if(canPlay){
      await native.waitForFunction(()=>document.querySelector('video').currentTime>.08,undefined,{timeout:2800});
      await native.locator('#cinematic-skip').click();
    }else{
      await native.waitForFunction(()=>actions.includes('cinematicDone'),undefined,{timeout:7800});
    }
    assert.deepEqual(await native.evaluate(()=>actions),['ready','cinematicMedia','cinematicDone']);
    assert.ok(await native.locator('video').evaluate(v=>v.paused&&!v.hasAttribute('src')));
    await native.close();
    assert.deepEqual(requests,[url,url]);assert.deepEqual(errors,[]);
  });
}
