'use strict';
// Same offline player fixture, CSS, device scale and state in both engines.
// Neither screenshot represents an installed Windows application.
const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path');
const {chromium,webkit}=require('playwright');
const fixture=fs.readFileSync(path.join(__dirname,'dc51-pages.html'),'utf8');
const engine=fs.readFileSync(path.join(__dirname,'../resources/theme-engine.js'),'utf8')
  .replace('__SETTINGS__',JSON.stringify({appearance:'dark',modernDesign:true,theme:true,
    accent:'mono',roundedCards:true,artworkHover:true,focus:true,volume:.8}));
const url='https://soundcloud.com/__diecloud_player_parity__';
const captures=process.env.DC52_PLAYER_PARITY_SHOTS;
test('player parity: two engines at the same native-fixture dimensions', {timeout:90000},async t=>{
  const geometry={};
  for(const [name,type] of [['chromium',chromium],['webkit',webkit]]) {
    await t.test(name,async t=>{
      const browser=await type.launch({executablePath:name==='chromium'?process.env.CHROMIUM_EXECUTABLE||undefined:undefined});
      t.after(()=>browser.close());
      const c=await browser.newContext({viewport:{width:1120,height:668},deviceScaleFactor:2,
        colorScheme:'dark',reducedMotion:'reduce'});
      const requests=[];
      await c.route('**/*',r=>{
        requests.push(r.request().url());
        return r.request().url()===url?r.fulfill({contentType:'text/html',body:fixture}):r.abort();
      });
      await c.addInitScript({content:engine});
      const p=await c.newPage(),errors=[];
      p.on('pageerror',err=>errors.push(String(err)));
      await p.goto(url);
      await p.waitForFunction(()=>window.__diecloude?.openCommands);
      await p.evaluate(()=>document.fonts.ready);
      assert.equal(await p.evaluate(()=>window.__diecloude.openCommands()),true);
      const desk=p.getByRole('dialog',{name:'Команды плеера'});
      assert.ok(await desk.isVisible());
      assert.match(await desk.locator('.dc-desk-trackname').innerText(),/Сторона тишины/);
      const box=await desk.boundingBox();
      assert.ok(box.x>=0&&box.y>=0&&box.x+box.width<=1120&&box.y+box.height<=668);
      const dock=await p.locator('[data-dc-playerbar]').boundingBox();
      assert.ok(Math.abs(dock.y+dock.height-668)<1);
      const actions=await desk.locator('[data-dc-action]').evaluateAll(nodes=>nodes.map(n=>n.dataset.dcAction));
      geometry[name]={box,dock,actions};
      if(captures){
        fs.mkdirSync(captures,{recursive:true});
        await p.screenshot({path:path.join(captures,name+'-player-1120x668.png')});
      }
      await desk.getByRole('searchbox').press('Escape');
      assert.equal(await desk.isVisible(),false);
      assert.deepEqual(errors,[]);
      assert.deepEqual([...new Set(requests)],[url]);
    });
  }
  await t.test('both engines expose identical actions and matching geometry',()=>{
    assert.deepEqual(geometry.chromium.actions,geometry.webkit.actions);
    for(const element of ['box','dock']) for(const prop of ['x','y','width','height'])
      assert.ok(Math.abs(geometry.chromium[element][prop]-geometry.webkit[element][prop])<=8,
        element+'.'+prop+' geometry '+JSON.stringify(geometry));
  });
});
