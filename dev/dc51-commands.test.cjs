// Offline test suite. CHROMIUM_EXECUTABLE and DC51_SCREENSHOTS are optional.
'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), path = require('node:path');
const {chromium} = require('playwright');
const fixture = fs.readFileSync(path.join(__dirname,'dc51-pages.html'),'utf8')
  .replace('skipControl" data-event="prev"', 'skipControl skipControl__previous" data-event="prev"')
  .replace('skipControl" data-event="next"', 'skipControl skipControl__next" data-event="next"')
  .replace('<button aria-label="Нравится"', '<button class="playbackSoundBadge__like" aria-label="Нравится"');
const script = fs.readFileSync(path.join(__dirname,'../resources/theme-engine.js'),'utf8')
  .replace('__SETTINGS__',JSON.stringify({modernDesign:true,theme:true,appearance:'dark',volume:0.7,roundedCards:true,artworkHover:true}));
const shots = process.env.DC51_SCREENSHOTS;

function audioSample() {
  const b=Buffer.alloc(2044);
  b.write('RIFF',0);b.writeUInt32LE(b.length-8,4);b.write('WAVEfmt ',8);
  b.writeUInt32LE(16,16);b.writeUInt16LE(1,20);b.writeUInt16LE(1,22);b.writeUInt32LE(8000,24);
  b.writeUInt32LE(16000,28);b.writeUInt16LE(2,32);b.writeUInt16LE(16,34);
  b.write('data',36);b.writeUInt32LE(b.length-44,40);
  return 'data:audio/wav;base64,'+b.toString('base64');
}

