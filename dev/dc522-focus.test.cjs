'use strict';
// Real browser engines, locally intercepted synthetic SoundCloud-like routes.
// No account, external requests or media. Existing dc51-pages.html continues
// to check the legacy route/transport fixture as an additional regression.
const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path');
const {chromium,webkit}=require('playwright');
const source=fs.readFileSync(path.join(__dirname,'../resources/theme-engine.js'),'utf8');
const URL='https://soundcloud.com/__diecloud_focus_fixture__';
const fixture=`<!doctype html><meta charset="utf-8"><style>
* { box-sizing:border-box } [hidden] { display:none!important } body{margin:0;font:15px Arial;color:#27272c;background:#f7f8fa}
header.header{height:56px;display:flex;align-items:center;gap:12px;padding:0 20px;background:#dfe3e9}
#content{width:100%;max-width:1220px;margin:0 auto;padding:24px}
section.route{min-height:320px} h2,h3{margin:0 0 8px} article{padding:10px;background:#e4e6ed;margin-bottom:8px;min-height:56px}
aside,nav.search__sidebar{padding:12px;background:#e1e4eb;min-height:100px}
.legacy{position:relative;min-height:230px}.legacy>.l-main{width:calc(100% - 260px);margin-right:260px;padding-right:24px}
.legacy>.l-sidebar-right{width:240px;position:absolute;right:0;top:0}
.stream__layout{display:flex;gap:20px}.stream__main{flex:0 0 64%;max-width:64%;padding-right:24px}.stream__right{flex:1}
.listenDetails{display:grid;grid-template-columns:minmax(0,1fr) 255px;gap:18px}
.listenDetails__main{width:100%;min-width:0}
.search__layout{display:grid;grid-template-columns:170px minmax(0,1fr) 200px;gap:14px}
.search__results{grid-column:2;min-width:0}.search__sidebar{grid-column:1}
.multiRail{display:grid;grid-template-columns:minmax(0,1fr) 150px 180px;gap:12px}
.commentsList__wrapper,.listenDetails__comments,.commentForm{padding:12px;background:#d3d9e3;margin:10px 0}
.playControls{position:fixed;bottom:0;left:0;right:0;display:flex;align-items:center;gap:14px;background:#dde2ea;height:60px;padding:10px}
button,input,textarea{font:inherit} button{min-height:30px}
.dialog{background:#e2e5ec;padding:8px}
</style><header class="header" role="banner"><nav class="header__navMenu" aria-label="Навигация"><a href="#stream">Home</a> <a href="#search">Search</a></nav>
<input class="headerSearch__input" type="search" aria-label="Поиск"><button data-testid="sign-in" data-event="header-signin">Sign in</button></header>
<main id="content" class="l-content">
<section class="route" id="legacy-route">
  <h2>Legacy track layout</h2>
  <div class="l-fluid-fixed legacy" id="legacy-layout">
    <article class="l-main" id="legacy-main"><h3>Track</h3><button data-event="main-play">Play track</button>
      <p class="commentsList" id="legacy-comments">Comment thread</p>
      <button class="commentsList__button" id="comment-affordance" data-event="comments">Comment control</button>
      <article class="sidebarModule" id="main-module">Main library module</article>
      <button class="premiumNudge" id="promo-action" data-event="promo">Premium information</button>
    </article>
    <aside class="l-sidebar-right" id="legacy-rail">Related tracks</aside>
  </div>
</section>
<section class="route" id="stream-route" hidden>
  <h2>Stream / feed</h2>
  <div class="stream__layout" id="stream-layout">
    <section class="stream__main" id="stream-main"><article><h3>Feed item</h3><button data-event="feed-play">Play item</button></article></section>
    <aside class="stream__right" id="stream-rail"><p>Suggested artists</p></aside>
  </div>
</section>
<section class="route" id="detail-route" hidden>
  <h2>Track detail</h2>
  <div class="listenDetails" id="detail-layout">
    <section class="listenDetails__main" id="detail-main">
      <article><h3>Single track</h3><button data-event="detail-play">Play detail</button><input id="track-input" placeholder="Track controls"></article>
      <section class="listenDetails__comments" id="detail-comments"><h3>Comments</h3><div class="commentsList__wrapper">Thread</div></section>
      <form class="commentForm" id="composer"><textarea aria-label="Comment"></textarea></form>
      <section class="commentary" id="artist-bio">Artist's commentary (not a comment list)</section>
    </section>
    <aside class="listenDetails__sidebar" id="detail-rail">Related tracks and listeners</aside>
  </div>
</section>
<section class="route" id="search-route" hidden>
  <h2>Search</h2>
  <div class="search__layout" id="search-layout">
    <nav class="search__sidebar" id="search-filters" aria-label="Фильтры"><button data-event="filter">Tracks</button></nav>
    <section class="search__results" id="search-main"><article><h3>Native results</h3><button data-event="search-play">Play match</button></article></section>
    <aside class="search__right" id="search-rail">Recommended accounts</aside>
  </div>
</section>
<section class="route" id="protected-route" hidden>
  <div class="stream__layout" id="protected-layout">
    <section class="stream__main" id="protected-main"><article>Feed result</article></section>
    <aside class="stream__right" id="protected-rail"><button data-event="protected-login" data-testid="sign-in">Sign in</button></aside>
  </div>
  <div class="multiRail l-fluid-fixed" id="multi-layout">
    <section class="l-main" id="multi-main"><article>Track</article></section>
    <aside class="l-sidebar-right" id="multi-hidden">Related tracks</aside>
    <aside class="l-sidebar-right" id="multi-protected" role="navigation"><button data-event="nav">Browse</button></aside>
  </div>
  <div role="dialog" class="dialog" aria-modal="true"><div class="commentsList" id="dialog-content">Dialog content must survive</div></div>
</section>
</main>
<footer class="playControls" data-testid="play-controls"><button class="skipControl__previous" data-event="prev">Prev</button>
<button class="playControls__play" data-event="play">Play</button><button class="skipControl__next" data-event="next">Next</button>
<span class="playbackSoundBadge__titleLink">Synthetic track</span></footer>
<script>
window.fixtureEvents=[];
window.showRoute=id=>{for(const r of document.querySelectorAll('.route'))r.hidden=r.id!==id+'-route';};
document.addEventListener('click',e=>{const b=e.target.closest('[data-event]');if(b)fixtureEvents.push(b.dataset.event);});
</script>`;
const settings={modernDesign:false,theme:false,focus:false,adBlock:false,appearance:'dark',volume:.7};
const script=extra=>source.replace('__SETTINGS__',JSON.stringify({...settings,...extra}));

