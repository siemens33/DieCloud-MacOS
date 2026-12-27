(() => {
  'use strict';
  const $ = id => document.getElementById(id);
  const all = selector => [...document.querySelectorAll(selector)];
  const actionButton = name => document.querySelector('button[data-action="' + name + '"]');
  const svgNS = 'http://www.w3.org/2000/svg';
  function svgNode(tag, attrs) {
    const node = document.createElementNS(svgNS, tag);
    for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
    return node;
  }
  function el(tag, text) {
    const node = document.createElement(tag);
    if (text !== undefined) node.textContent = text;
    return node;
  }
  function icon(name) {
    const svg = svgNode('svg', { viewBox:'0 0 24 24', 'aria-hidden':true, class:'icon' });
    svg.append(svgNode('path', {d:paths[name]}));
    return svg;
  }
  const paths = {
    wave: 'M2 10v4m4-9v14m4-10v6m4-13v20m4-15v10m4-7v4',
    play:'M8 5v14l11-7z', back:'m15 5-7 7 7 7', forward:'m9 5 7 7-7 7', arrow:'M4 12h16m-6-6 6 6-6 6',
    home:'m3 10 9-7 9 7v9a2 2 0 0 1-2 2h-4v-7H9v7H5a2 2 0 0 1-2-2z',
    refresh:'M20 5v5h-5m5 0a8 8 0 1 0-.8 6',
    controls:'M2.5 9v6a4 4 0 0 0 4 4h11a4 4 0 0 0 4-4V9a4 4 0 0 0-4-4h-11a4 4 0 0 0-4 4Zm6 1-2 2 2 2m4 0h5',
    shield:'M12 2c2.6 2 5.2 3 8 3.6v6.2C20 16 16.7 20 12 22c-4.7-2-8-6-8-10.2V5.6C6.8 5 9.4 4 12 2ZM8.5 12l2.3 2.3L16 9',
    lock:'M6 10h12a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2Zm1 0V7a5 5 0 0 1 10 0v3m-5 4v3',
    settings:'M3 7h3m5 0h10M3 17h10m5 0h3M11 7a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0Zm7 10a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0Z',
    close:'M6 6l12 12M6 18 18 6', eq:'M3 10v4m4.5-9v14m4.5-12v10m4.5-14v18M21 9v6',
    focus:'M3 8V5a2 2 0 0 1 2-2h3m8 0h3a2 2 0 0 1 2 2v3M3 16v3a2 2 0 0 0 2 2h3m8 0h3a2 2 0 0 0 2-2v-3m-5-4a4 4 0 1 1-8 0 4 4 0 1 1 8 0Z',
    grid:'M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z',
    palette:'M21 12a9 9 0 1 0-9 9h1a2 2 0 0 0 1.8-3 2.5 2.5 0 0 1 2.2-3.7h1.5A2.5 2.5 0 0 0 21 12ZM7 12h.2M9 8h.2M14 7h.2m2.8 3h.2',
    system:'M4 4h16a2 2 0 0 1 2 2v10H2V6a2 2 0 0 1 2-2Zm8 12v4m-4 0h8',
    sun:'M17 12a5 5 0 1 1-10 0 5 5 0 1 1 10 0ZM12 2v2m0 16v2M2 12h2m16 0h2M5 5l1 1m12 12 1 1M5 19l1-1M18 6l1-1',
    moon:'M21 14A9 9 0 0 1 10 3a9 9 0 1 0 11 11Z', reset:'M4 5v5h5m-5 0a8 8 0 1 1 .8 6',
    offline:'M3 3l18 18M2 9a15 15 0 0 1 4-2.5m4-1a15 15 0 0 1 12 3.5M5 13a11 11 0 0 1 5-2.5m5 0a11 11 0 0 1 4 2.5M8.5 16.5a5 5 0 0 1 7 0M12 20h.1',
    globe:'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0ZM2 12h20m-10-10c-6 5-6 15 0 20 6-5 6-15 0-20Z',
  };
  for (const item of all('[data-icon]')) item.prepend(icon(item.dataset.icon));
  for (const button of all('button[title]')) button.setAttribute('aria-label', button.title);

  const state = {settings:{}, vpn:{}, view:null};
  let activeTab = 'appearance', toastTimer, selected = -1;
  const dark = matchMedia('(prefers-color-scheme: dark)');
  const tabs = all('[role=tab]');
  function send(action, payload = {}) {
    const host = window.webkit?.messageHandlers?.diecloud || window.chrome?.webview;
    if (host) host.postMessage({action, ...payload});
    else notify('Потеряно соединение с приложением.', 'error');
  }
  function notify(message, type) {
    const node = $('notice');
    node.textContent = message;
    node.classList.toggle('error', type === 'error');
    node.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { node.hidden = true; }, type === 'error' ? 6000 : 2800);
  }
  function set(key, value) { send('set', {key, value}); }
  const flags = [
    ['design','modernDesign','Оформление DieCloud','Единый стиль ленты, карточек и плеера'],
    ['design','theme','Акцент на кнопках','Заменяет оранжевый цвет SoundCloud'],
    ['design','roundedCards','Скруглять обложки'],
    ['design','artworkHover','Подсветка при наведении'],
    ['processing','equalizerEnabled','Эквалайзер','Обработка звука на доступных потоках'],
    ['processing','equalizerNormalization','Нормализация','Сглаживает перепады громкости'],
    ['listening','focus','Режим фокуса','Скрывает боковую панель и комментарии'],
    ['listening','adBlock','Режим без рекламы','Фильтрует рекламные запросы и промо'],
    ['presence','discordRPC','Статус в Discord','Включает Rich Presence автоматически'],
    ['auto','vpnAutoConnect','Подключаться при запуске']
  ];
  for (const [parent,key,name,hint] of flags) {
    const button = el('button');
    button.className = 'row';
    button.setAttribute('role','switch');
    button.setAttribute('aria-label',name);
    button.id = 'switch-' + key;
    const label = el('span', name);
    if (hint) {
      const description = el('small', hint);
      description.id = key + '-hint';
      label.append(description);
      button.setAttribute('aria-describedby', description.id);
    }
    button.append(label, el('i'));
    button.onclick = () => set(key, button.getAttribute('aria-checked') !== 'true');
    $(parent).append(button);
  }
  for (const b of all('[data-value]')) b.onclick = () => set(b.parentElement.dataset.key,b.dataset.value);

  const presets = {
    'Ровно':Array(10).fill(0),
    'Басы':[6,5,4,3,1,0,0,0,1,2],
    'Электронная':[4,3,2,0,-1,2,4,3,4,5],
    'Рок':[4,2,1,-1,-2,1,3,4,4,3],
    'Вокал':[-2,-1,0,2,4,4,3,1,0,-1],
    'Акустика':[2,2,1,2,3,2,1,2,3,3]
  };
  let editing = false, frame;
  function showGain(band) {
    const value = Number(band.value);
    const gain = (value > 0 ? '+' : '') + String(value).replace('.',',');
    band.setAttribute('aria-valuetext',gain + ' дБ');
    band.previousElementSibling.textContent = gain;
    band.parentNode.style.setProperty('--gain', (value + 12) / 24 * 100 + '%');
  }
  function applyBands() {
    frame = null;
    set('equalizerBands', bands.map(b => Number(b.value)));
  }
  function flush() {
    if (frame) { cancelAnimationFrame(frame); applyBands(); }
    editing = false;
  }
  const bands = [32,64,125,250,500,1000,2000,4000,8000,16000].map(hz => {
    const label = el('label'), slider = el('input');
    Object.assign(slider,{type:'range',min:'-12',max:'12',step:'0.5',value:'0'});
    slider.setAttribute('aria-label',hz + ' Гц');
    slider.setAttribute('aria-orientation','vertical');
    label.append(el('span'),slider,el('span',hz < 1000 ? hz : hz/1000 + 'к'));
    $('bands').append(label);
    slider.onpointerdown = () => { editing = true; };
    slider.oninput = () => {
      showGain(slider);
      if (!frame) frame = requestAnimationFrame(applyBands);
    };
    slider.onchange = slider.onblur = flush;
    slider.ondblclick = () => { slider.value = '0'; showGain(slider); applyBands(); };
    return slider;
  });
  document.addEventListener('pointerup', flush);
  document.addEventListener('pointercancel', flush);
  for (const [name, values] of Object.entries(presets)) {
    const button = el('button',name);
    button.onclick = () => set('equalizerBands', values);
    $('presets').append(button);
  }
  function updateBands(s) {
    if (editing || frame) return;
    const values = s.equalizerBands || presets['Ровно'];
    bands.forEach((b,i) => { b.value = values[i]; showGain(b); });
    let matched = false;
    for (const btn of $('presets').children) {
      const match = presets[btn.textContent].every((v,i) => v === values[i]);
      btn.setAttribute('aria-pressed',match);
      matched ||= match;
    }
    $('custom').hidden = matched;
    $('sound-state').textContent = s.equalizerEnabled ? 'Включён' : 'Выключен';
    $('sound-state').classList.toggle('on',!!s.equalizerEnabled);
  }
  const discordLabels={
    off:['Выключено','Один переключатель: после включения DieCloud сам подключится к Discord.'],
    connecting:['Подключение…','Подключаемся к настольному приложению Discord.'],
    connected:['Подключено','Во время воспроизведения Discord показывает трек и исполнителя. На паузе статус скрывается.'],
    desktopMissing:['Discord не запущен','Откройте Discord на компьютере — DieCloud подключится сам.'],
    error:['Нет связи с Discord','Проверьте, что Discord открыт на компьютере. Подключение будет повторено.']
  };
  function updateDiscord() {
    const key=!state.settings.discordRPC?'off':Object.hasOwn(discordLabels,state.discordStatus)&&state.discordStatus!=='off'?state.discordStatus:'connecting';
    const indicator=$('discord-connection'),label=indicator.querySelector('strong'),note=$('discord-note');
    const [title,message]=discordLabels[key];
    if(indicator.dataset.state!==key)indicator.dataset.state=key;
    if(label.textContent!==title)label.textContent=title;
    if(note.textContent!==message)note.textContent=message;
  }

  function updateKey() {
    const saved = state.vpn.hasKey, hasInput = !!$('key').value.trim();
    $('key').placeholder = saved ? 'Ключ сохранён' : 'Вставьте ключ';
    const button = actionButton('vpnImport');
    button.disabled = !!state.vpn.busy || (!saved && !hasInput);
    button.textContent = !hasInput && saved ? 'Обновить' : 'Загрузить';
  }
  $('key').oninput = updateKey;
  $('key').onkeydown = e => { if (e.key === 'Enter') actionButton('vpnImport').click(); };
  // Keep the native index even when search/paging changes what is visible.
  // Only current-page buttons are mounted; ping snapshots never replace focused rows.
  const pageSize = 32;
  let pageStart = 0, serverList = [], visibleRows = [], hostSelection = -1;
  const query = $('server-query'), serverBox = $('servers');
  function choose(index) {
    selected = index;
    for (const [i,row] of visibleRows) {
      const pressed = String(i === index);
      if (row.getAttribute('aria-pressed') !== pressed) row.setAttribute('aria-pressed',pressed);
    }
    $('connect').disabled = !!state.vpn.busy || (!state.vpn.connected && index < 0);
    const choice = $('server-choice');
    choice.hidden = serverList.length < 8 || !serverList[index];
    if (!choice.hidden) choice.textContent = 'Выбран: ' + serverList[index].name;
  }
  function showServers() {
    const v = state.vpn, term = query.value.trim().toLocaleLowerCase('ru');
    const matches = [];
    serverList.forEach((s,i) => { if (!term || s.search.includes(term)) matches.push(i); });
    pageStart = Math.min(pageStart, Math.floor(Math.max(0,matches.length-1)/pageSize)*pageSize);
    const ids = matches.slice(pageStart,pageStart+pageSize);
    if (ids.length !== visibleRows.length || ids.some((id,j) => id !== visibleRows[j][0])) {
      visibleRows = ids.map(i => {
        const row = el('button'), title = el('span', serverList[i].name);
        title.append(el('small', serverList[i].scheme.toUpperCase()));
        row.className = 'server';
        row.append(el('i'),title,el('small'));
        row.onclick = () => choose(i);
        row.ondblclick = () => { if (!state.vpn.connected) $('connect').click(); };
        return [i,row];
      });
      serverBox.replaceChildren(...visibleRows.map(pair=>pair[1]));
      serverBox.scrollTop = 0;
    }
    for (const [i,row] of visibleRows) {
      const ping = v.servers[i].ping;
      const label = ping == null ? '—' : ping >= 9999 ? 'Тайм-аут' : ping + ' мс';
      if (row.lastChild.textContent !== label) row.lastChild.textContent = label;
      row.disabled = !!v.busy || !!v.connected;
    }
    $('no-matches').hidden = !serverList.length || matches.length > 0;
    $('server-pages').hidden = matches.length <= pageSize;
    $('server-prev').disabled = !pageStart;
    $('server-next').disabled = pageStart+pageSize >= matches.length;
    $('server-count').textContent = (pageStart+1) + '–' + (pageStart+ids.length) + ' из ' + matches.length;
    choose(selected);
  }
  query.oninput = () => { pageStart=0; showServers(); };
  $('server-prev').onclick = () => { pageStart -= pageSize; showServers(); };
  $('server-next').onclick = () => { pageStart += pageSize; showServers(); };
  function updateVpn(v) {
    $('connection').textContent = v.busy ? 'Подождите…' : v.connected ? 'Подключён' : 'Выключен';
    $('connection').classList.toggle('on',!!v.connected);
    $('vpn-status').textContent = v.status || '';
    $('connect').textContent = v.connected ? 'Отключить' : 'Подключить';
    updateKey();
    const servers = v.servers || [];
    $('no-servers').hidden = servers.length > 0;
    $('server-filter').hidden = servers.length < 8;
    actionButton('vpnPing').disabled = !!v.busy || !servers.length;
    const changed = servers.length !== serverList.length || servers.some((s,i) =>
      s.name !== serverList[i].name || s.scheme !== serverList[i].scheme);
    if (changed) {
      serverList = servers.map(s=>({name:s.name,scheme:s.scheme,
        search:(s.name+' '+s.scheme).toLocaleLowerCase('ru')}));
      // Even if indices match, a different list must not retain old row labels.
      visibleRows=[]; serverBox.replaceChildren();
      query.value=''; pageStart=0;
    }
    if (changed || v.connected || v.selected !== hostSelection) {
      selected = servers[v.selected] ? v.selected : servers.length ? 0 : -1;
      if (changed) pageStart=Math.floor(Math.max(0,selected)/pageSize)*pageSize;
    }
    hostSelection = v.selected;
    showServers();
  }
  $('connect').onclick = () => state.vpn.connected ? send('vpnDisconnect') : send('vpnConnect',{index:selected});

  const motion = matchMedia('(prefers-reduced-motion: reduce)');
  const stage = $('cinematic'), skip = $('cinematic-skip'), mute = $('cinematic-mute'), film = $('cinematic-film');
  const loading = $('cinematic-loading'), replay = actionButton('cinematicReplay');
  let introLive=false, introURL=null, introTimer=0, motionTimer=0, mediaRequestID=0, requested=false;
  function showMute() {
    const name=film.muted?'Включить звук заставки':'Выключить звук заставки';
    mute.textContent=film.muted?'Звук выключен':'Звук включён';
    mute.title=name;mute.setAttribute('aria-label',name);mute.setAttribute('aria-pressed',String(film.muted));
  }
  function stopIntro() {
    introLive=false;requested=false;++mediaRequestID;
    clearTimeout(introTimer);clearInterval(motionTimer);
    film.pause();film.onended=film.onerror=film.onplaying=null;
    if (introURL) {
      film.removeAttribute('src');film.load();URL.revokeObjectURL(introURL);introURL=null;
    }
  }
  function finishIntro(reason) {
    if (!introLive) return;
    stopIntro();send('cinematicDone',{reason});
  }
  function requestMedia() {
    // Embedded windows can become visible shortly after render() on startup.
    // Wait for that transition instead of falsely marking the film watched.
    if(introLive && !document.hidden && !requested) {
      requested=true;send('cinematicMedia');
    }
  }
  function startIntro() {
    introLive=true;requested=false;loading.hidden=false;
    if(matchMedia(motion.media).matches) {finishIntro('reducedMotion');return;}
    skip.focus({preventScroll:true});film.muted=state.cinematicMuted===true;showMute();mute.disabled=true;
    introTimer=setTimeout(()=>finishIntro('unavailable'),7500);
    motionTimer=setInterval(()=>{
      if(matchMedia(motion.media).matches)finishIntro('reducedMotion');
      else requestMedia();
    },250);
    requestMedia();
  }
  async function startMedia(id) {
    if(!introLive || id!==mediaRequestID || document.hidden)return;
    try {
      await film.play();
    } catch (error) {
      if(!introLive || id!==mediaRequestID || document.hidden)return;
      if(error.name==='NotAllowedError'&&!film.muted) {
        film.muted=true;showMute();
        try {await film.play();} catch (_) {if(introLive&&id===mediaRequestID&&!document.hidden)finishIntro('unavailable');}
      } else finishIntro('unavailable');
    }
  }
  function playCinematic(data) {
    // No external URL, network permission, remote player bridge or persistent storage.
    if (!introLive || introURL || !requested) return;
    if (typeof data!=='string' || !data.length || data.length>16*1024*1024) {finishIntro('unavailable');return;}
    const id=++mediaRequestID;
    try {
      const decoded=atob(data),bytes=new Uint8Array(decoded.length);
      for(let i=0;i<bytes.length;i++)bytes[i]=decoded.charCodeAt(i);
      if(!introLive || id!==mediaRequestID)return;
      introURL=URL.createObjectURL(new Blob([bytes],{type:'video/mp4'}));
      film.onerror=()=>finishIntro('unavailable');
      film.onended=()=>finishIntro('ended');
      film.onplaying=()=>{loading.hidden=true;};
      film.src=introURL;mute.disabled=false;
      return startMedia(id);
    } catch (_) {if(introLive && id===mediaRequestID)finishIntro('unavailable');}
  }
  mute.onclick=()=>{
    if(!introLive || !introURL)return;
    film.muted=!film.muted;showMute();
    if(film.paused)startMedia(mediaRequestID);
  };
  skip.onclick=()=>finishIntro('skip');
  function updateMotion() {
    const reduced=matchMedia(motion.media).matches;
    replay.disabled=reduced;$('cinematic-note').hidden=!reduced;
    if(reduced)finishIntro('reducedMotion');
  }
  motion.addEventListener('change',updateMotion);updateMotion();
  document.addEventListener('visibilitychange',()=>{
    if(!introLive)return;
    if(document.hidden)film.pause();
    else if(introURL && film.paused)startMedia(mediaRequestID);
    else requestMedia();
  });
  function focus() {
    if (state.view === 'cinematic') { skip.focus(); return; }
    if (state.view === 'welcome') actionButton('welcomeDone').focus();
    else if (state.view === 'error') actionButton('retry').focus();
    else if (state.view === 'toolbar') actionButton('settings').focus();
    else $('tab-' + activeTab).focus();
  }
  function open(id, moveFocus = true) {
    if (!tabs.some(tab => tab.getAttribute('aria-controls') === id)) return;
    activeTab = id;
    for (const tab of tabs) {
      const name = tab.getAttribute('aria-controls'), active = name === id;
      tab.setAttribute('aria-selected',active);
      tab.tabIndex = active ? 0 : -1;
      $(name).hidden = !active;
    }
    if (id !== 'vpn') { $('key').value = ''; updateKey(); }
    else updateVpn(state.vpn);
    $('body').scrollTop = 0;
    if (moveFocus) focus();
  }
  tabs.forEach((tab,i) => {
    tab.onclick = () => open(tab.getAttribute('aria-controls'));
    tab.onkeydown = e => {
      const next = {ArrowRight:i+1,ArrowLeft:i-1,Home:0,End:tabs.length-1}[e.key];
      if (next !== undefined) { e.preventDefault(); tabs[(next+tabs.length)%tabs.length].click(); }
    };
  });

  function theme() {
    const s = state.settings, html = document.documentElement;
    const light = s.appearance === 'light' || (s.appearance !== 'dark' && !dark.matches);
    html.classList.toggle('dc-light',light);
    html.classList.toggle('dc-accent-amber',s.accent === 'amber');
    html.classList.toggle('dc-accent-blue',s.accent === 'blue');
    if (s.accent === 'system' && /^#[a-f0-9]{6}$/i.test(s.accentHex)) html.style.setProperty('--dc-accent',s.accentHex);
    else html.style.removeProperty('--dc-accent');
  }
  dark.addEventListener('change', theme);
  function drawDisc() {
    if ($('spectrum').childElementCount) return;
    const group = document.createDocumentFragment();
    for (let i=0; i<128; i++) {
      const t = i*Math.PI/64;
      const envelope = Math.pow(Math.sin(2*t+.45),2);
      const pulse = .38 + .62*Math.pow(Math.sin(t*7)*Math.sin(t*11+1),2);
      const h = 7 + 7*Math.cos(t*14) + 77*envelope*pulse;
      const bar = svgNode('path',{
        transform:'rotate('+ i*360/128 +')',d:'M0 -84v-'+ Math.round(h+3),
        stroke:i<46 || (i>=64 && i<110) ? 'var(--dc-brand)' : 'currentColor',
        'stroke-width':3.3, opacity:.56 + .44*Math.abs(Math.cos(t*2+.57))
      });
      group.append(bar);
    }
    $('spectrum').append(group);
  }
  function render(patch) {
    const last = state.view;
    Object.assign(state,patch);
    const {view,settings:s,vpn:v} = state;
    theme();
    if (view !== last) {
      $('key').value = ''; updateKey();
      if (last === 'cinematic') stopIntro();
      for (const id of ['toolbar','cinematic','welcome','error']) $(id).hidden = view !== id;
      $('panel').hidden = !['settings','vpn'].includes(view);
      $('notice').hidden = true;
      if (view === 'cinematic') startIntro();
      if (view === 'welcome') drawDisc();
      if (view === 'vpn') open('vpn', false);
      if (view === 'settings') open(last === 'vpn' ? 'appearance' : activeTab,false);
    }
    if (view === 'toolbar') {
      $('track').textContent = state.title || '';
      $('track').title = state.title || '';
      actionButton('back').disabled = !state.canBack;
      actionButton('forward').disabled = !state.canForward;
      $('toolbar').classList.toggle('loading',!!state.loading);
      actionButton('settings').setAttribute('aria-pressed',!!state.panelOpen);
      actionButton('toggleAdBlock').setAttribute('aria-pressed',!!s.adBlock);
      actionButton('vpn').setAttribute('aria-pressed',!!v.connected);
      return;
    }
    if (patch.version) all('.version').forEach(label => label.textContent = patch.version);
    if (view === 'error') {
      $('error-message').textContent = state.error || 'Проверьте подключение к интернету и попробуйте ещё раз.';
      actionButton('bypass').hidden = !state.canBypass;
    }
    if ($('panel').hidden) return;
    $('engine').hidden = !state.engineError;
    for (const [,key] of flags) {
      const enabled = key === 'vpnAutoConnect' ? v.autoConnect : s[key];
      $('switch-'+key).setAttribute('aria-checked',!!enabled);
    }
    for (const b of all('[data-value]')) b.setAttribute('aria-pressed',s[b.parentElement.dataset.key] === b.dataset.value);
    updateDiscord();updateMotion();
    updateBands(s);
    if (patch.vpn && last === view && activeTab === 'vpn') updateVpn(v);
  }
  for (const button of all('[data-action]')) button.onclick = () => {
    const action = button.dataset.action;
    if (action === 'vpnImport') {
      const value = $('key').value.trim();
      $('key').value = '';
      updateKey();
      send(action,{value});
    } else {
      if (action === 'close') { $('key').value = ''; updateKey(); }
      send(action);
    }
  };
  $('toolbar').onmousedown = e => {
    if (e.button === 0 && !e.target.closest('button')) send(e.detail === 2 ? 'maximize' : 'drag');
  };
  document.addEventListener('keydown', e => {
    if (state.view === 'cinematic' && ['Escape',' ','Enter'].includes(e.key)) {
      if (e.target===mute && e.key!=='Escape') return; // let Enter/Space activate mute
      if (!e.isComposing) { e.preventDefault(); if (!e.repeat) finishIntro('skip'); }
      return;
    }
    if (e.key !== 'Escape' || e.defaultPrevented || e.isComposing || e.repeat) return;
    if (!$('panel').hidden) { e.preventDefault(); actionButton('close').click(); }
    else if (state.view === 'welcome') { e.preventDefault(); send('welcomeDone'); }
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) { $('key').value = ''; updateKey(); }
  });
  window.DieCloud = Object.freeze({render, open, focus, notify, playCinematic});
  send('ready');
})();