test('DieCloud player commands in a real local browser', {timeout:60000}, async t=>{
  const browser=await chromium.launch({executablePath:process.env.CHROMIUM_EXECUTABLE||undefined,
    args:['--no-sandbox','--disable-dev-shm-usage','--disable-gpu']});
  t.after(()=>browser.close());
  const context=await browser.newContext({viewport:{width:1000,height:720}});
  await context.route('**/*',r=>new URL(r.request().url()).pathname==='/__dc_commands_fixture__'
    ? r.fulfill({contentType:'text/html',body:fixture}) : r.abort());
  await context.addInitScript({content:'window.fixtureBridge=[];window.webkit={messageHandlers:{diecloudeBridge:{postMessage:m=>fixtureBridge.push(m)}}};\n'+script});
  const page=await context.newPage(), errors=[];
  page.on('pageerror',error=>errors.push(error.message));
  const gotoFixture=()=>page.goto('https://soundcloud.com/__dc_commands_fixture__');
  await gotoFixture();
  const dialog=page.getByRole('dialog',{name:'Команды плеера'});
  const input=dialog.getByRole('searchbox',{name:'Фильтр команд'});
  const results=dialog.getByRole('list',{name:'Доступные команды'});
  const rows=results.getByRole('button');
  const lookup=async label=>{await input.fill(label);return rows.count();};
  const key=key=>page.keyboard.press(key);
  const evaluate=(fn,arg)=>page.evaluate(fn,arg);
  const open=()=>evaluate(()=>window.__diecloude.openCommands());
  const dismiss=()=>evaluate(()=>window.__diecloude.closeCommands());
  const actualActive=()=>evaluate(()=>document.activeElement.id || document.activeElement.dataset.dcAction || document.activeElement.className);
  const loadSample=async()=>{
    await evaluate(src=>{const audio=new Audio(src);audio.id='test-command-audio';document.body.append(audio);},audioSample());
    await page.waitForFunction(()=>document.querySelector('#test-command-audio')?.readyState>=1);
  };
  const snap=async id=>{if(shots){fs.mkdirSync(shots,{recursive:true});await page.screenshot({path:path.join(shots,id+'.png')});}};

  await t.test('Ctrl/Command shortcut, searchable buttons, focus and no Escape leak',async()=>{
    const original=page.getByRole('searchbox',{name:'Поиск',exact:true});await original.fill('Моя музыка');
    await key('Control+Shift+P'); assert.equal(await dialog.isVisible(),true);
    assert.equal(await actualActive(),'dc-cmd-filter');
    assert.equal(await rows.count(),5);
    await key('Meta+Shift+P'); assert.equal(await dialog.count(),1); assert.equal(await actualActive(),'dc-cmd-filter');
    await input.pressSequentially('next');
    assert.equal(await rows.count(),1);assert.match(await rows.first().innerText(),/Следующий/);
    await key('ArrowDown');assert.equal(await actualActive(),'next');
    await key('Tab');assert.equal(await actualActive(),'dc-cmd-close');
    await key('Tab');assert.equal(await actualActive(),'dc-cmd-filter');
    await key('Shift+Tab');assert.equal(await actualActive(),'dc-cmd-close');
    await key('Escape');assert.equal(await dialog.isVisible(),false);
    assert.equal(await actualActive(),'headerSearch__input');
    assert.equal(await original.inputValue(),'Моя музыка');
    assert.equal(await evaluate(()=>fixtureBridge.some(m=>m.type==='escape')),false);
  });
  await t.test('keyboard and pointer invoke precisely the live native player buttons',async()=>{
    for(const [term,id] of [['вперёд','next'],['назад','prev'],['play','play'],['лайк','like'],['выключить','mute']]){
      assert.equal(await open(),true);assert.equal(await lookup(term),1);
      if(id==='like') await rows.first().click(); else await key('Enter');
      assert.equal(await dialog.isVisible(),false,id);
      assert.equal(await evaluate(()=>fixtureEvents.at(-1)),id);
    }
    assert.deepEqual(await evaluate(()=>fixtureEvents),['next','prev','play','like','mute']);
    assert.equal(await dismiss(),false);
  });
  await t.test('volume changes a loaded local audio element, not a placeholder or network',async()=>{
    await open();assert.equal(await lookup('громче'),0);assert.match(await dialog.getByRole('status').innerText(),/Нет подходящих/);
    await dismiss();
    await loadSample();
    await open();assert.equal(await lookup('громче'),1);await key('Enter');
    const actualVolume=()=>evaluate(()=>document.querySelector('#test-command-audio').volume);
    assert.ok(Math.abs(await actualVolume()-0.8)<0.00001);
    await open();assert.equal(await lookup('тише'),1);await key('Enter');
    assert.ok(Math.abs(await actualVolume()-0.7)<0.00001);
  });
  await t.test('vanished or disabled controls cannot trigger unrelated actions',async()=>{
    await open();assert.equal(await lookup('next'),1);
    await evaluate(()=>{document.querySelector('.skipControl__next').disabled=true;});
    await key('Enter');assert.equal(await dialog.isVisible(),true);
    assert.match(await dialog.getByRole('status').innerText(),/Команда больше недоступна/);
    assert.equal(await evaluate(()=>fixtureEvents.at(-1)),'mute');
    await dismiss();
    await evaluate(()=>document.querySelector('.playControls').remove());
    assert.equal(await open(),true);
    assert.equal(await rows.count(),0);
    assert.match(await dialog.getByRole('status').innerText(),/Плеер пока недоступен/);
    await key('Enter');
    assert.equal(await evaluate(()=>fixtureEvents.includes('hero-play')),false);
    await dismiss();
    await evaluate(()=>{const d=document.createElement('dialog');d.id='site-modal';document.body.append(d);d.showModal()});
    assert.equal(await open(),false);
  });
  await t.test('narrow layout, reduced transparency, high contrast, destroy',async()=>{
    await gotoFixture();
    await loadSample();
    await page.setViewportSize({width:320,height:630});
    await open();
    await page.mouse.move(5,5);
    const box=await dialog.boundingBox();
    assert.ok(box.x>=0&&box.x+box.width<=320&&box.y+box.height<=630);
    await snap('commands-dark-320');
    const cdp=await context.newCDPSession(page);
    for(const [name,value] of [['prefers-reduced-transparency','reduce'],['prefers-contrast','more'],['forced-colors','active']]){
      await cdp.send('Emulation.setEmulatedMedia',{features:[{name,value}]});
      const style=await dialog.evaluate(d=>{const c=getComputedStyle(d);return {bg:c.backgroundColor,blur:c.backdropFilter};});
      assert.equal(style.blur,'none',name);assert.match(style.bg,/^rgb[(]/,name);
      await key('ArrowDown');assert.equal(await evaluate(()=>getComputedStyle(document.activeElement).outlineStyle),'solid');
    }
    await cdp.send('Emulation.setEmulatedMedia',{features:[]});await cdp.detach();
    await page.setViewportSize({width:1000,height:720});
    await input.focus();
    await snap('commands-dark-1000');
    await evaluate(()=>window.__diecloude.destroy());
    assert.equal(await evaluate(()=>document.getElementById('dc-player-commands')),null);
    assert.equal(await open(),false);
    await key('Control+Shift+P');assert.equal(await dialog.count(),0);
  });
  assert.deepEqual(errors,[]);
});
