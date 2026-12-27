// node --test dev/dc51-layout.test.cjs (Playwright + its Chromium required).
// Optional: CHROMIUM_EXECUTABLE=/path/to/chromium DC51_SCREENSHOTS=/tmp/diecloud-shots
// All requests are intercepted locally. No SoundCloud account, credentials or network.
'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), path = require('node:path');
const { chromium } = require('playwright');
const fixture = fs.readFileSync(path.join(__dirname,'dc51-pages.html'),'utf8');
const js = fs.readFileSync(path.join(__dirname,'../resources/theme-engine.js'),'utf8');
const settings = {modernDesign:true,theme:true,roundedCards:true,artworkHover:true,focus:false,adBlock:false,
  equalizerEnabled:false,equalizerNormalization:false,appearance:'system',accent:'mono',volume:0.7};
const product = js.replace('__SETTINGS__',JSON.stringify(settings));
const fixtureURL='https://soundcloud.com/__local_fixture__';
const shots=process.env.DC51_SCREENSHOTS;

test('5.2 shared player theme • intercepted local layout/controls', {timeout:100000}, async t=>{
  const browser = await chromium.launch({
    headless:true,executablePath:process.env.CHROMIUM_EXECUTABLE || undefined,
    args:['--no-sandbox','--disable-dev-shm-usage','--disable-gpu']
  });
  t.after(()=>browser.close());
  const context=await browser.newContext({colorScheme:'dark',viewport:{width:1000,height:720}});
  await context.route('**/*', route=>{
    const url=new URL(route.request().url());
    if(url.pathname==='/__local_fixture__')return route.fulfill({contentType:'text/html',body:fixture});
    return route.abort();
  });
  await context.addInitScript({content:product});
  const page=await context.newPage(), errors=[];
  page.on('pageerror',e=>errors.push(String(e)));
  await page.goto(fixtureURL);
  const evalP=(fn,arg)=>page.evaluate(fn,arg);
  const theme=async patch=>evalP(v=>window.__diecloude.setAll(v),patch);
  const click=async id=>page.locator('[data-event="'+id+'"]').click();
  const route=async id=>{await evalP(id=>location.hash=id,id);await page.locator('#'+id).waitFor({state:'visible'});};
  const snap=async id=>{if(shots){fs.mkdirSync(shots,{recursive:true});await page.screenshot({path:path.join(shots,id+'.png')});}};
  const layout=()=>evalP(()=>{
    const rc=s=>{const r=document.querySelector(s).getBoundingClientRect();return {x:r.x,y:r.y,right:r.right,bottom:r.bottom,height:r.height,width:r.width};};
    const hero=document.querySelector('section:not([hidden]) :is(.fullListenHero,.profileHeader)');
    const bar=document.querySelector('[data-dc-playerbar]');
    return {vw:innerWidth,body:document.documentElement.scrollWidth,bar:rc('[data-dc-playerbar]'),
      tagCount:document.querySelectorAll('[data-dc-playerbar]').length,
      header:rc('[data-dc-header]'),heroTop:hero?.getBoundingClientRect().y,
      bottom:parseFloat(getComputedStyle(document.body).paddingBottom),
      dockColor:getComputedStyle(bar).backgroundColor,footerPos:getComputedStyle(document.querySelector('footer.legal')).position,
      actions:Array.from(bar.querySelectorAll('button,input,a[href]'),e=>{const r=e.getBoundingClientRect();
        const center=document.elementFromPoint(r.x+r.width/2,r.y+r.height/2);
        return {label:e.getAttribute('aria-label')||e.className,x:r.x,y:r.y,right:r.right,bottom:r.bottom,
          width:r.width,height:r.height,hit:center===e||e.contains(center)};})
    };
  });
  await t.test('one true player, no synthetic track gap, scheme follows settings/OS without reload', async()=>{
    const l=await layout();assert.equal(l.tagCount,1);assert.equal(l.footerPos,'static');assert.equal(l.header.bottom,l.heroTop);
    const scheme=()=>evalP(()=>getComputedStyle(document.documentElement).colorScheme);
    assert.equal(await scheme(),'dark');
    await page.emulateMedia({colorScheme:'light'});
    await page.waitForFunction(()=>document.documentElement.classList.contains('dc-light'));
    assert.equal(await scheme(),'light');
    const lightDock=(await layout()).dockColor;
    await theme({appearance:'dark'});assert.equal(await scheme(),'dark');assert.notEqual((await layout()).dockColor,lightDock);
    await theme({appearance:'light',theme:false});assert.equal(await scheme(),'light');
    assert.equal(await evalP(()=>document.documentElement.classList.contains('dc-theme')),false);
    await theme({appearance:'not-a-theme',theme:true});assert.equal(await scheme(),'light');
    await page.emulateMedia({colorScheme:'dark'});
    await page.waitForFunction(()=>!document.documentElement.classList.contains('dc-light'));
    await theme({appearance:'system'});
  });
  await t.test('source artwork survives; track, artist and library routes/links and typing remain real',async()=>{
    await route('artist');
    const art=await evalP(()=>getComputedStyle(document.querySelector('.profileHeader')).backgroundImage);
    assert.ok(art.includes('linear-gradient'));assert.ok(art.includes('69, 102, 116'));
    assert.equal((await layout()).heroTop,(await layout()).header.bottom);
    await click('follow');assert.equal(await evalP(()=>fixtureEvents.at(-1)),'follow');
    await snap('artist-dark-1000');
    await route('collection');
    const input=page.getByRole('searchbox',{name:'Фильтр коллекции'});await input.fill('А');await input.press('Space');await input.press('Б').catch(()=>input.pressSequentially('Б'));
    assert.equal(await input.inputValue(),'А Б');
    await route('track');await snap('track-dark-1000');
    await page.locator('[data-event="like"]').focus();await page.keyboard.press('Space');
    assert.equal(await evalP(()=>fixtureEvents.at(-1)),'like');
    await page.locator('[data-event="shuffle"]').focus();await page.keyboard.press('Enter');
    assert.equal(await page.locator('[data-event="shuffle"]').getAttribute('aria-pressed'),'true');
  });
  await t.test('all native controls hittable, no sideways scroll, exactly one measured page inset', async()=>{
    for(const width of [1280,960,800,760,680,540,480,390,360,320]){
      await page.setViewportSize({width,height:650});
      await page.waitForFunction(()=>{const dock=document.querySelector('[data-dc-playerbar]');return dock&&Math.abs(parseFloat(getComputedStyle(document.body).paddingBottom)-dock.offsetHeight)<2;});
      const l=await layout();
      assert.ok(Math.abs(l.bottom-l.bar.height)<=1, 'inset at '+width);
      assert.ok(l.body<=width+1,'page overflow at '+width+': '+l.body);
      assert.equal(l.bar.x,0);assert.equal(l.bar.right,width);
      for(const c of l.actions){
        assert.ok(c.width>0&&c.height>0&&c.x>=-1&&c.right<=width+1&&c.y>=l.bar.y&&c.bottom<=l.bar.bottom+1,
          'out-of-bounds control at '+width+' '+JSON.stringify(c));
        assert.ok(c.hit,'blocked control at '+width+' '+JSON.stringify(c));
      }
    }
    assert.ok((await layout()).bar.height>65,'dock wraps instead of hiding at phone width');
    await theme({appearance:'light'});await route('artist');await snap('artist-light-320');
    await theme({appearance:'dark'});await snap('artist-dark-320');
    for(const name of ['prev','play','next','shuffle','repeat','mute','like','queue'])await click(name);
    assert.deepEqual(await evalP(()=>fixtureEvents.slice(-8)),['prev','play','next','shuffle','repeat','mute','like','queue']);
  });
  await t.test('focus mode, reduced animation and keyboard focus indicators',async()=>{
    await theme({focus:true});
    assert.equal(await page.locator('.l-sidebar-right').isVisible(),false);
    assert.equal(await page.locator('#help').isVisible(),true);
    assert.equal(await page.locator('.commentsList').isVisible(),false);
    await theme({focus:false});assert.equal(await page.locator('.l-sidebar-right').isVisible(),true);
    await page.emulateMedia({reducedMotion:'reduce'});
    assert.equal(await evalP(()=>getComputedStyle(document.querySelector('.trackItem')).transitionDuration),'0s');
    await page.keyboard.press('Tab');await page.locator('[data-event="next"]').focus();
    assert.equal(await evalP(()=>getComputedStyle(document.activeElement).outlineStyle),'solid');
  });
  await t.test('shared matte surfaces, preserved art and accessible contrast', async()=>{
    await page.setViewportSize({width:1000,height:720});
    await route('track');
    await theme({appearance:'dark'});
    await click('track-options');
    const session=await page.context().newCDPSession(page);
    const surfaces=()=>evalP(()=>Object.fromEntries(
      Object.entries({header:'[data-dc-header]',menu:'#track-options',title:'.soundTitle__title',dock:'[data-dc-playerbar]',
        art:'.fullListenHero',input:'.headerSearch__input'}).map(([key,selector])=>{
        const c=getComputedStyle(document.querySelector(selector));return [key,{blur:c.backdropFilter,color:c.backgroundColor,image:c.backgroundImage,fg:c.color}];
      })
    ));
    const setPrefs=features=>session.send('Emulation.setEmulatedMedia',{features:Object.entries(features).map(([name,value])=>({name,value}))});
    const glass=await surfaces();
    assert.match(await evalP(()=>getComputedStyle(document.querySelector('.trackItem__trackTitle')).fontFamily),/DieCloud Onest/);
    for(const key of ['header','menu','title']) {
      assert.equal(glass[key].blur,'none');assert.match(glass[key].color,/^rgb[(]/);assert.equal(glass[key].image,'none');
    }
    assert.equal(glass.art.blur,'none');assert.match(glass.art.image,/191, 170, 137/);
    assert.equal(glass.dock.blur,'none');assert.equal(glass.dock.image,'none');assert.match(glass.dock.color,/^rgb[(]/);
    await snap('matte-menu-dark-1000');
    await theme({appearance:'light'});
    const light=await surfaces();
    assert.notEqual(light.header.color,glass.header.color);assert.notEqual(light.menu.fg,glass.menu.fg);
    assert.equal(light.title.fg,glass.title.fg,'image-bound labels retain white text in either theme');
    await snap('matte-menu-light-1000');
    for(const [name,value] of [['prefers-reduced-transparency','reduce'],['prefers-contrast','more'],['forced-colors','active']]) {
      await setPrefs({[name]:value});
      assert.ok(await evalP(([k,v])=>matchMedia('('+k+': '+v+')').matches,[name,value]),name);
      const fallback=await surfaces();
      for(const key of ['header','menu','title','dock','input']) {
        assert.equal(fallback[key].blur,'none',name+' '+key);
        assert.equal(fallback[key].image,'none',name+' '+key);
        assert.match(fallback[key].color,/^rgb[(]/,name+' '+key);
      }
      if(name==='prefers-reduced-transparency') await snap('opaque-accessibility-light-1000');
    }
    await setPrefs({});
    await page.getByRole('menuitem',{name:'Поделиться'}).focus();
    await page.keyboard.press('Space');
    assert.equal(await evalP(()=>fixtureEvents.at(-1)),'share-track');
    assert.equal(await page.getByRole('menu',{name:'Действия для трека'}).isVisible(),false);
    await session.detach();
  });
  await t.test('replacement/removal in SPA preserves actions; ordinary footers never become docks',async()=>{
    await evalP(()=>{
      const old=document.querySelector('.playControls');const n=old.cloneNode(true);
      n.removeAttribute('data-dc-player');n.removeAttribute('data-dc-playerbar');
      n.querySelector('.playControls__inner').dataset.testid='play-controls';
      n.dataset.replacement='1';old.replaceWith(n);
    });
    await page.waitForSelector('[data-replacement][data-dc-playerbar]');
    assert.equal(await page.locator('[data-dc-playerbar]').count(),1);
    await click('next');assert.equal(await evalP(()=>fixtureEvents.at(-1)),'next');
    await evalP(()=>document.querySelector('.playControls').remove());
    await page.waitForFunction(()=>!document.documentElement.style.getPropertyValue('--dc-player-height'));
    assert.equal(await page.locator('footer[data-dc-playerbar], section.playControls__inner[data-dc-playerbar]').count(),0);
    assert.equal(await evalP(()=>getComputedStyle(document.body).paddingBottom),'0px');
    assert.equal(await page.locator('style#diecloude-theme-engine').count(),1);
    await evalP(()=>window.__diecloude.destroy());
    assert.equal(await page.locator('style#diecloude-theme-engine').count(),0);
    assert.equal(await evalP(()=>document.documentElement.classList.contains('dc-light')),false);
  });
  await t.test('off-origin sign-in page stays native; blank same-origin subframes stay untouched',async()=>{
    await page.goto('https://accounts.example/__local_fixture__');
    assert.equal(await evalP(()=>typeof window.__diecloude),'undefined');
    await page.goto(fixtureURL);
    await evalP(()=>{const f=document.createElement('iframe');f.src=location.href;document.body.append(f)});
    const frame=page.frames().find(f=>f!==page.mainFrame());
    await frame.waitForLoadState('domcontentloaded');
    assert.equal(await frame.evaluate(()=>typeof window.__diecloude),'undefined');
  });
  assert.deepEqual(errors,[]);
});