for(const [name,engine] of [['chromium',chromium],['webkit',webkit]]) {
  test('5.2.2 live-like Focus layout in '+name,{timeout:60000},async t=>{
    const browser=await engine.launch({executablePath:name==='chromium'?process.env.CHROMIUM_EXECUTABLE||undefined:undefined});
    t.after(()=>browser.close());
    const ctx=await browser.newContext({viewport:{width:1160,height:760},colorScheme:'dark'});
    await ctx.route('**/*',r=>r.request().url()===URL?r.fulfill({contentType:'text/html',body:fixture}):r.abort());
    await ctx.addInitScript({content:script()});
    const p=await ctx.newPage(),errors=[];
    p.on('pageerror',err=>errors.push(String(err)));
    await p.goto(URL);
    await p.waitForFunction(()=>window.__diecloude?.setAll);
    const el=id=>p.locator('#'+id);
    const show=id=>p.evaluate(id=>showRoute(id),id);
    const set=pref=>p.evaluate(pref=>window.__diecloude.setAll(pref),pref);
    const state=route=>p.evaluate(route=>{
      let layout=document.getElementById(route+'-layout'),main=document.getElementById(route+'-main');
      let rail=document.getElementById(route+'-rail'),l=layout.getBoundingClientRect(),m=main.getBoundingClientRect();
      let left=document.getElementById('search-filters')?.getBoundingClientRect();
      return {container:l.width,main:m.width,mainX:m.x,mainRight:m.right,containerRight:l.right,
        padding:parseFloat(getComputedStyle(main).paddingInlineEnd),rail:getComputedStyle(rail).display,
        left:route==='search'?{width:left.width,right:left.right}:null};
    },route);
    const within=(a,b)=>Math.abs(a-b)<2;
    const screenshot=async suffix=>{
      if(!process.env.DC522_FOCUS_SHOTS)return;
      fs.mkdirSync(process.env.DC522_FOCUS_SHOTS,{recursive:true});
      await p.screenshot({path:path.join(process.env.DC522_FOCUS_SHOTS,name+'-'+suffix+'.png')});
    };
    for(const modernDesign of [false,true]) {
      await t.test('legacy/flex/grid/search reclaim real width (modern '+modernDesign+')',async()=>{
        await set({modernDesign,focus:false});
        for(const route of ['legacy','stream','detail','search']){
          await show(route);
          const base=await state(route);
          assert.notEqual(base.rail,'none',route+' initially visible');
          await screenshot(route+'-before-'+modernDesign);
          await set({focus:true});
          let after=await state(route);
          assert.equal(after.rail,'none',route+' hidden');
          assert.ok(after.main>base.main+100,route+' should reclaim actual width: '+JSON.stringify({base,after}));
          assert.ok(within(after.mainRight,after.containerRight),route+' right edge '+JSON.stringify(after));
          if(route==='search'){
            assert.equal(await el('search-filters').isVisible(),true);
            assert.ok(within(after.left.width,base.left.width),'left filters keep size');
            assert.ok(after.mainX>=after.left.right,'results do not overlap filters');
            await p.locator('[data-event=filter]').click();
          } else assert.ok(within(after.main,after.container),route+' width '+JSON.stringify(after));
          assert.equal(after.padding,0);
          await screenshot(route+'-focus-'+modernDesign);
          await set({focus:false});
          const restored=await state(route);
          assert.ok(within(restored.main,base.main)&&within(restored.mainRight,base.mainRight),route+' fully restored');
          assert.equal(restored.rail,base.rail);
          assert.equal(restored.padding,base.padding);
        }
      });
    }
    await t.test('comments removed, primary actions/typing/media stay available and focus is independent of ad blocking',async()=>{
      await set({focus:true,modernDesign:false,adBlock:false});
      await show('legacy');
      assert.equal(await el('legacy-comments').isVisible(),false);
      for(const id of ['comment-affordance','main-module','promo-action'])assert.ok(await el(id).isVisible(),id);
      await p.locator('[data-event=main-play]').click();
      await p.locator('[data-event=header-signin]').click();
      await p.locator('[data-event=play]').click();
      await show('detail');
      assert.equal(await el('detail-comments').isVisible(),false);
      assert.equal(await el('composer').isVisible(),false);
      assert.equal(await el('artist-bio').isVisible(),true);
      await el('track-input').fill('keep this');await el('track-input').focus();
      await set({focus:false});
      assert.ok(await el('detail-comments').isVisible());assert.ok(await el('composer').isVisible());
      await set({focus:true});
      assert.ok(await el('track-input').evaluate(node=>node===document.activeElement));
      assert.equal(await el('track-input').inputValue(),'keep this');
      assert.deepEqual(await p.evaluate(()=>fixtureEvents.slice(-3)),['main-play','header-signin','play']);
    });
    await t.test('login/navigation/multiple rails/dialogs are never collapsed',async()=>{
      await show('protected');await set({focus:false});
      const base=await state('protected');
      await set({focus:true});
      assert.ok(await el('protected-rail').isVisible(),'login rail protected');
      assert.ok(within((await state('protected')).main,base.main),'main geometry left intact');
      // A rail root can also acquire an actionable role or login identity.
      await p.evaluate(()=>{const rail=document.getElementById('protected-rail');rail.classList.add('login');rail.querySelector('button').removeAttribute('data-testid');});
      assert.ok(await el('protected-rail').isVisible());
      assert.ok(within((await state('protected')).main,base.main),'protected root preserves geometry');
      assert.equal(await el('multi-hidden').isVisible(),false);
      assert.ok(await el('multi-protected').isVisible());
      assert.ok(await el('dialog-content').isVisible());
      await p.locator('[data-event=protected-login]').click();
      await p.locator('[data-event=nav]').click();
    });
    await t.test('SPA class/role reuse and late mounting update immediately and leave no stale tags',async()=>{
      await show('stream');assert.equal(await el('stream-rail').isVisible(),false);
      let result=await p.evaluate(()=>{
        const rail=document.getElementById('stream-rail');
        rail.className='ordinaryContent';
        return getComputedStyle(rail).display;
      });
      assert.notEqual(result,'none','recycled node must be restored before observer timer');
      result=await p.evaluate(()=>{
        const rail=document.getElementById('stream-rail');rail.className='stream__right';
        return getComputedStyle(rail).display;
      });
      assert.equal(result,'none','retagged semantic rail hidden synchronously');
      result=await p.evaluate(()=>{
        const rail=document.getElementById('stream-rail');rail.setAttribute('role','navigation');
        return getComputedStyle(rail).display;
      });
      assert.notEqual(result,'none','navigation root protected after role mutation');
      result=await p.evaluate(()=>{
        const rail=document.getElementById('stream-rail');rail.removeAttribute('role');
        const signIn=document.createElement('button');signIn.dataset.testid='sign-in';signIn.textContent='Sign in';
        rail.append(signIn);return getComputedStyle(rail).display;
      });
      assert.notEqual(result,'none','late login protected immediately');
      result=await p.evaluate(()=>{
        const rail=document.getElementById('stream-rail');rail.querySelector('button').remove();
        return getComputedStyle(rail).display;
      });
      assert.equal(result,'none','login removal restores focus immediately');
      await p.evaluate(()=>{
        const old=document.getElementById('stream-rail'),fresh=old.cloneNode(true);old.replaceWith(fresh);
        const comments=document.createElement('div');comments.className='commentsList__container';comments.id='late-comments';comments.textContent='Late thread';
        document.getElementById('stream-main').append(comments);
      });
      assert.equal(await el('stream-rail').isVisible(),false);
      assert.equal(await el('late-comments').isVisible(),false);
      assert.equal(await p.locator('[data-dc-right-rail],[data-dc-comments]').count(),0,'no stale Focus marker attributes');
      await set({focus:false});assert.ok(await el('stream-rail').isVisible()&&await el('late-comments').isVisible());
    });
    await t.test('smaller window stays within viewport with navigation/transport and revived rails',async()=>{
      await set({focus:true,modernDesign:true});
      await p.setViewportSize({width:760,height:560});
      for(const route of ['legacy','stream','detail','search']){
        await show(route);
        const box=await state(route);
        assert.equal(box.rail,'none',route);
        assert.ok(box.mainRight<=box.containerRight+1,route+' main overflow');
        assert.ok(await p.locator('.playControls').isVisible());
        assert.ok(await p.locator('[data-event=header-signin]').isVisible());
      }
      assert.ok(await el('search-filters').isVisible());
      await show('stream');
      await p.evaluate(()=>window.__diecloude.destroy());
      assert.ok(await el('stream-rail').isVisible()&&await el('late-comments').isVisible());
    });
    await t.test('stored host setting at a fresh document is applied without needing a toggle',async()=>{
      const c=await browser.newContext({viewport:{width:1000,height:720}});
      await c.route('**/*',r=>r.request().url()===URL?r.fulfill({contentType:'text/html',body:fixture}):r.abort());
      await c.addInitScript({content:script({focus:true})});
      const fresh=await c.newPage();await fresh.goto(URL);
      await fresh.waitForFunction(()=>window.__diecloude?.settings.focus===true);
      assert.equal(await fresh.locator('#legacy-rail').isVisible(),false);
      assert.equal(await fresh.locator('#legacy-comments').isVisible(),false);
      assert.ok(await fresh.locator('.playControls').isVisible());await c.close();
    });
    assert.deepEqual(errors,[]);
  });
}
