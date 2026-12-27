'use strict';
// Exercise exactly the packed shell in both browser engines. No live SoundCloud.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {chromium,webkit} = require('playwright');
const fs = require('node:fs'), path = require('node:path'), crypto = require('node:crypto');
const html = fs.readFileSync(path.join(__dirname,'../resources/shell.html'),'utf8');
const URL = 'https://diecloud-qa.invalid/local-ui';
const baseSettings = {appearance:'dark',accent:'mono',theme:true,modernDesign:true,
  roundedCards:true,artworkHover:true,adBlock:true,discordRPC:false,equalizerEnabled:true,
  equalizerNormalization:false,equalizerBands:[0,0,0,0,0,0,0,0,0,0]};
const emptyVpn = {busy:false,connected:false,servers:[],selected:-1,hasKey:false};
const allBoxes = {};
const captures = process.env.DC52_SCREENSHOTS;

test('shared shell contract: identical local document in Chromium and WebKit', {timeout:140000},async t=>{
  const code=html.match(/<script>([\s\S]*?)<\/script>/)[1];
  assert.ok(html.includes("'sha256-"+crypto.createHash('sha256').update(code).digest('base64')+"'"));
  assert.ok(html.includes("connect-src 'none'") && html.includes("form-action 'none'"));
  for (const [name,engine] of [['chromium',chromium],['webkit',webkit]]) {
    await t.test(name,async t=>{
      const browser=await engine.launch({executablePath:name==='chromium'?process.env.CHROMIUM_EXECUTABLE||undefined:undefined});
      t.after(()=>browser.close());
      const c=await browser.newContext({colorScheme:'dark',reducedMotion:'reduce',viewport:{width:760,height:448}});
      const requests=[];
      await c.route('**/*',r=>{requests.push(r.request().url());return r.request().url()===URL?r.fulfill({contentType:'text/html',body:html}):r.abort();});
      await c.addInitScript(name=>{
        window.messages=[];
        const bridge={postMessage:m=>messages.push(m)};
        if(name==='webkit') Object.defineProperty(window,'webkit',{configurable:true,value:{messageHandlers:{diecloud:bridge}}});
        else {window.chrome||={};window.chrome.webview=bridge;}
      },name);
      const p=await c.newPage(),errors=[];
      p.on('pageerror',e=>errors.push(String(e)));
      await p.goto(URL);
      assert.deepEqual(await p.evaluate(()=>messages),[{action:'ready'}]);
      const render=(view,patch={})=>p.evaluate(state=>DieCloud.render(state),
        {view,version:'5.2.0',settings:baseSettings,vpn:emptyVpn,...patch});
      const latest=()=>p.evaluate(()=>messages.at(-1));
      const openTab=tab=>p.getByRole('tab',{name:tab,exact:true}).click();
      const shot=async label=>{if(captures){fs.mkdirSync(captures,{recursive:true});await p.screenshot({path:path.join(captures,name+'-'+label+'.png')});}};
      const box=async(s,id)=>{allBoxes[name]??={};allBoxes[name][id]=await p.locator(s).first().boundingBox();};
      await t.test('both themes, minimum and large windows, no lost controls, local Cyrillic typography',async()=>{
        for (const [width,height,appearance] of [[760,448,'light'],[1100,680,'dark']]) {
          await p.setViewportSize({width,height});await render('welcome',{settings:{...baseSettings,appearance}});
          const loaded=await p.evaluate(async()=>{const f=await document.fonts.load('600 16px "DieCloud Onest"','Звук');
            return f.some(face=>face.status==='loaded') && document.fonts.check('16px "DieCloud Onest"','Звук');});
          assert.ok(loaded);
          await p.evaluate(()=>DieCloud.focus());
          assert.equal(await p.locator(':focus').getAttribute('data-action'),'welcomeDone');
          await box('.intro .primary','welcome-'+width);await shot('welcome-'+width);
          await p.getByRole('button',{name:'Начать слушать'}).click();assert.deepEqual(await latest(),{action:'welcomeDone'});
          await render('error',{error:'Локальный тест: соединение недоступно.',canBypass:false});
          assert.equal(await p.locator('[data-action=bypass]').isVisible(),false);
          await p.getByRole('button',{name:'Повторить'}).click();assert.deepEqual(await latest(),{action:'retry'});
          await render('error',{canBypass:true});await p.getByRole('button',{name:'Продолжить без VPN'}).click();
          assert.deepEqual(await latest(),{action:'bypass'});
        }
        for(const [width,height,appearance] of [[312,448,'light'],[420,768,'dark']]){
          await p.setViewportSize({width,height});await render('settings',{settings:{...baseSettings,appearance}});
          for(const [label,id] of [['Вид','appearance'],['Звук','sound'],['Сервисы','services'],['VPN','vpn']]){
            await openTab(label);
            assert.equal(await p.getByRole('tab',{name:label,exact:true}).getAttribute('aria-selected'),'true');
            assert.equal(await p.locator('#'+id).isVisible(),true);
            const dims=await p.evaluate(()=>[document.documentElement.scrollWidth,
              document.querySelector('#body').scrollWidth,document.querySelector('#body').clientWidth,innerWidth]);
            assert.ok(dims[0]<=dims[3]+1 && dims[1]<=dims[2]+1, 'overflow: '+label+' '+dims);
            await box('.head',id+'-heading-'+width);await box('#'+id,id+'-body-'+width);await shot(id+'-'+width);
          }
        }
        await p.setViewportSize({width:528,height:52});await render('toolbar',{canBack:false,canForward:true,loading:true});
        assert.ok(await p.getByRole('button',{name:'Назад',exact:true}).isDisabled());
        assert.equal(await p.locator('[data-action=commands]').count(),0);
        for (const [action,label] of [['forward','Вперёд'],['settings','Настройки'],['vpn','VPN']]) {
          await p.getByRole('button',{name:label,exact:true}).click();assert.deepEqual(await latest(),{action});
        }
        await shot('toolbar-528');
      });
      await t.test('roving tabs, accessible switches, presets, gain and one-toggle Discord status',async()=>{
        await p.setViewportSize({width:390,height:600});await render('settings');
        await openTab('Вид');
        await p.getByRole('switch',{name:'Оформление DieCloud'}).click();
        assert.deepEqual(await latest(),{action:'set',key:'modernDesign',value:false});
        await p.getByRole('button',{name:'Светлая',exact:true}).click();
        assert.deepEqual(await latest(),{action:'set',key:'appearance',value:'light'});
        await p.getByRole('tab',{name:'Вид',exact:true}).focus();await p.keyboard.press('ArrowRight');
        assert.equal(await p.locator(':focus').getAttribute('id'),'tab-sound');
        await p.getByRole('button',{name:'Вокал',exact:true}).click();
        assert.deepEqual(await latest(),{action:'set',key:'equalizerBands',value:[-2,-1,0,2,4,4,3,1,0,-1]});
        const r=p.getByRole('slider',{name:'64 Гц',exact:true});await r.focus();await r.press('ArrowUp');
        await p.waitForFunction(()=>messages.at(-1)?.value?.[1]===0.5);
        assert.equal(await r.getAttribute('aria-valuetext'),'+0,5 дБ');
        await openTab('Сервисы');
        assert.equal(await p.locator('#discord, [name=discordClientID]').count(),0);
        const status=p.locator('#discord-connection'), toggle=p.getByRole('switch',{name:'Статус в Discord'});
        assert.match(await status.innerText(),/Выключено/);
        await toggle.click();assert.deepEqual(await latest(),{action:'set',key:'discordRPC',value:true});
        for (const [discordStatus,title] of [['connecting','Подключение'],['desktopMissing','Discord не запущен'],['connected','Подключено'],['error','Нет связи']]){
          await render('settings',{settings:{...baseSettings,discordRPC:true},discordStatus});
          assert.ok((await status.innerText()).includes(title));
          assert.equal(await toggle.getAttribute('aria-checked'),'true');
        }
        await toggle.click();assert.deepEqual(await latest(),{action:'set',key:'discordRPC',value:false});
        await render('settings',{settings:baseSettings,discordStatus:'connected'});
        assert.match(await status.innerText(),/Выключено/); // stale IPC state must not override off
        await p.keyboard.press('Escape');assert.deepEqual(await latest(),{action:'close'});
      });
      await t.test('search and keyboard selection in 480 synthetic server names preserve native indices and input privacy',async()=>{
        const servers=Array.from({length:480},(_,i)=>({name:'Пример '+i,scheme:'vless',ping:null}));
        await render('vpn',{vpn:{...emptyVpn,servers,selected:123}});
        await p.waitForSelector('#server-pages:visible');
        assert.equal(await p.locator('.server').count(),32);
        assert.match(await p.locator('#server-choice').innerText(),/123/);
        await p.locator('#server-query').fill('Пример 471');
        assert.equal(await p.locator('.server').count(),1);await p.locator('.server').click();
        await p.locator('#connect').click();assert.deepEqual(await latest(),{action:'vpnConnect',index:471});
        await p.locator('#server-query').fill('нет совпадений');assert.ok(await p.locator('#no-matches').isVisible());
        await p.locator('#server-query').fill('');await p.locator('#server-next').click();
        assert.match(await p.locator('#server-count').innerText(),/33–64/);
        await p.locator('#key').fill('TEMPORARY-LOCAL-FIXTURE');
        await openTab('Сервисы');assert.equal(await p.locator('#key').inputValue(),'');
        await openTab('VPN');await p.locator('#key').fill('LOCAL-TEST');
        await p.locator('[data-action=vpnImport]').click();
        assert.deepEqual(await latest(),{action:'vpnImport',value:'LOCAL-TEST'});assert.equal(await p.locator('#key').inputValue(),'');
        await render('vpn',{vpn:{...emptyVpn,servers,connected:true,selected:123}});await p.locator('#connect').click();
        assert.deepEqual(await latest(),{action:'vpnDisconnect'});
      });
      assert.deepEqual(errors,[]);assert.deepEqual(requests,[URL]);
    });
  }
  await t.test('cross-engine shell geometry',()=>{
    for(const [id,a] of Object.entries(allBoxes.chromium||{})){
      const b=allBoxes.webkit[id];assert.ok(a && b,id);
      for(const field of ['x','y','width','height']){
        // Text rasterization, font metrics and overlay scrollbars are OS/engine dependent;
        // frame anchors and responsive width must still agree.
        const tolerance=field==='height'&&id.includes('-body-')?12:5;
        assert.ok(Math.abs(a[field]-b[field])<=tolerance,`${id}.${field}: ${a[field]} vs ${b[field]}`);
      }
    }
  });
});
