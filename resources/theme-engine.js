(() => {
  'use strict';

  // Do not modify sign-in providers, other websites, or embedded frames.
  // Local file URLs are supported for the offline design fixtures.
  const { protocol, hostname } = window.location;
  if (window !== window.top || !(protocol === 'file:' ||
      (protocol === 'https:' && ['soundcloud.com', 'www.soundcloud.com', 'm.soundcloud.com'].includes(hostname)))) return;

  // DieCloud — shared theme engine
  // Тегирование + MutationObserver + один <style> + перехват Audio + громкость + горячие клавиши.

  const initial = __SETTINGS__;
  const previous = window.__diecloudeThemeEngine;
  if (previous && typeof previous.destroy === 'function') previous.destroy();

  let root = document.documentElement;
  const STYLE_ID = 'diecloude-theme-engine';
  const VOLUME_KEY = 'dc_saved_volume';
  const MUTED_KEY = 'dc_saved_muted';

  function readStoredNumber(key, fallback) {
    try {
      const raw = localStorage.getItem(key);
      if (raw !== null) {
        const val = parseFloat(raw);
        if (Number.isFinite(val)) return Math.max(0, Math.min(1, val));
      }
    } catch (_) {}
    return fallback;
  }

  function readStoredBool(key, fallback) {
    try {
      const raw = localStorage.getItem(key);
      if (raw === 'true') return true;
      if (raw === 'false') return false;
    } catch (_) {}
    return fallback;
  }

  const state = {
    settings: {
      ...initial,
      volume: typeof initial.volume === 'number' ? initial.volume : readStoredNumber(VOLUME_KEY, 0.8),
      isMuted: typeof initial.isMuted === 'boolean' ? initial.isMuted : readStoredBool(MUTED_KEY, false)
    },
    observer: null,
    timer: 0,
    pendingNodes: new Set()
  };

  function persistVolumeLocal(volume, muted) {
    try {
      localStorage.setItem(VOLUME_KEY, String(volume));
      localStorage.setItem(MUTED_KEY, String(Boolean(muted)));
    } catch (_) {}
  }

  const selectors = {
    header: 'header.header, header[role="banner"], #app > .header',
    // ВАЖНО: Никаких [class*="playControls"], чтобы не тегировать дочерние элементы .playControls__*!
    player: '.playControls, [data-testid="play-controls"]',
    artwork: [
      '.sound__coverArt',
      '.trackItem__artwork',
      '.soundBadge__avatar',
      '.systemPlaylist__artwork',
      '.playbackSoundBadge__avatar',
      '.visualSound__artwork',
      '.listenArtworkWrapper',
      '.sc-artwork',
      '.image__full'
    ].join(','),
    card: [
      '.sound',
      '.trackItem',
      '.soundBadge',
      '.systemPlaylist',
      '.searchItem',
      '.visualSound'
    ].join(','),
    rightRail: '.stream__right, .sidebarModule, .relatedSounds, .l-sidebar-right',
    comments: '.commentsList, [class*="commentsList"]',
    promos: '.header__goUpsell, .premiumNudge, .adsBox, [class*="upsell" i], [class*="promo" i], [class*="promoted" i], [class*="premium-nudge" i]',
    ads: [
      '[class*="adBanner" i]',
      '[class*="advertisement" i]',
      '[class*="sponsored" i]',
      '[class*="promotedTrack" i]',
      '[class*="promoted" i]',
      '[data-testid*="advert" i]',
      '[data-testid*="sponsor" i]',
      '[data-testid*="promot" i]',
      '[aria-label*="advertisement" i]',
      '[aria-label*="реклама" i]',
      'iframe[src*="doubleclick"]',
      'iframe[src*="googlesyndication"]',
      'iframe[src*="amazon-adsystem"]',
      'iframe[src*="moatads"]'
    ].join(',')
  };

  function addStyle() {
    document.getElementById(STYLE_ID)?.remove();
    const style = document.createElement('style');
    style.id = STYLE_ID;
    style.textContent = `
      /* Shared studio surfaces. Do not replace SoundCloud's controls, imagery,
         routes, accessible names or event handlers. Unrecognised layouts stay native. */
      :root {
        --dc-bg: #10151d; --dc-panel: #1b222d; --dc-raised: #252c38;
        --dc-fg: #f2f4f7; --dc-muted: #b0bccb; --dc-line: #394454;
        --dc-on-art: #fbfcff; --dc-scrim: #182333;
        --dc-focus-ring: #8fbdff; --dc-accent: #e5ebf2; --dc-wash: #303a48;
        --dc-shadow: 0 8px 28px rgba(0,0,0,.18);
        --dc-glass-header: rgba(35,48,66,.84); --dc-glass-menu: rgba(29,41,58,.89);
        --dc-glass-muted: #e1eaf7; --dc-glass-ink: #f5f8fe;
        --dc-glass-rim: rgba(191,218,247,.37); --dc-glass-specular: rgba(228,245,255,.71);
        --dc-glass-bloom: rgba(172,209,252,.23); --dc-glass-depth: rgba(7,15,30,.28);
        --dc-glass-on-image: rgba(12,25,43,.71); --dc-glass-image-rim: rgba(235,247,255,.48);
        --dc-dock: #1b222d; --dc-dock-edge: #465161;
        --dc-control: 36px; --dc-step: 6px; --dc-radius: 12px;
        --dc-time: 140ms; --dc-gutter: clamp(12px,2vw,28px);
      }
      html.dc-light {
        --dc-bg: #f6f8fa; --dc-panel: #fff; --dc-raised: #e6ebf1;
        --dc-fg: #182333; --dc-muted: #47596c; --dc-line: #c8d1dc;
        --dc-focus-ring: #245d9e; --dc-accent: #24384c; --dc-wash: #e4eaf0;
        --dc-shadow: 0 8px 28px rgba(29,46,66,.09);
        --dc-glass-header: rgba(235,244,255,.84); --dc-glass-menu: rgba(245,250,255,.89);
        --dc-glass-muted: #334c64; --dc-glass-ink: #182c43;
        --dc-glass-rim: rgba(77,109,148,.36); --dc-glass-specular: rgba(255,255,255,.99);
        --dc-glass-bloom: rgba(255,255,255,.69); --dc-glass-depth: rgba(105,147,194,.16);
        --dc-dock: #f8fafc; --dc-dock-edge: #c1ccd9;
      }
      html.dc-accent-amber { --dc-accent: #ffc37a; }
      html.dc-light.dc-accent-amber { --dc-accent: #864a0b; }
      html.dc-accent-blue { --dc-accent: #9bc6ff; }
      html.dc-light.dc-accent-blue { --dc-accent: #235c9e; }

      html.dc-modern { color-scheme: dark; background-color: var(--dc-bg) !important; }
      html.dc-modern.dc-light { color-scheme: light; }
      html.dc-modern body, html.dc-modern #app,
      html.dc-modern :is(.l-content,.l-main,.l-sidebar-right,.l-fluid-fixed,.l-inner-fullwidth) {
        background-color: var(--dc-bg) !important; color: var(--dc-fg) !important;
      }
      html.dc-modern #app, html.dc-modern :is(.l-container,.l-content,.l-fluid-fixed,.l-main) {
        min-width: 0 !important; box-sizing: border-box;
      }
      html.dc-modern .l-container { max-width: 100% !important; }
      /* One measured inset for a real player, not a footer or a 120px
         pseudo-element on every nested scroll list. */
      html.dc-modern {
        scroll-padding-block-start: var(--dc-header-height,0px);
        scroll-padding-block-end: var(--dc-player-height,0px);
      }
      html.dc-modern:has([data-dc-playerbar]) body {
        padding-block-end: var(--dc-player-height,0px) !important;
      }

      /* The site already offsets the document for its fixed header. Do NOT
         hard-code another top offset, header height, position or clipping. */
      html.dc-modern [data-dc-header] {
        box-sizing: border-box; background-color: var(--dc-panel) !important;
        border-block-end: 1px solid var(--dc-line) !important;
      }
      html.dc-modern [data-dc-header] :is(.l-container,.header__inner) {
        background-color: transparent !important; min-width: 0; max-width: 100%;
      }
      html.dc-modern [data-dc-header] :is(.header__link,.header__navMenu a) { color: var(--dc-muted) !important; }
      html.dc-modern [data-dc-header] :is(a:hover,a.selected,a[aria-current="page"]) { color: var(--dc-fg) !important; }
      html.dc-modern [data-dc-header] :is(a.selected,a[aria-current="page"]) { box-shadow: inset 0 -2px var(--dc-accent); }
      html.dc-modern :is(.headerSearch__input,.collectionSection__filterText input) {
        box-sizing: border-box; min-width: 0 !important; max-width: 100% !important;
        background-color: var(--dc-raised) !important; color: var(--dc-fg) !important;
        border: 1px solid var(--dc-line) !important; border-radius: 9px !important;
      }
      html.dc-modern :is(.headerSearch__input,.collectionSection__filterText input)::placeholder { color: var(--dc-muted); opacity: 1; }
      html.dc-modern :is(.g-tabs,.collectionNav,.collection__nav) {
        max-width: 100%; box-sizing: border-box; border-block-end: 1px solid var(--dc-line) !important;
      }
      html.dc-modern :is(.g-tabs__link,.g-tabs-link,.collectionNav__item a) {
        display: inline-flex; align-items: center; min-block-size: 36px;
        color: var(--dc-muted) !important; border-block-end: 2px solid transparent !important;
      }
      html.dc-modern :is(.g-tabs__link,.g-tabs-link,.collectionNav__item a):is(.active,[aria-current="page"],[aria-selected="true"]) {
        color: var(--dc-fg) !important; border-block-end-color: var(--dc-accent) !important;
      }
      html.dc-modern :is(.collectionSection__top,.listDisplayToggle,.listDisplayToggle__options) {
        display: flex; align-items: center; gap: 8px; flex-wrap: wrap;
      }
      html.dc-modern .collectionSection__top { justify-content: space-between; padding-block: 8px; }
      html.dc-modern :is(.collectionSection__subHeading,.listDisplayToggle__title,.sc-text-light,.sc-link-light,
         .soundTitle__username,.trackItem__username,.userInfo__stats a) { color: var(--dc-muted) !important; }
      html.dc-modern :is(.soundTitle__title,.trackItem__trackTitle,.soundBadge__titleLink,.trackList__title,
         .soundTitle__title a,.userInfo__stats .infoStats__value,.collection__title) { color: var(--dc-fg) !important; }
      html.dc-modern .l-content :is(.sc-link-dark,.sc-text-c-primary,.soundBadge__usernameLink,.commentItem__username) { color: var(--dc-fg) !important; }
      html.dc-modern .l-content :is(.sc-link-medium,.sc-text-c-secondary,.commentItem__timestamp) { color: var(--dc-muted) !important; }
      html.dc-modern :is(.trackItem,.trackList__item,.searchItem,.sound,.soundBadge) {
        border-radius: 8px; transition: background-color var(--dc-time) ease;
      }
      html.dc-modern :is(.trackItem,.trackList__item,.searchItem,.sound,.soundBadge):focus-within {
        background-color: var(--dc-wash);
      }
      @media (hover: hover) {
        html.dc-modern :is(.trackItem,.trackList__item,.searchItem,.sound,.soundBadge):hover {
          background-color: var(--dc-wash);
        }
      }
      html.dc-modern :is(.trackItem,.trackList__item,.soundList__item):is(.playing,[aria-current="true"]) {
        background-color: var(--dc-wash) !important; box-shadow: inset 3px 0 var(--dc-accent); transition: none;
      }
      html.dc-modern :is(.dropdownMenu,.popover,.modal__modal,.toast,[role="menu"],[role="dialog"]) {
        background-color: var(--dc-panel) !important; color: var(--dc-fg) !important;
        border: 1px solid var(--dc-line); border-radius: var(--dc-radius); box-shadow: var(--dc-shadow);
      }
      html.dc-modern :is(.dropdownMenu,[role="menu"]) :is(a,button,[role="menuitem"]) { color: var(--dc-fg) !important; }
      html.dc-modern :is(.soundActions,.userActions,.listDisplayToggle,.listenEngagement,.profileHeaderInfo__actions) .sc-button:not(.sc-button-cta):not(.sc-button-primary) {
        background-color: var(--dc-panel) !important; color: var(--dc-fg) !important;
        border: 1px solid var(--dc-line) !important; border-radius: 8px;
      }
      html.dc-modern :is(.soundActions,.userActions,.listDisplayToggle,.listenEngagement) .sc-button:is(.sc-button-selected,[aria-pressed="true"]) {
        box-shadow: inset 0 0 0 1px var(--dc-accent);
      }

      /* Track and artist pages: the user's uploaded banner, image URLs and
         waveforms are left intact. Opaque text labels give contrast on any photo. */
      html.dc-modern :is(.fullListenHero,.soundHero,.profileHeader) {
        background-color: var(--dc-panel) !important; border-radius: 0 0 var(--dc-radius) var(--dc-radius);
        box-shadow: inset 0 -1px var(--dc-line);
      }
      html.dc-modern :is(#content,.l-content):has(:is(.fullListenHero,.profileHeader,.soundHero)) .l-top:empty {
        display: none !important;
      }
      html.dc-modern :is(.listen__header,.userInfo) > :is(.fullListenHero,.soundHero,.profileHeader) { margin-block-start: 0 !important; }
      html.dc-modern :is(.fullListenHero,.soundHero) :is(.soundTitle__title,.soundTitle__username),
      html.dc-modern .profileHeaderInfo :is(.profileHeaderInfo__userName,.profileHeaderInfo__additional) {
        background-color: var(--dc-scrim) !important; color: var(--dc-on-art) !important;
        box-decoration-break: clone; -webkit-box-decoration-break: clone;
        border-radius: 6px; padding: .12em .36em; box-sizing: border-box; max-inline-size: 100%;
      }
      html.dc-modern :is(.fullListenHero,.soundHero) :is(.soundTitle__title,.soundTitle__title a),
      html.dc-modern .profileHeaderInfo :is(.profileHeaderInfo__userName,.profileHeaderInfo__userName a) {
        font-size: clamp(1.25rem,2.35vw,2rem); line-height: 1.22; font-weight: 650;
        white-space: normal !important; overflow-wrap: anywhere; color: var(--dc-on-art) !important;
      }
      html.dc-modern :is(.fullListenHero,.soundHero) .soundTitle__username a,
      html.dc-modern .profileHeaderInfo .profileHeaderInfo__additional a { color: var(--dc-on-art) !important; }
      html.dc-modern .profileHeaderInfo__additional:empty { display: none; }
      html.dc-modern .profileHeaderInfo__content { min-inline-size: 0; }
      html.dc-modern :is(.profileHeaderInfo__avatar,.profileHeaderInfo__avatar .sc-artwork) {
        border-radius: 50% !important; box-shadow: 0 0 0 2px rgba(255,255,255,.72);
      }
      html.dc-modern .userInfo__stats {
        box-sizing: border-box; min-width: 0; padding: 12px clamp(10px,2vw,18px);
        background-color: var(--dc-panel) !important; border: 1px solid var(--dc-line); border-radius: var(--dc-radius);
      }
      html.dc-modern .infoStats__stat { border-color: var(--dc-line) !important; }
      html.dc-modern .infoStats__value { color: var(--dc-fg) !important; font-variant-numeric: tabular-nums; }

      /* The dock is deliberately opaque: no full-window blur, ghost overlay or
         focus-trapping replacement buttons. Only the top-level player is fixed. */
      html.dc-modern [data-dc-playerbar] {
        position: fixed !important; inset-inline: 0 !important; inset-block-end: 0 !important;
        inline-size: auto !important; min-inline-size: 0 !important; block-size: auto !important;
        box-sizing: border-box !important; padding-block-end: env(safe-area-inset-bottom,0px);
        background: var(--dc-dock) !important; color: var(--dc-fg) !important;
        border-block-start: 1px solid var(--dc-dock-edge) !important; box-shadow: 0 -4px 18px rgba(20,27,36,.10);
      }
      html.dc-modern [data-dc-playerbar] :is(.playControls__inner,.playControls__wrapper,.playControls__elements) {
        position: relative !important; box-sizing: border-box !important; height: auto !important;
        min-width: 0 !important; max-width: 100% !important; background-color: transparent !important;
        border: 0 !important;
      }
      html.dc-modern [data-dc-playerbar] .playControls__inner {
        width: 100% !important; min-height: 56px !important; background: var(--dc-dock) !important;
      }
      html.dc-modern [data-dc-playerbar] .playControls__bg {
        pointer-events: none; background: var(--dc-dock) !important; border: 0 !important;
      }
      html.dc-modern [data-dc-playerbar] .playControls__wrapper {
        width: min(100%,1400px) !important; margin-inline: auto !important; padding-inline: var(--dc-gutter) !important;
      }
      html.dc-modern [data-dc-playerbar] .playControls__elements {
        display: flex !important; align-items: center !important; gap: var(--dc-step) !important;
        min-height: 56px; padding-block: 5px;
      }
      html.dc-modern [data-dc-playerbar] .playControls__elements > * {
        float: none !important; min-inline-size: 0; margin-inline: 0 !important;
      }
      html.dc-modern [data-dc-playerbar] :is(.playControls__buttons,.playbackSoundBadge,.playbackSoundBadge__actions,.playbackTimeline) {
        display: flex; align-items: center; gap: var(--dc-step); min-width: 0; box-sizing: border-box;
      }
      html.dc-modern [data-dc-playerbar] :is(button.playControls__control,.playControls__buttons button,.volume__button,.playbackSoundBadge__actions button) {
        flex-shrink: 0; min-inline-size: var(--dc-control); min-block-size: var(--dc-control);
        box-sizing: border-box; border-radius: 7px; color: var(--dc-fg);
      }
      html.dc-modern [data-dc-playerbar] :is(.playControls__control,.volume__button,.playbackSoundBadge__actions button):hover {
        background-color: var(--dc-wash);
      }
      html.dc-modern [data-dc-playerbar] :is([aria-pressed="true"],[aria-checked="true"],.sc-button-selected,
         .shuffleControl.m-shuffling,.repeatControl.m-one,.repeatControl.m-all) {
        color: var(--dc-accent) !important; box-shadow: inset 0 -2px var(--dc-accent);
      }
      html.dc-modern [data-dc-playerbar] :is(.playControls__timeline,.playControls__elements > .playbackTimeline) {
        flex: 1 1 165px !important; min-width: 80px !important;
      }
      html.dc-modern [data-dc-playerbar] .playControls__volume { position: relative; flex: 0 0 auto; }
      html.dc-modern [data-dc-playerbar] .playControls__soundBadge { flex: 0 1 clamp(210px,27vw,370px) !important; }
      html.dc-modern [data-dc-playerbar] .playbackSoundBadge__titleContextContainer {
        flex: 1 1 0%; min-width: 0 !important;
      }
      html.dc-modern [data-dc-playerbar] :is(.playbackSoundBadge__title,.playbackSoundBadge__titleLink,.playbackSoundBadge__lightLink,.playbackSoundBadge__artist) {
        max-inline-size: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
      }
      html.dc-modern [data-dc-playerbar] :is(.playbackSoundBadge__title,.playbackSoundBadge__titleLink) {
        color: var(--dc-fg) !important; font-weight: 600;
      }
      html.dc-modern [data-dc-playerbar] :is(.playbackSoundBadge__lightLink,.playbackSoundBadge__artist,.playbackTimeline__timePassed,.playbackTimeline__duration) {
        color: var(--dc-muted) !important; font-variant-numeric: tabular-nums;
      }
      html.dc-modern [data-dc-playerbar] .playbackSoundBadge__actions { flex-shrink: 0; gap: 2px; }
      html.dc-modern [data-dc-playerbar] .playbackSoundBadge__avatar { flex: 0 0 auto; }
      html.dc-modern [data-dc-playerbar] :is(.playbackTimeline__progressBackground,.volume__sliderRange) { background-color: var(--dc-line) !important; }
      html.dc-modern [data-dc-playerbar] :is(.playbackTimeline__progressBar,.volume__sliderProgress,.playbackTimeline__progressHandle,.volume__sliderHandle) {
        background-color: var(--dc-accent) !important;
      }
      html.dc-modern [data-dc-playerbar] :is(.volume__sliderWrapper,.queue) { background-color: var(--dc-panel); }

      @media (max-width: 800px) {
        html.dc-modern { --dc-gutter: 10px; --dc-step: 4px; --dc-control: 32px; }
        html.dc-modern [data-dc-playerbar] .playControls__elements { flex-wrap: wrap; }
        html.dc-modern [data-dc-playerbar] .playControls__soundBadge { flex: 1 1 175px !important; }
        html.dc-modern .l-fluid-fixed > .l-main { float: none !important; width: auto !important; margin-inline: 0 !important; }
        html.dc-modern .l-fluid-fixed > :is(.l-sidebar-right,.stream__right) {
          float: none !important; position: static !important; width: auto !important; margin-inline: 0 !important;
        }
        html.dc-modern :is(.l-nav .g-tabs,.userInfo .g-tabs,.collectionNav) {
          white-space: nowrap; overflow-x: auto; scrollbar-width: thin;
        }
      }
      @media (max-width: 520px) {
        html.dc-modern [data-dc-playerbar] .playControls__soundBadge { flex-basis: 100% !important; }
        html.dc-modern [data-dc-playerbar] :is(.playControls__timeline,.playControls__elements > .playbackTimeline) {
          flex-basis: 70px !important; min-width: 64px !important;
        }
        html.dc-modern [data-dc-header] .header__navMenu {
          display: flex; align-items: center; min-inline-size: 0; overflow-x: auto; scrollbar-width: thin;
        }
        html.dc-modern [data-dc-header] .header__navMenu > * { flex: none; }
      }

      @media (max-width: 420px) {
        html.dc-modern [data-dc-header] .headerSearch__input { max-inline-size: clamp(56px,21vw,88px) !important; }
      }

      /* Independent legacy toggles still work when modern design is turned off. */
      html.dc-theme :is(.header__goUpsell,.sc-button-cta,.sc-button-primary) {
        background-color: var(--dc-panel) !important; border: 1px solid var(--dc-accent) !important;
        color: var(--dc-fg) !important;
      }
      html.dc-theme :is(.header__goUpsell,.sc-button-cta,.sc-button-primary):hover { background-color: var(--dc-wash) !important; }
      html.dc-rounded [data-dc-artwork] { border-radius: 11px !important; overflow: hidden; background-clip: padding-box; }
      html.dc-rounded [data-dc-playerbar] [data-dc-artwork] { border-radius: 7px !important; }
      @media (hover: hover) {
        html.dc-hover [data-dc-card]:hover [data-dc-artwork] { filter: brightness(1.04); }
      }
      html.dc-noads :is([data-dc-ad],[data-dc-promo]),html.dc-focus :is([data-dc-right-rail],[data-dc-comments],[data-dc-promo]) { display: none !important; }
      html.dc-focus .l-fluid-fixed:has(> [data-dc-right-rail]) > .l-main { margin-inline-end: 0 !important; width: auto !important; }
      html.dc-modern :is([data-dc-header],[data-dc-playerbar],[data-dc-card],.userInfo,.fullListenHero,.soundHero,.profileHeader,.l-nav,.collectionSection__top,.dropdownMenu,.popover,[role="menu"],[role="dialog"]) :focus-visible {
        outline: 2px solid var(--dc-focus-ring) !important; outline-offset: 2px;
      }
      /* Liquid-glass-inspired material on a few bounded web surfaces. Layer
         a thin highlight and a reflected tint independently of the backdrop,
         so the edge stays defined over both artwork and plain backgrounds.
         These rules do not change stacking, layout or hit areas. */
      @supports ((backdrop-filter: blur(1px)) or (-webkit-backdrop-filter: blur(1px))) {
        html.dc-modern [data-dc-header] {
          color: var(--dc-glass-ink) !important;
          background-color: var(--dc-glass-header) !important;
          background-image: linear-gradient(90deg,transparent 3%,var(--dc-glass-specular) 38%,transparent 88%),
            radial-gradient(ellipse at 32% 0%,var(--dc-glass-bloom),transparent 72%),
            linear-gradient(170deg,transparent 48%,var(--dc-glass-depth)) !important;
          background-size: 100% 1px,100% 100%,100% 100% !important;
          background-repeat: no-repeat !important;
          border-block-end-color: var(--dc-glass-rim) !important;
          box-shadow: inset 0 -1px rgba(255,255,255,.10),var(--dc-shadow);
          -webkit-backdrop-filter: blur(16px) saturate(125%);
          backdrop-filter: blur(16px) saturate(125%);
        }
        html.dc-modern [data-dc-header] :is(.header__link,.header__navMenu a) { color: var(--dc-glass-muted) !important; }
        html.dc-modern [data-dc-header] :is(a:hover,a.selected,a[aria-current="page"]) { color: var(--dc-glass-ink) !important; }
        html.dc-modern [data-dc-header] .headerSearch__input {
          background-color: var(--dc-glass-menu) !important;
          border-color: var(--dc-glass-rim) !important;
          box-shadow: inset 0 1px rgba(255,255,255,.16);
        }

        html.dc-modern :is(.dropdownMenu,.popover,[role="menu"]):not([role="dialog"]) {
          color: var(--dc-glass-ink) !important;
          background-color: var(--dc-glass-menu) !important;
          background-image: radial-gradient(ellipse at 32% 0%,var(--dc-glass-bloom),transparent 68%),
            linear-gradient(157deg,transparent 56%,var(--dc-glass-depth)) !important;
          border-color: var(--dc-glass-rim);
          box-shadow: inset 0 1px rgba(255,255,255,.30),inset 0 -1px rgba(0,0,0,.10),var(--dc-shadow);
          -webkit-backdrop-filter: blur(18px) saturate(125%);
          backdrop-filter: blur(18px) saturate(125%);
        }
        html.dc-modern :is(.dropdownMenu,.popover,[role="menu"]):not([role="dialog"]) :is(a,button,[role="menuitem"]) {
          color: var(--dc-glass-ink) !important;
        }

        html.dc-modern :is(.fullListenHero,.soundHero) :is(.soundTitle__title,.soundTitle__username),
        html.dc-modern .profileHeaderInfo :is(.profileHeaderInfo__userName,.profileHeaderInfo__additional) {
          background-color: var(--dc-glass-on-image) !important;
          background-image: radial-gradient(ellipse at 23% 0%,rgba(192,225,255,.16),transparent 79%) !important;
          border-radius: 10px;
          box-shadow: inset 0 0 0 1px var(--dc-glass-image-rim),inset 0 1px rgba(255,255,255,.29),0 2px 9px rgba(8,15,26,.22);
          -webkit-backdrop-filter: blur(12px) saturate(125%);
          backdrop-filter: blur(12px) saturate(125%);
        }
      }

      @media (prefers-reduced-motion: reduce) { html.dc-modern { --dc-time: 0ms; } }
      @media (prefers-reduced-transparency: reduce), (prefers-contrast: more), (forced-colors: active) {
        html.dc-modern {
          --dc-glass-header: var(--dc-panel); --dc-glass-menu: var(--dc-panel);
          --dc-glass-ink: var(--dc-fg); --dc-glass-muted: var(--dc-fg);
          --dc-glass-on-image: var(--dc-scrim); --dc-glass-rim: var(--dc-line);
        }
        html.dc-modern [data-dc-header],
        html.dc-modern [data-dc-header] .headerSearch__input,
        html.dc-modern :is(.dropdownMenu,.popover,[role="menu"]):not([role="dialog"]),
        html.dc-modern :is(.fullListenHero,.soundHero) :is(.soundTitle__title,.soundTitle__username),
        html.dc-modern .profileHeaderInfo :is(.profileHeaderInfo__userName,.profileHeaderInfo__additional) {
          background-image: none !important;
          -webkit-backdrop-filter: none; backdrop-filter: none; box-shadow: none;
        }
      }
      @media (prefers-contrast: more) {
        html.dc-modern { --dc-line: var(--dc-muted); --dc-scrim: #10151d; }
      }
      @media (forced-colors: active) {
        html.dc-modern { --dc-focus-ring: Highlight; --dc-accent: Highlight; --dc-line: CanvasText; --dc-dock-edge: CanvasText; }
        html.dc-modern [data-dc-playerbar] { border-top: 1px solid CanvasText !important; }
      }

      /* Top-layer command dialog; does not alter the existing glass surfaces
         or the matte player. Solid base works without backdrop-filter. */
      #dc-player-commands {
        box-sizing: border-box; position: fixed; inset: clamp(12px,11vh,104px) 0 auto;
        width: min(460px,calc(100% - 24px)); max-height: calc(100vh - 32px);
        max-height: calc(100dvh - clamp(24px,13vh,120px)); margin: 0 auto; padding: 16px;
        overflow: auto; overscroll-behavior: contain; border: 1px solid var(--dc-line); border-radius: 17px;
        background: var(--dc-panel); color: var(--dc-fg); box-shadow: 0 18px 48px rgba(0,0,0,.32);
        font: inherit; line-height: 1.4; color-scheme: dark;
      }
      html.dc-light #dc-player-commands { color-scheme: light; }
      #dc-player-commands:not([open]) { display: none !important; }
      #dc-player-commands::backdrop { background: rgba(8,14,23,.52); }
      #dc-player-commands .dc-cmd-heading { display: flex; align-items: center; justify-content: space-between; gap: 8px; }
      #dc-player-commands h2 { margin: 0; font: inherit; font-size: 1.23em; font-weight: 700; color: inherit; }
      #dc-player-commands label { display: block; margin: 9px 0 4px; color: var(--dc-muted); }
      #dc-player-commands input {
        box-sizing: border-box; width: 100%; min-height: 38px; padding: 7px 10px;
        border: 1px solid var(--dc-line); border-radius: 9px;
        background: var(--dc-bg); color: var(--dc-fg); font: inherit;
      }
      #dc-player-commands input::placeholder { color: var(--dc-muted); opacity: 1; }
      #dc-player-commands button {
        box-sizing: border-box; min-height: 34px; padding: 6px 10px;
        border: 1px solid transparent; border-radius: 8px;
        background: transparent; color: var(--dc-fg); font: inherit; cursor: pointer;
      }
      #dc-player-commands button:hover, #dc-player-commands .dc-cmd-results button:focus { background: var(--dc-wash); }
      #dc-player-commands :is(button,input):focus-visible { outline: 2px solid var(--dc-focus-ring); outline-offset: -2px; }
      #dc-player-commands .dc-cmd-close { font-size: 1.25em; }
      #dc-player-commands .dc-cmd-results { margin: 8px 0 0; padding: 0; list-style: none; }
      #dc-player-commands .dc-cmd-results button { display: block; width: 100%; text-align: start; }
      #dc-player-commands .dc-cmd-status { margin: 10px 0 0; color: var(--dc-muted); }
      #dc-player-commands .dc-cmd-status:empty { margin: 0; }
      #dc-player-commands .dc-cmd-hint { margin: 8px 0 0; color: var(--dc-muted); font-size: .88em; }
      @supports ((backdrop-filter: blur(1px)) or (-webkit-backdrop-filter: blur(1px))) {
        #dc-player-commands {
          background: var(--dc-glass-menu); border-color: var(--dc-glass-rim);
          -webkit-backdrop-filter: blur(18px); backdrop-filter: blur(18px);
        }
      }
      @media (prefers-reduced-transparency: reduce), (prefers-contrast: more), (forced-colors: active) {
        #dc-player-commands { background: var(--dc-panel); border-color: var(--dc-line);
          -webkit-backdrop-filter: none; backdrop-filter: none; }
      }
      @media (forced-colors: active) {
        #dc-player-commands, #dc-player-commands input { border-color: CanvasText; }
        #dc-player-commands button { border-color: ButtonText; }
        #dc-player-commands :is(button,input):focus-visible { outline-color: Highlight; }
      }
    `;
    (document.head || root).appendChild(style);
  }

  function markAll(scope, selector, attr) {
    try {
      if (scope instanceof Element && !scope.hasAttribute(attr) && scope.matches(selector)) scope.setAttribute(attr, '');
      if (!scope.firstElementChild) return;
      scope.querySelectorAll?.(selector).forEach(node => {
        if (!node.hasAttribute(attr)) node.setAttribute(attr, '');
      });
    } catch (_) {}
  }

  function cleanupBrokenPlayerTags() {
    try {
      document.querySelectorAll('[data-dc-player],[data-dc-playerbar]').forEach(el => {
        if (!el.matches(selectors.player) || el.parentElement?.closest(selectors.player)) {
          el.removeAttribute('data-dc-player');
          el.removeAttribute('data-dc-playerbar');
        }
      });
    } catch (_) {}
  }

  function tag(scope = document) {
    if (scope === document) cleanupBrokenPlayerTags();
    markAll(scope, selectors.header, 'data-dc-header');
    markPlayerBar(scope);
    markAll(scope, selectors.artwork, 'data-dc-artwork');
    markAll(scope, selectors.card, 'data-dc-card');
    markAll(scope, selectors.rightRail, 'data-dc-right-rail');
    markAll(scope, selectors.comments, 'data-dc-comments');
    markAll(scope, selectors.promos, 'data-dc-promo');
    markAll(scope, selectors.ads, 'data-dc-ad');
  }

  function markPlayerBar(scope) {
    function mark(el) {
      if (!el || el.parentElement?.closest(selectors.player)) return;
      if (!el.hasAttribute('data-dc-player')) el.setAttribute('data-dc-player', '');
      if (!el.hasAttribute('data-dc-playerbar')) el.setAttribute('data-dc-playerbar', '');
    }
    if (scope instanceof Element && scope.matches(selectors.player)) mark(scope);
    if (scope.firstElementChild) scope.querySelectorAll(selectors.player).forEach(mark);
  }

  function removeAds(scope = document) {
    if (!state.settings.adBlock) return;
    try {
      if (scope instanceof Element && scope.matches(selectors.ads)) scope.remove();
      scope.querySelectorAll?.(selectors.ads).forEach(node => node.remove());
      if (scope instanceof Element && scope.matches(selectors.promos)) scope.remove();
      scope.querySelectorAll?.(selectors.promos).forEach(node => node.remove());
    } catch (_) {}
  }

  function removePromotedCards(scope = document) {
    if (!state.settings.adBlock) return;
    try {
      const badges = scope instanceof Element && scope.matches('span, em, strong, small')
        ? [scope]
        : Array.from(scope.querySelectorAll?.('span, em, strong, small') ?? []);
      for (const b of badges) {
        const t = (b.textContent || '').trim().toLowerCase();
        if (t !== 'promoted' && t !== 'sponsored' && t !== 'advertisement' && t !== 'реклама') continue;
        const card = b.closest?.('.trackItem, .soundBadge, .sound, .soundList__item, li, [class*="card" i]');
        if (card) card.remove();
        else b.remove();
      }
    } catch (_) {}
  }

  function skipAudioAds(scope = document) {
    if (!state.settings.adBlock) return;
    try {
      for (const a of audioElements(scope)) {
        // Protect active playing song from false positives
        if (a === activeMedia && !a.paused) {
          if (Number.isFinite(a.duration) && a.duration > 35) continue;
        }
        const src = (a.currentSrc || a.src || '').toLowerCase();
        const isAd = a.hasAttribute('data-ad') ||
                     Boolean(a.closest?.('[class*="adBanner"], [class*="audioAd"], [data-testid*="ad-"]')) ||
                     src.includes('doubleclick.net') ||
                     src.includes('adsrv') ||
                     src.includes('audio-ads') ||
                     src.includes('ad_break');
        if (isAd) {
          try {
            a.muted = true;
            if (Number.isFinite(a.duration) && a.duration > 0) {
              a.currentTime = a.duration;
            } else {
              a.pause();
            }
          } catch (_) {}
          // NEVER call a.remove(), which corrupts SoundCloud's internal audio manager pool
        }
      }
    } catch (_) {}
  }

  let systemDark = null;
  function applyAppearance() {
    const value = state.settings.appearance;
    const light = value === 'light' || (value !== 'dark' && systemDark && !systemDark.matches);
    root.classList.toggle('dc-light', Boolean(light));
  }

  function applyAccent() {
    const accent = state.settings.accent;
    root.classList.toggle('dc-accent-amber', accent === 'amber');
    root.classList.toggle('dc-accent-blue', accent === 'blue');
    const hex = state.settings.accentHex;
    if (accent === 'system' && typeof hex === 'string' && /^#(?:[0-9a-f]{3}|[0-9a-f]{6})$/i.test(hex)) {
      root.style.setProperty('--dc-accent', hex);
    } else {
      root.style.removeProperty('--dc-accent');
    }
  }

  function applyClasses() {
    const s = state.settings;
    root.classList.toggle('dc-modern', Boolean(s.modernDesign));
    root.classList.toggle('dc-theme', Boolean(s.theme));
    root.classList.toggle('dc-rounded', Boolean(s.roundedCards));
    root.classList.toggle('dc-hover', Boolean(s.artworkHover));
    root.classList.toggle('dc-focus', Boolean(s.focus));
    root.classList.toggle('dc-noads', Boolean(s.adBlock));
    applyAppearance();
    applyAccent();
  }

  // ResizeObserver tracks wraps, text scaling, late-mounted controls and window
  // resizing. A detached or hidden dock must never leave a phantom content inset.
  let measuredDock = null;
  let dockObserver = null;
  function setDockHeight(px) {
    const value = Number.isFinite(px) && px > 0 ? Math.ceil(px) + 'px' : '';
    if (root.style.getPropertyValue('--dc-player-height') === value) return;
    if (value) root.style.setProperty('--dc-player-height', value);
    else root.style.removeProperty('--dc-player-height');
  }
  function readDockHeight() {
    setDockHeight(measuredDock?.isConnected ? measuredDock.getBoundingClientRect().height : 0);
  }
  function syncDock() {
    if (state.settings.modernDesign && measuredDock?.isConnected) return;
    const next = state.settings.modernDesign ? document.querySelector('[data-dc-playerbar]') : null;
    if (next === measuredDock) return;
    dockObserver?.disconnect();
    measuredDock = next;
    if (next && typeof ResizeObserver === 'function') {
      if (!dockObserver) dockObserver = new ResizeObserver(entries => {
        if (entries.some(entry => entry.target === measuredDock)) readDockHeight();
      });
      dockObserver.observe(next);
    }
    readDockHeight();
  }

  let trackedHeader = null;
  let headerObserver = null;
  function readHeaderHeight() {
    const anchored = trackedHeader?.isConnected && /^(fixed|sticky)$/.test(getComputedStyle(trackedHeader).position);
    const value = anchored ? Math.ceil(trackedHeader.getBoundingClientRect().height) + 'px' : '';
    if (root.style.getPropertyValue('--dc-header-height') === value) return;
    if (value) root.style.setProperty('--dc-header-height', value);
    else root.style.removeProperty('--dc-header-height');
  }
  function syncHeader() {
    if (state.settings.modernDesign && trackedHeader?.isConnected) return;
    const next = state.settings.modernDesign ? document.querySelector('[data-dc-header]') : null;
    if (next === trackedHeader) return;
    headerObserver?.disconnect();
    trackedHeader = next;
    if (next && typeof ResizeObserver === 'function') {
      if (!headerObserver) headerObserver = new ResizeObserver(readHeaderHeight);
      headerObserver.observe(next);
    }
    readHeaderHeight();
  }
  function readChromeHeights() { readDockHeight(); readHeaderHeight(); }

  // ── Мост в приложение ────────────────────────────────────────────
  function post(type, payload) {
    const msg = { type: type, ...payload };
    try {
      window.webkit?.messageHandlers?.diecloudeBridge?.postMessage(msg);
    } catch (_) {}
    try {
      if (window.chrome && window.chrome.webview) {
        window.chrome.webview.postMessage(msg);
      }
    } catch (_) {}
  }

  // ── Перехват <audio> (включая detached new Audio()) + Now Playing + громкость ──
  const nowPlaying = {
    lastMetaKey: '',
    lastMeta: null,
    lastPost: 0,
    lastPlaying: null,
    applyingMeta: false,
    resolvedArtworks: new Map(),
    artProbe: { url: '', status: 'idle', startedAt: 0 },
    origSetActionHandler: null,
    missingReported: false,
    missingCheckPending: false,
    missingTimer: 0
  };

  const trackedMedias = new Set();
  // A playing element may live outside the DOM. Track it, not every paused preloader.
  // Weak references still let destroy() unsubscribe surviving detached elements on reinjection.
  const mediaUnbind = new WeakMap();
  const boundMediaRefs = new Set();
  const mediaFinalizer = new FinalizationRegistry(ref => boundMediaRefs.delete(ref));
  let mediaDestroyed = false;
  let activeMedia = null;
  let applyingVolume = false;
  let volumeSyncTimer = 0;

  // MediaElementSource cannot be created twice for the same element, even after teardown.
  const eq = window.__diecloudeEqualizer || (window.__diecloudeEqualizer = {
    context: null, graphs: new WeakMap(), elements: new Set()
  });
  const eqFrequencies = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

  function cleanupDetachedMedia() {
    for (const m of Array.from(trackedMedias)) {
      if (!document.contains(m) && m !== activeMedia) {
        trackedMedias.delete(m);
      }
    }
    for (const m of Array.from(eq.elements)) {
      if (!document.contains(m) && m !== activeMedia) {
        eq.elements.delete(m);
      }
    }
  }


  function updateEqualizer() {
    const bands = Array.isArray(state.settings.equalizerBands) ? state.settings.equalizerBands : [];
    for (const media of Array.from(eq.elements)) {
      if (!media || (!document.contains(media) && media !== activeMedia && media.paused)) {
        eq.elements.delete(media);
        continue;
      }
      const graph = eq.graphs.get(media);
      if (!graph) continue;
      if (graph.compressor) {
        graph.compressor.threshold.value = state.settings.equalizerNormalization ? -24 : 0;
        graph.compressor.ratio.value = state.settings.equalizerNormalization ? 4 : 1;
      }
      graph.filters.forEach((filter, index) => {
        const value = Number(bands[index]);
        filter.gain.value = state.settings.equalizerEnabled && Number.isFinite(value)
          ? Math.max(-12, Math.min(12, value)) : 0;
      });
    }
  }

  function attachEqualizer(media) {
    if (eq.graphs.has(media)) {
      eq.elements.add(media);
      updateEqualizer();
      return;
    }
    if (!state.settings.equalizerEnabled && !state.settings.equalizerNormalization) return;
    try {
      if (!media.crossOrigin && !media.src && !media.currentSrc) {
        media.crossOrigin = 'anonymous';
      }
    } catch (_) {}
    try {
      const Context = window.AudioContext || window.webkitAudioContext;
      if (!Context) return;
      if (!eq.context) {
        eq.context = new Context();
        eq.context.addEventListener('statechange', () => {
          if (eq.context && eq.context.state === 'suspended') {
            const active = window.__diecloude?._activeMediaForEqualizer?.();
            if (active && !active.paused) {
              eq.context.resume().catch(() => {});
            }
          }
        });
      }
      if (eq.context.state === 'suspended') {
        eq.context.resume().catch(() => {});
      }
      const compressor = eq.context.createDynamicsCompressor();
      compressor.threshold.value = state.settings.equalizerNormalization ? -24 : 0;
      compressor.knee.value = 18;
      compressor.ratio.value = state.settings.equalizerNormalization ? 4 : 1;
      compressor.attack.value = 0.003;
      compressor.release.value = 0.25;
      const filters = eqFrequencies.map(frequency => {
        const filter = eq.context.createBiquadFilter();
        filter.type = 'peaking';
        filter.frequency.value = frequency;
        filter.Q.value = 1;
        return filter;
      });
      for (let i = 0; i < filters.length - 1; i++) filters[i].connect(filters[i + 1]);
      filters[filters.length - 1].connect(compressor);
      compressor.connect(eq.context.destination);
      const source = eq.context.createMediaElementSource(media);
      source.connect(filters[0]);
      eq.graphs.set(media, { source, filters, compressor });
      eq.elements.add(media);
      updateEqualizer();
    } catch (error) {
      console.warn('DieCloude equalizer unavailable:', error);
    }
  }

  function resumeEqualizer() {
    if (eq.context && eq.context.state === 'suspended') {
      eq.context.resume().catch(() => {});
    }
  }

  function applyStoredVolumeToMedia(media) {
    if (!media) return;
    applyingVolume = true;
    try {
      if (typeof state.settings.volume === 'number' && Number.isFinite(state.settings.volume)) {
        const target = Math.max(0, Math.min(1, state.settings.volume));
        if (Math.abs(media.volume - target) > 0.005) {
          media.volume = target;
        }
      }
      if (typeof state.settings.isMuted === 'boolean' && media.muted !== state.settings.isMuted) {
        media.muted = state.settings.isMuted;
      }
    } catch (_) {}
    applyingVolume = false;
  }

  function audioElements(scope = document) {
    if (scope instanceof Element && scope.tagName === 'AUDIO') return [scope];
    return Array.from(scope.querySelectorAll?.('audio') ?? []);
  }

  function getActiveMedia() {
    if (activeMedia && !activeMedia.paused) return activeMedia;
    for (const m of trackedMedias) {
      if (!m.paused) { activeMedia = m; return m; }
    }
    for (const a of audioElements(document)) {
      hookSingleAudio(a);
      if (!a.paused) { activeMedia = a; return a; }
    }
    return activeMedia || audioElements(document)[0] || Array.from(trackedMedias)[0] || null;
  }

  function syncWebMediaSessionState(playing, position, duration, playbackRate) {
    if (!('mediaSession' in navigator)) return;
    try {
      navigator.mediaSession.playbackState = playing ? 'playing' : 'paused';
      if (typeof navigator.mediaSession.setPositionState === 'function' && isFinite(duration) && duration > 0) {
        const safePos = Math.max(0, Math.min(isFinite(position) ? position : 0, duration));
        const rate = playing && isFinite(playbackRate) && playbackRate > 0 ? playbackRate : 0;
        navigator.mediaSession.setPositionState({ duration, playbackRate: rate, position: safePos });
      }
    } catch (_) {}
  }

  function postState(a) {
    if (!a) return;
    const playing = !a.paused && !a.ended;
    const now = performance.now();
    if (now - nowPlaying.lastPost < 900 && !a.paused && nowPlaying.lastPlaying === playing) return;
    nowPlaying.lastPost = now;
    nowPlaying.lastPlaying = playing;
    const position = a.currentTime || 0;
    const duration = isFinite(a.duration) ? a.duration : 0;
    syncWebMediaSessionState(playing, position, duration, a.playbackRate || 1);
    post('state', { playing, position, duration });
    maybePostMeta();
  }

  function extractArtUrl(el) {
    if (!el) return '';
    if (el.tagName === 'IMG') {
      const s = el.currentSrc || el.src || '';
      return s && !s.startsWith('data:image/gif') ? s : '';
    }
    const sources = [];
    if (el.style && el.style.backgroundImage) sources.push(el.style.backgroundImage);
    const attrStyle = el.getAttribute && el.getAttribute('style');
    if (attrStyle) sources.push(attrStyle);
    try {
      const comp = window.getComputedStyle(el).backgroundImage;
      if (comp && comp !== 'none') sources.push(comp);
    } catch (_) {}
    for (const raw of sources) {
      const m = String(raw).match(/url\(["']?([^"')]+)["']?\)/i);
      if (m && m[1] && m[1] !== 'none' && !m[1].startsWith('data:image/gif')) {
        return m[1];
      }
    }
    const img = el.querySelector && el.querySelector('img');
    if (img) {
      const s = img.currentSrc || img.src || '';
      if (s && !s.startsWith('data:image/gif')) return s;
    }
    return '';
  }

  function readMeta() {
    let rawTitle = '';
    const titleLink = document.querySelector('.playbackSoundBadge__titleLink');
    if (titleLink) {
      rawTitle = titleLink.getAttribute('title') || '';
      if (!rawTitle) {
        const span = titleLink.querySelector('span:not(.sc-visuallyhidden)') || titleLink.querySelector('span');
        rawTitle = span?.textContent || titleLink.textContent || '';
      }
    }
    if (!rawTitle) {
      const titleEl = document.querySelector('.playbackSoundBadge__title');
      rawTitle = titleEl?.getAttribute('title') || titleEl?.textContent || '';
    }

    const clean = value => {
      let s = String(value || '').replace(/^current\s*track\s*:\s*/i, '').replace(/\s+/g, ' ').trim();
      const half = Math.floor(s.length / 2);
      if (half > 2 && s.slice(0, half) === s.slice(half)) {
        s = s.slice(0, half);
      }
      return s;
    };

    const title = clean(rawTitle);

    let rawArtist = '';
    const artistLink = document.querySelector('.playbackSoundBadge__lightLink, .playbackSoundBadge__artist');
    if (artistLink) {
      rawArtist = artistLink.getAttribute('title') || artistLink.textContent || '';
    }
    const artist = clean(rawArtist);

    const artSelectors = [
      '.playbackSoundBadge__avatar .image__full',
      '.playbackSoundBadge__avatar .sc-artwork',
      '.playbackSoundBadge__avatar [style*="background"]',
      '.playbackSoundBadge__avatar img',
      '.playbackSoundBadge__avatar',
      '.listenArtworkWrapper .sc-artwork',
      '.listenArtworkWrapper img'
    ];
    let artworkFallback = '';
    for (const sel of artSelectors) {
      const el = document.querySelector(sel);
      const found = extractArtUrl(el);
      if (found) {
        artworkFallback = found;
        break;
      }
    }
    const artwork = artworkFallback ? artworkFallback.replace(/t\d+x\d+/, 't500x500') : '';

    let trackURL = '';
    try {
      if (titleLink?.href) {
        const url = new URL(titleLink.href);
        if ((url.protocol === 'https:' || url.protocol === 'http:') &&
            (url.hostname === 'soundcloud.com' || url.hostname.endsWith('.soundcloud.com')) &&
            !url.username && !url.password) trackURL = url.href;
      }
    } catch (_) {}
    return { title, artist, artwork, artworkFallback, trackURL };
  }

  function upgradeArtworkURL(url) {
    if (!url || typeof url !== 'string' || url.startsWith('data:')) return url || '';
    return url
      .replace(/t\d+x\d+/, 't500x500')
      .replace(/-large(?=\.[a-z0-9]+(?:[?#]|$))/i, '-t500x500');
  }

  function applyMediaMetadata(title, artist, artSrc) {
    if (!('mediaSession' in navigator) || typeof MediaMetadata === 'undefined' || !title) return;
    const artwork = artSrc ? [{ src: artSrc, sizes: '500x500' }] : [];
    nowPlaying.applyingMeta = true;
    try {
      navigator.mediaSession.metadata = new MediaMetadata({
        title,
        artist: artist || 'SoundCloud',
        artwork
      });
    } catch (_) {
    } finally {
      nowPlaying.applyingMeta = false;
    }
  }

  function rememberResolvedArtwork(sourceURL, dataURL) {
    if (!sourceURL || !dataURL) return;
    if (nowPlaying.resolvedArtworks.size >= 60 && !nowPlaying.resolvedArtworks.has(sourceURL)) {
      const oldestKey = nowPlaying.resolvedArtworks.keys().next().value;
      if (oldestKey !== undefined) nowPlaying.resolvedArtworks.delete(oldestKey);
    }
    nowPlaying.resolvedArtworks.set(sourceURL, dataURL);
  }

  function applyResolvedArtworkForCurrentTrack(sourceURL, dataURL) {
    const meta = nowPlaying.lastMeta;
    if (!meta || !meta.title) return;
    const expected = meta.artwork || meta.artworkFallback;
    if (expected && sourceURL === expected) {
      applyMediaMetadata(meta.title, meta.artist, dataURL);
    }
  }

  function startArtworkProbe(url) {
    if (!url || url.startsWith('data:') || nowPlaying.resolvedArtworks.has(url)) {
      nowPlaying.artProbe = { url, status: 'ok', startedAt: Date.now() };
      return;
    }
    const startedAt = Date.now();
    nowPlaying.artProbe = { url, status: 'loading', startedAt };
    try {
      const img = new Image();
      img.onload = () => {
        if (nowPlaying.artProbe.url !== url) return;
        nowPlaying.artProbe.status = img.naturalWidth > 0 ? 'ok' : 'error';
        if (nowPlaying.artProbe.status === 'error' && nowPlaying.resolvedArtworks.has(url)) {
          applyResolvedArtworkForCurrentTrack(url, nowPlaying.resolvedArtworks.get(url));
        }
      };
      img.onerror = () => {
        if (nowPlaying.artProbe.url !== url) return;
        nowPlaying.artProbe.status = 'error';
        if (nowPlaying.resolvedArtworks.has(url)) {
          applyResolvedArtworkForCurrentTrack(url, nowPlaying.resolvedArtworks.get(url));
        }
      };
      img.src = url;
    } catch (_) {
      nowPlaying.artProbe.status = 'error';
    }
  }

  function syncWebMediaSessionMeta(meta) {
    if (!meta || !meta.title) return;
    nowPlaying.lastMeta = meta;
    const primary = meta.artwork || meta.artworkFallback || '';
    const cachedData = primary ? nowPlaying.resolvedArtworks.get(primary) : '';
    applyMediaMetadata(meta.title, meta.artist, cachedData || primary);
    if (primary && !cachedData) startArtworkProbe(primary);
  }

  // ── Управление MediaSession: блокировка перемотки 15с и синхронизация с Alcove/SMTC ──
  function setupMediaSession() {
    try {
      if (!('mediaSession' in navigator)) return;

      const invokeAction = (name, fn) => {
        post('mediaAction', { action: name });
        try { if (typeof fn === 'function') fn(); } catch (_) {}
      };

      const callOrigSet = (session, action, handler) => {
        const fn = nowPlaying.origSetActionHandler;
        if (typeof fn === 'function') {
          try { fn.call(session, action, handler); } catch (_) {}
        }
      };

      if (!window.__dcMediaSessionPatched) {
        window.__dcMediaSessionPatched = true;

        if (typeof MediaSession !== 'undefined' && MediaSession.prototype) {
          const proto = MediaSession.prototype;
          if (typeof proto.setActionHandler === 'function') {
            const origSet = proto.setActionHandler;
            nowPlaying.origSetActionHandler = origSet;
            const wrappedSet = function (action, handler) {
              if (action === 'seekbackward' || action === 'seekforward' || action === 'stop') {
                try { return origSet.call(this, action, null); } catch (_) { return; }
              }
              if (action === 'previoustrack') {
                if (typeof handler === 'function') state._scPrev = handler;
                return origSet.call(this, 'previoustrack', () => invokeAction('previous', () => state.prev()));
              }
              if (action === 'nexttrack') {
                if (typeof handler === 'function') state._scNext = handler;
                return origSet.call(this, 'nexttrack', () => invokeAction('next', () => state.next()));
              }
              if (action === 'play') {
                return origSet.call(this, 'play', () => invokeAction('play', () => state.play()));
              }
              if (action === 'pause') {
                return origSet.call(this, 'pause', () => invokeAction('pause', () => state.pause()));
              }
              if (action === 'seekto') {
                return origSet.call(this, 'seekto', details => {
                  if (details && isFinite(details.seekTime)) {
                    invokeAction('seekto', () => state.seek(details.seekTime));
                  }
                });
              }
              return origSet.call(this, action, handler);
            };
            try {
              Object.defineProperty(proto, 'setActionHandler', {
                value: wrappedSet,
                configurable: false,
                writable: false,
                enumerable: true
              });
            } catch (_) {
              navigator.mediaSession.setActionHandler = wrappedSet;
            }
          }

          const origMetaDesc = Object.getOwnPropertyDescriptor(proto, 'metadata');
          if (origMetaDesc && typeof origMetaDesc.set === 'function' && origMetaDesc.configurable) {
            try {
              Object.defineProperty(proto, 'metadata', {
                get() { return origMetaDesc.get ? origMetaDesc.get.call(this) : null; },
                set(val) {
                  if (nowPlaying.applyingMeta) {
                    origMetaDesc.set.call(this, val);
                    return;
                  }
                  const cleanMeta = nowPlaying.lastMeta;
                  if (cleanMeta && cleanMeta.title) {
                    const fallbackArt = Array.isArray(val?.artwork) && val.artwork[0]?.src
                      ? upgradeArtworkURL(val.artwork[0].src) : '';
                    const primary = cleanMeta.artwork || cleanMeta.artworkFallback || fallbackArt;
                    const artSrc = (primary && nowPlaying.resolvedArtworks.get(primary)) || primary;
                    const artwork = artSrc ? [{ src: artSrc, sizes: '500x500' }] : [];
                    try {
                      origMetaDesc.set.call(this, new MediaMetadata({
                        title: cleanMeta.title,
                        artist: cleanMeta.artist || 'SoundCloud',
                        artwork
                      }));
                    } catch (_) {
                      origMetaDesc.set.call(this, val);
                    }
                    return;
                  }
                  if (val && typeof val === 'object' && Array.isArray(val.artwork) && val.artwork.length) {
                    try {
                      const upgraded = val.artwork.map(item => item && item.src
                        ? { src: upgradeArtworkURL(item.src), sizes: item.sizes || '500x500' }
                        : item);
                      origMetaDesc.set.call(this, new MediaMetadata({
                        title: val.title || '',
                        artist: val.artist || '',
                        album: val.album || '',
                        artwork: upgraded
                      }));
                      return;
                    } catch (_) {}
                  }
                  origMetaDesc.set.call(this, val);
                },
                configurable: false,
                enumerable: origMetaDesc.enumerable !== false
              });
            } catch (_) {}
          }
        } else if (typeof navigator.mediaSession.setActionHandler === 'function') {
          const origSet = navigator.mediaSession.setActionHandler.bind(navigator.mediaSession);
          nowPlaying.origSetActionHandler = origSet;
        }
      }

      const session = navigator.mediaSession;
      callOrigSet(session, 'seekbackward', null);
      callOrigSet(session, 'seekforward', null);
      callOrigSet(session, 'stop', null);
      callOrigSet(session, 'previoustrack', () => invokeAction('previous', () => state.prev()));
      callOrigSet(session, 'nexttrack', () => invokeAction('next', () => state.next()));
      callOrigSet(session, 'play', () => invokeAction('play', () => state.play()));
      callOrigSet(session, 'pause', () => invokeAction('pause', () => state.pause()));
      callOrigSet(session, 'seekto', details => {
        if (details && isFinite(details.seekTime)) {
          invokeAction('seekto', () => state.seek(details.seekTime));
        }
      });
    } catch (_) {}
  }
  setupMediaSession();

  function maybePostMeta() {
    if (mediaDestroyed) return;
    const meta = readMeta();
    if (meta.artwork) meta.artwork = upgradeArtworkURL(meta.artwork);
    const key = meta.title + '|' + meta.artist + '|' + meta.artwork + '|' + meta.artworkFallback + '|' + meta.trackURL;
    if (!meta.title || key === nowPlaying.lastMetaKey) return;
    nowPlaying.lastMetaKey = key;
    post('meta', meta);
    setupMediaSession();
    syncWebMediaSessionMeta(meta);
  }

  function hookSingleAudio(a) {
    if (!a) return;
    try { if (!a.crossOrigin && !a.src && !a.currentSrc) a.crossOrigin = 'anonymous'; } catch (_) {}
    if (a.isConnected || a === activeMedia || !a.paused) trackedMedias.add(a);
    if (mediaUnbind.has(a) || mediaDestroyed) return;
    applyStoredVolumeToMedia(a);

    const onPlay = () => {
      trackedMedias.add(a);
      attachEqualizer(a);
      resumeEqualizer();
      activeMedia = a;
      applyStoredVolumeToMedia(a);
      nowPlaying.lastPost = 0;
      postState(a);
      maybePostMeta();
      setTimeout(maybePostMeta, 250);
      setupMediaSession();
    };
    const onPause = () => { if (!activeMedia || activeMedia === a) { nowPlaying.lastPost = 0; postState(a); } };
    const onTime = () => { if (!activeMedia || activeMedia === a) postState(a); };
    const onLoaded = () => {
      activeMedia = a;
      applyStoredVolumeToMedia(a);
      nowPlaying.lastPost = 0;
      postState(a);
      maybePostMeta();
      setTimeout(maybePostMeta, 250);
    };
    const onEnded = () => postState(a);
    const onVolumeChange = () => {
      if (applyingVolume) return;
      state.settings.volume = a.volume;
      state.settings.isMuted = a.muted;
      persistVolumeLocal(a.volume, a.muted);
      clearTimeout(volumeSyncTimer);
      volumeSyncTimer = setTimeout(() => {
        post('volume', { volume: a.volume, muted: a.muted });
      }, 120);
    };

    a.addEventListener('play', onPlay);
    a.addEventListener('pause', onPause);
    a.addEventListener('timeupdate', onTime);
    a.addEventListener('loadedmetadata', onLoaded);
    a.addEventListener('ended', onEnded);
    a.addEventListener('volumechange', onVolumeChange);

    const ref = new WeakRef(a);
    boundMediaRefs.add(ref);
    mediaFinalizer.register(a, ref, ref);
    mediaUnbind.set(a, () => {
      a.removeEventListener('play', onPlay);
      a.removeEventListener('pause', onPause);
      a.removeEventListener('timeupdate', onTime);
      a.removeEventListener('loadedmetadata', onLoaded);
      a.removeEventListener('ended', onEnded);
      a.removeEventListener('volumechange', onVolumeChange);
    });

    postState(a);
    maybePostMeta();
  }

  function hookAudio(scope = document) {
    for (const a of audioElements(scope)) {
      hookSingleAudio(a);
    }
  }

  // Одноразовый глобальный перехват HTMLMediaElement, new Audio(), createElement('audio'), и src
  if (!window.__diecloudeAudioPatched) {
    window.__diecloudeAudioPatched = true;
    const origPlay = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function (...args) {
      try {
        if (!this.crossOrigin) this.crossOrigin = 'anonymous';
        const eng = window.__diecloude;
        if (eng && typeof eng._onMediaPlay === 'function') eng._onMediaPlay(this);
      } catch (_) {}
      return origPlay.apply(this, args);
    };

    const OrigAudio = window.Audio;
    if (OrigAudio) {
      window.Audio = function (...args) {
        const inst = new OrigAudio();
        try {
          inst.crossOrigin = 'anonymous';
          if (args.length) inst.src = args[0];
          const eng = window.__diecloude;
          if (eng && typeof eng._onAudioCreated === 'function') eng._onAudioCreated(inst);
        } catch (_) {}
        return inst;
      };
      window.Audio.prototype = OrigAudio.prototype;
    }

    const origCreateElement = Document.prototype.createElement;
    Document.prototype.createElement = function (tagName, options) {
      const el = origCreateElement.call(this, tagName, options);
      if (typeof tagName === 'string' && tagName.toLowerCase() === 'audio') {
        try {
          el.crossOrigin = 'anonymous';
          const eng = window.__diecloude;
          if (eng && typeof eng._onAudioCreated === 'function') eng._onAudioCreated(el);
        } catch (_) {}
      }
      return el;
    };

    const srcDescriptor = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
    if (srcDescriptor && srcDescriptor.set) {
      const origSrcSet = srcDescriptor.set;
      Object.defineProperty(HTMLMediaElement.prototype, 'src', {
        ...srcDescriptor,
        set(value) {
          try {
            if (!this.crossOrigin) this.crossOrigin = 'anonymous';
          } catch (_) {}
          return origSrcSet.call(this, value);
        }
      });
    }

    const origSetAttribute = Element.prototype.setAttribute;
    Element.prototype.setAttribute = function (name, value) {
      if (this instanceof HTMLMediaElement && typeof name === 'string' && name.toLowerCase() === 'src') {
        try {
          if (!this.crossOrigin) this.crossOrigin = 'anonymous';
        } catch (_) {}
      }
      return origSetAttribute.call(this, name, value);
    };
  }

  state._activeMediaForEqualizer = () => mediaDestroyed ? null : getActiveMedia();
  state._onMediaPlay = (media) => {
    hookSingleAudio(media);
    attachEqualizer(media);
    resumeEqualizer();
    activeMedia = media;
    applyStoredVolumeToMedia(media);
  };
  state._onAudioCreated = (media) => {
    hookSingleAudio(media);
  };

  // ── Горячие клавиши в DOM (capture-фаза для Space и Esc) ──────────
  function isEditableTarget(el) {
    if (!el || !(el instanceof Element)) return false;
    const t = el.tagName;
    if (t === 'INPUT' || t === 'TEXTAREA' || t === 'SELECT') return true;
    if (el.isContentEditable) return true;
    const role = (el.getAttribute('role') || '').toLowerCase();
    if (role === 'textbox' || role === 'searchbox' || role === 'combobox') return true;
    return Boolean(el.closest('input, textarea, [contenteditable="true"], [role="searchbox"], [role="combobox"]'));
  }

  // Local player commands only. Every action is resolved again against the
  // current dock at activation, so a replaced/disabled control cannot be used.
  const nativeControls = {
    play: '.playControls__play, button.playControl',
    prev: '.skipControl__previous, .playControls__prev, .playControls__previous, .skipControls__previous, button[title*="prev" i], button[aria-label*="previous" i], button[aria-label*="предыдущ" i]',
    next: '.skipControl__next, .playControls__next, .skipControls__next, button[title*="next" i], button[aria-label*="next" i], button[aria-label*="следующ" i]',
    mute: '.volume__button',
    like: '.sc-button-like, .playbackSoundBadge__like'
  };
  const commands = [
    ['play', 'Воспроизвести / пауза', 'play pause playback продолжить стоп'],
    ['prev', 'Предыдущий трек', 'previous back назад'],
    ['next', 'Следующий трек', 'next forward вперёд'],
    ['louder', 'Увеличить громкость на 10%', 'vol volume up громче звук'],
    ['quieter', 'Уменьшить громкость на 10%', 'vol volume down тише звук'],
    ['mute', 'Выключить / включить звук', 'mute unmute volume громкость без звука'],
    ['like', 'Поставить / снять отметку «Нравится»', 'like unlike heart лайк избранное']
  ];

  let commandPalette = null;
  const normalizeCommand = text => text.normalize('NFKC').toLowerCase().replace(/ё/g, 'е');
  function isCommandControl(node) {
    if (!(node instanceof HTMLElement) || !node.isConnected || !node.getClientRects().length) return false;
    if (node.closest('[hidden], [inert], [aria-hidden="true"], [aria-disabled="true"], .m-disabled') ||
        node.matches(':disabled, .disabled')) return false;
    const style = getComputedStyle(node);
    return style.visibility === 'visible' && style.pointerEvents !== 'none' && style.opacity !== '0' &&
      node.matches('button, a, [role="button"], input[type="button"]');
  }

  function resolveCommands() {
    const dock = Array.from(document.querySelectorAll(selectors.player)).find(node =>
      !node.parentElement?.closest(selectors.player) && node.getClientRects().length &&
      getComputedStyle(node).visibility === 'visible' && !node.closest('[hidden], [inert], [aria-hidden="true"]'));
    if (!dock) return new Map();
    const checked = new Map();
    for (const [id, selector] of Object.entries(nativeControls)) {
      const node = Array.from(dock.querySelectorAll(selector)).find(isCommandControl);
      if (node) checked.set(id, node);
    }
    if (!checked.has('play')) {
      const node = Array.from(dock.querySelectorAll('button[aria-label]')).find(el =>
        /play current|pause current|воспроизвед|пауз/i.test(el.getAttribute('aria-label') || '') && isCommandControl(el));
      if (node) checked.set('play', node);
    }
    if (checked.has('mute')) {
      const media = getActiveMedia();
      // A preloader without a source is not a volume target. Muting is still
      // allowed through the real volume button when the site owns audio state.
      if (media && (media.currentSrc || media.srcObject || media.readyState > 0)) {
        checked.set('louder', media);
        checked.set('quieter', media);
      }
    }
    return checked;
  }

  function commandNode(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text) node.textContent = text;
    return node;
  }

  function fillCommands(status) {
    const { input, list, message } = commandPalette;
    const terms = normalizeCommand(input.value).trim().split(/\s+/).filter(Boolean);
    const available = resolveCommands();
    const matches = commands.filter(([id, label, termsText]) =>
      available.has(id) && terms.every(term => normalizeCommand(label + ' ' + termsText).includes(term)));
    list.replaceChildren(...matches.map(([id, title]) => {
      const item = commandNode('li');
      const button = commandNode('button', null, title);
      button.type = 'button';
      button.dataset.dcAction = id;
      item.append(button);
      return item;
    }));
    message.textContent = status || (!available.size ? 'Плеер пока недоступен. Откройте трек и попробуйте снова.'
      : !matches.length ? 'Нет подходящих команд.' : '');
  }

  function executeCommand(id) {
    const control = resolveCommands().get(id);
    if (!control) {
      commandPalette.input.focus({ preventScroll: true });
      fillCommands('Команда больше недоступна.');
      return;
    }
    // Close the modal before invoking the site control so the underlying
    // page is not inert, and restore the user's previous keyboard focus.
    closeCommands();
    if (id === 'louder' || id === 'quieter') {
      state.setVolume(control.volume + (id === 'louder' ? 0.10 : -0.10));
      return;
    }
    control.click();
    if (id === 'next' || id === 'prev') {
      setTimeout(maybePostMeta, 180);
      setTimeout(maybePostMeta, 600);
    }
  }

  function createCommandPalette() {
    const dialog = commandNode('dialog');
    if (typeof dialog.showModal !== 'function') return null;
    dialog.id = 'dc-player-commands';
    dialog.setAttribute('aria-labelledby', 'dc-cmd-title');
    dialog.setAttribute('aria-describedby', 'dc-cmd-hint');
    const heading = commandNode('div', 'dc-cmd-heading');
    const title = commandNode('h2', null, 'Команды плеера');
    title.id = 'dc-cmd-title';
    const close = commandNode('button', 'dc-cmd-close', '×');
    close.type = 'button';
    close.setAttribute('aria-label', 'Закрыть команды плеера');
    heading.append(title, close);

    const label = commandNode('label', null, 'Фильтр команд');
    label.htmlFor = 'dc-cmd-filter';
    const input = commandNode('input');
    input.id = label.htmlFor;
    input.type = 'search';
    input.placeholder = 'Например, «пауза»';
    input.autocomplete = 'off';
    input.spellcheck = false;
    input.autofocus = true;

    const list = commandNode('ul', 'dc-cmd-results');
    list.setAttribute('aria-label', 'Доступные команды');
    const message = commandNode('p', 'dc-cmd-status');
    message.setAttribute('role', 'status');
    const hint = commandNode('p', 'dc-cmd-hint', '↑ ↓ Выбрать · Enter Выполнить · Esc Закрыть');
    hint.id = 'dc-cmd-hint';
    dialog.append(heading, label, input, list, message, hint);

    close.addEventListener('click', closeCommands);
    input.addEventListener('input', () => fillCommands());
    dialog.addEventListener('cancel', event => {
      event.preventDefault();
      closeCommands();
    });
    dialog.addEventListener('click', event => {
      const button = event.target.closest?.('button[data-dc-action]');
      if (button && list.contains(button)) executeCommand(button.dataset.dcAction);
      else if (event.target === dialog) {
        const box = dialog.getBoundingClientRect();
        if (event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom) closeCommands();
      }
    });
    dialog.addEventListener('keydown', event => {
      if (event.isComposing || event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey) return;
      const buttons = Array.from(list.querySelectorAll('button'));
      const index = buttons.indexOf(document.activeElement);
      if (event.key === 'Tab') {
        const ring = [input, ...buttons, close];
        const current = ring.indexOf(document.activeElement);
        ring[(current + (event.shiftKey ? ring.length - 1 : 1)) % ring.length].focus();
      } else if (!event.shiftKey && buttons.length && (event.key === 'ArrowDown' || event.key === 'ArrowUp')) {
        const next = event.key === 'ArrowDown' ? (index + 1) % buttons.length
          : (index < 1 ? buttons.length - 1 : index - 1);
        buttons[next].focus();
      } else if (!event.shiftKey && !event.repeat && event.key === 'Enter' && document.activeElement === input) {
        if (buttons.length) executeCommand(buttons[0].dataset.dcAction);
      } else return;
      event.preventDefault();
      event.stopPropagation();
    });
    document.body.append(dialog);
    return { dialog, input, list, message, restoreFocus: null };
  }

  function closeCommands() {
    if (!commandPalette?.dialog.open) return false;
    const { dialog, restoreFocus } = commandPalette;
    commandPalette.restoreFocus = null;
    dialog.close();
    if (restoreFocus instanceof HTMLElement && restoreFocus.isConnected) restoreFocus.focus({ preventScroll: true });
    return true;
  }

  state.openCommands = () => {
    if (mediaDestroyed || !document.body) return false;
    if (commandPalette && !commandPalette.dialog.isConnected) commandPalette = null;
    if (commandPalette?.dialog.open) return true;
    // Don't stack over an existing site modal or take its keyboard focus.
    if (Array.from(document.querySelectorAll('dialog[open], [role="dialog"][aria-modal="true"]')).some(node =>
      node !== commandPalette?.dialog && node.getClientRects().length)) return false;
    commandPalette ||= createCommandPalette();
    if (!commandPalette) return false;
    commandPalette.restoreFocus = document.activeElement;
    commandPalette.input.value = '';
    fillCommands();
    try { commandPalette.dialog.showModal(); } catch (_) { commandPalette.restoreFocus = null; return false; }
    commandPalette.input.focus({ preventScroll: true });
    return true;
  };
  state.closeCommands = closeCommands;

  const onKeyDown = (e) => {
    if (e.defaultPrevented || e.isComposing) return;
    if (e.shiftKey && (e.metaKey !== e.ctrlKey) && !e.altKey && (e.code === 'KeyP' || e.key.toLowerCase() === 'p')) {
      if (!e.repeat && state.openCommands()) { e.preventDefault(); e.stopPropagation(); }
      return;
    }
    if (commandPalette?.dialog.open && commandPalette.dialog.isConnected) {
      if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closeCommands(); }
      return;
    }
    if (e.key === 'Escape') {
      post('escape', {});
      if (isEditableTarget(e.target) && typeof e.target.blur === 'function') {
        e.target.blur();
      }
      return;
    }
    if (e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return;
    if (e.key === 'F7' || e.code === 'F7' || e.key === 'MediaTrackPrevious') {
      if (isEditableTarget(e.target) || isEditableTarget(document.activeElement)) return;
      e.preventDefault();
      e.stopPropagation();
      state.prev();
      return;
    }
    if (e.key === 'F8' || e.code === 'F8' || e.key === 'MediaPlayPause') {
      if (isEditableTarget(e.target) || isEditableTarget(document.activeElement)) return;
      e.preventDefault();
      e.stopPropagation();
      state.togglePlay();
      return;
    }
    if (e.key === 'F9' || e.code === 'F9' || e.key === 'MediaTrackNext') {
      if (isEditableTarget(e.target) || isEditableTarget(document.activeElement)) return;
      e.preventDefault();
      e.stopPropagation();
      state.next();
      return;
    }
    if (e.code === 'Space' || e.key === ' ') {
      if (isEditableTarget(e.target) || isEditableTarget(document.activeElement)) return;
      // Let Space activate a focused web control. Only the unoccupied page uses
      // the global transport shortcut. Keep native tab/keyboard focus in place.
      const interactive = 'a[href],button,summary,[role="button"],[role="menuitem"],[role="checkbox"],[role="switch"],[role="slider"],[role="radio"],[role="tab"],[role="dialog"]';
      if (e.target?.closest?.(interactive) || document.activeElement?.closest?.(interactive)) return;
      e.preventDefault();
      e.stopPropagation();
      state.togglePlay();
    }
  };
  window.addEventListener('keydown', onKeyDown, true);

  // ── Диагностика панели плеера ────────────────────────────────────
  function reportPlayerPresence() {
    const found = Boolean(
      document.querySelector('[data-dc-playerbar], [data-dc-player], section.playControls, div.playControls:not([class*="playControls__"])')
    );
    if (found) {
      if (nowPlaying.missingReported) {
        nowPlaying.missingReported = false;
        post('playerFound', {});
      }
      return;
    }
    if (nowPlaying.missingReported || nowPlaying.missingCheckPending) return;
    nowPlaying.missingCheckPending = true;
    nowPlaying.missingTimer = setTimeout(() => {
      nowPlaying.missingCheckPending = false;
      const stillMissing = !document.querySelector('[data-dc-playerbar], [data-dc-player], section.playControls, div.playControls:not([class*="playControls__"])');
      if (stillMissing && !nowPlaying.missingReported) {
        nowPlaying.missingReported = true;
        post('playerMissing', {});
      }
    }, 5000);
  }

  function refresh(scope = document) {
    tag(scope);
    removeAds(scope);
    removePromotedCards(scope);
    skipAudioAds(scope);
    hookAudio(scope);
    if (scope === document) {
      applyClasses();
      syncDock();
      syncHeader();
      maybePostMeta();
      reportPlayerPresence();
    }
  }

  const metaRegion = '.playbackSoundBadge,.playControls__soundBadge,.listenArtworkWrapper';
  let metaDirty = false;
  function schedule(nodes) {
    for (const n of nodes) if (n instanceof Element) state.pendingNodes.add(n);
    if (state.timer) return;
    state.timer = setTimeout(() => {
      state.timer = 0;
      const batch = state.pendingNodes;
      state.pendingNodes = new Set();
      for (const n of batch) {
        if (!n.isConnected) continue;
        // The observer often sees both a wrapper and its children in one burst.
        // Scan the connected ancestor only; never retain removed media/list nodes.
        let a = n.parentElement;
        while (a && !batch.has(a)) a = a.parentElement;
        if (a) continue;
        if (!metaDirty && (n.matches(metaRegion) || (n.firstElementChild && n.querySelector(metaRegion)))) metaDirty = true;
        tag(n);
        removeAds(n);
        removePromotedCards(n);
        skipAudioAds(n);
        hookAudio(n);
      }
      cleanupDetachedMedia();
      syncDock();
      syncHeader();
      if (metaDirty) {
        metaDirty = false;
        maybePostMeta();
      }
    }, 140);
  }

  // ── Публичный API window.__diecloude ─────────────────────────────
  const visualKeys = new Set(['appearance','accent','accentHex','modernDesign','theme',
    'artworkHover','roundedCards','focus','adBlock']);
  state.setAll = values => {
    if (!values || typeof values !== 'object') return true;
    const changed = Object.keys(values).filter(k => {
      const a = state.settings[k], b = values[k];
      return Array.isArray(a) && Array.isArray(b) ? a.length !== b.length || a.some((v,i) => v !== b[i]) : a !== b;
    });
    if (!changed.length) return true;
    Object.assign(state.settings, values);
    if (changed.some(k => k.startsWith('equalizer'))) {
      trackedMedias.forEach(m => { if (!eq.elements.has(m)) attachEqualizer(m); });
      updateEqualizer();
      resumeEqualizer();
    }
    if (changed.includes('volume') || changed.includes('isMuted')) {
      persistVolumeLocal(state.settings.volume, state.settings.isMuted);
      trackedMedias.forEach(m => applyStoredVolumeToMedia(m));
      for (const a of audioElements(document)) applyStoredVolumeToMedia(a);
    }
    if (changed.some(k => visualKeys.has(k))) {
      applyClasses();
      if (changed.includes('modernDesign')) { syncDock(); syncHeader(); }
      if (changed.includes('adBlock') && state.settings.adBlock) {
        removeAds(document);
        removePromotedCards(document);
        skipAudioAds(document);
      }
    }
    return true;
  };
  state.set = (key, value) => state.setAll({ [key]: value });
  state.refresh = () => refresh(document);

  function findPlayControls() {
    return document.querySelector('.playControls, [data-dc-player]') || document;
  }

  function findPlayButton() {
    const scope = findPlayControls();
    return scope.querySelector('.playControls__play, button.playControl')
      || Array.from(scope.querySelectorAll('button[aria-label]'))
        .find(el => /play current|pause current|воспроизвед|пауз/i.test(el.getAttribute('aria-label') || ''));
  }

  function isButtonCurrentlyPlaying(b) {
    if (!b) return false;
    if (b.classList.contains('playing')) return true;
    const label = (b.getAttribute('aria-label') || b.getAttribute('title') || '').toLowerCase();
    return label.includes('pause') || label.includes('пауз');
  }

  function triggerSkip(selectors, scHandler, keyName, keyCode) {
    const scope = findPlayControls();
    const b = scope.querySelector(selectors);
    if (b && !b.disabled && !b.classList.contains('disabled')) {
      try {
        b.click();
        setTimeout(maybePostMeta, 180);
        setTimeout(maybePostMeta, 600);
        return true;
      } catch (_) {}
    }
    if (typeof scHandler === 'function') {
      try {
        scHandler();
        setTimeout(maybePostMeta, 180);
        setTimeout(maybePostMeta, 600);
        return true;
      } catch (_) {}
    }
    try {
      document.dispatchEvent(new KeyboardEvent('keydown', { key: keyName, code: keyName, keyCode, which: keyCode, shiftKey: true, bubbles: true, cancelable: true }));
      setTimeout(maybePostMeta, 180);
      setTimeout(maybePostMeta, 600);
      return true;
    } catch (_) {}
    return false;
  }

  state.play = () => {
    const a = getActiveMedia();
    if (a && !a.paused) return true;
    const b = findPlayButton();
    if (b && !isButtonCurrentlyPlaying(b)) {
      b.click();
      setTimeout(() => { const m = getActiveMedia(); if (m) { nowPlaying.lastPost = 0; postState(m); } }, 60);
      return true;
    }
    if (a && a.paused) { a.play(); return true; }
    return false;
  };

  state.pause = () => {
    const a = getActiveMedia();
    if (a && a.paused) return true;
    const b = findPlayButton();
    if (b && isButtonCurrentlyPlaying(b)) {
      b.click();
      setTimeout(() => { const m = getActiveMedia(); if (m) { nowPlaying.lastPost = 0; postState(m); } }, 60);
      return true;
    }
    if (a && !a.paused) { a.pause(); return true; }
    return false;
  };

  state.togglePlay = () => {
    const b = findPlayButton();
    if (b) {
      b.click();
      setTimeout(() => { const m = getActiveMedia(); if (m) { nowPlaying.lastPost = 0; postState(m); } }, 60);
      return true;
    }
    const a = getActiveMedia();
    if (a) {
      if (a.paused) a.play(); else a.pause();
      return true;
    }
    return false;
  };

  state.next = () => triggerSkip(nativeControls.next, state._scNext, 'ArrowRight', 39);
  state.prev = () => triggerSkip(nativeControls.prev, state._scPrev, 'ArrowLeft', 37);

  state.nextTrack = state.next;
  state.prevTrack = state.prev;

  state.setResolvedArtwork = (sourceURL, dataURL) => {
    rememberResolvedArtwork(sourceURL, dataURL);
    if (!sourceURL || !dataURL || nowPlaying.artProbe.url !== sourceURL) return;
    if (nowPlaying.artProbe.status === 'error') {
      applyResolvedArtworkForCurrentTrack(sourceURL, dataURL);
      return;
    }
    if (nowPlaying.artProbe.status !== 'ok') {
      setTimeout(() => {
        if (nowPlaying.artProbe.url === sourceURL && nowPlaying.artProbe.status !== 'ok') {
          applyResolvedArtworkForCurrentTrack(sourceURL, dataURL);
        }
      }, 350);
    }
  };

  state.seek = seconds => {
    const a = getActiveMedia();
    if (a && isFinite(seconds)) {
      try { a.currentTime = Math.max(0, Math.min(seconds, a.duration || seconds)); postState(a); return true; } catch (_) {}
    }
    return false;
  };

  state.seekBy = delta => {
    const a = getActiveMedia();
    if (a && isFinite(delta)) {
      return state.seek((a.currentTime || 0) + delta);
    }
    return false;
  };

  state.setVolume = vol => {
    const v = Math.max(0, Math.min(1, Number(vol)));
    if (!Number.isFinite(v)) return false;
    state.settings.volume = v;
    if (v > 0 && state.settings.isMuted) state.settings.isMuted = false;
    persistVolumeLocal(v, state.settings.isMuted);
    trackedMedias.forEach(m => applyStoredVolumeToMedia(m));
    for (const a of audioElements(document)) applyStoredVolumeToMedia(a);
    post('volume', { volume: state.settings.volume, muted: state.settings.isMuted });
    return true;
  };

  state.changeVolume = delta => {
    const cur = typeof state.settings.volume === 'number' ? state.settings.volume : 0.8;
    return state.setVolume(cur + Number(delta));
  };

  state.toggleMute = () => {
    state.settings.isMuted = !state.settings.isMuted;
    persistVolumeLocal(state.settings.volume, state.settings.isMuted);
    trackedMedias.forEach(m => applyStoredVolumeToMedia(m));
    for (const a of audioElements(document)) applyStoredVolumeToMedia(a);
    const muteBtn = document.querySelector('.volume__button');
    if (!getActiveMedia() && muteBtn) muteBtn.click();
    post('volume', { volume: state.settings.volume, muted: state.settings.isMuted });
    return state.settings.isMuted;
  };

  state.toggleLike = () => {
    const btn = document.querySelector('.playControls .sc-button-like, .playbackSoundBadge__like');
    if (btn) { btn.click(); return true; }
    return false;
  };

  state.destroy = () => {
    closeCommands();
    commandPalette?.dialog.remove();
    commandPalette = null;
    window.removeEventListener('keydown', onKeyDown, true);
    state.observer?.disconnect();
    if (state.timer) clearTimeout(state.timer);
    if (volumeSyncTimer) clearTimeout(volumeSyncTimer);
    if (state._scrollHandler) {
      window.removeEventListener('scroll', state._scrollHandler);
      state._scrollHandler = null;
    }
    state.timer = 0;
    state.pendingNodes.clear();
    dockObserver?.disconnect();
    headerObserver?.disconnect();
    measuredDock = trackedHeader = null;
    if (systemDark?.removeEventListener) systemDark.removeEventListener('change', applyAppearance);
    else systemDark?.removeListener?.(applyAppearance);
    window.removeEventListener('resize', readChromeHeights);
    root.style.removeProperty('--dc-player-height');
    root.style.removeProperty('--dc-header-height');
    if (nowPlaying.missingTimer) clearTimeout(nowPlaying.missingTimer);
    mediaDestroyed = true;
    for (const ref of boundMediaRefs) {
      const media = ref.deref();
      if (media) mediaUnbind.get(media)?.();
      mediaFinalizer.unregister(ref);
    }
    boundMediaRefs.clear();
    trackedMedias.clear();
    activeMedia = null;
    document.getElementById(STYLE_ID)?.remove();
    try {
      document.querySelectorAll?.('[data-dc-playerbar]').forEach(node => {
        node.removeAttribute('data-dc-playerbar');
        node.removeAttribute('data-dc-player');
      });
    } catch (_) {}
    root.style.removeProperty('--dc-accent');
    root.style.removeProperty('--dc-accent-border');
    root.classList.remove('dc-modern','dc-light','dc-theme','dc-rounded','dc-hover','dc-compact','dc-focus','dc-noads','dc-accent-amber','dc-accent-blue');
  };

  window.__diecloudeThemeEngine = state;
  window.__diecloude = state;

  function boot() {
    root = document.documentElement;
    systemDark = window.matchMedia?.('(prefers-color-scheme: dark)') || null;
    if (systemDark?.addEventListener) systemDark.addEventListener('change', applyAppearance);
    else systemDark?.addListener?.(applyAppearance);
    if (typeof ResizeObserver !== 'function') window.addEventListener('resize', readChromeHeights);
    addStyle();
    const observeTarget = document.body || root;
    state.observer = new MutationObserver(records => {
      const batch = [];
      for (const record of records) {
        if (commandPalette?.dialog.contains(record.target)) continue;
        if (!metaDirty && record.target instanceof Element && record.target.closest(metaRegion)) metaDirty = true;
        for (const node of record.addedNodes) {
          if (node instanceof Element) batch.push(node);
        }
      }
      if (batch.length || metaDirty || (measuredDock && !measuredDock.isConnected) || (trackedHeader && !trackedHeader.isConnected)) schedule(batch);
    });
    if (observeTarget) {
      state.observer.observe(observeTarget, { childList: true, subtree: true });
    }

    // Поддержка бесконечной подгрузки списка треков при достижении конца ленты (без CPU-утечек)
    let scrollTicking = false;
    let lastScrollDispatch = 0;
    state._scrollHandler = (e) => {
      if (e && e.isTrusted === false) return; // Защита от бесконечного цикла синтетических событий
      if (scrollTicking) return;
      scrollTicking = true;
      setTimeout(() => {
        scrollTicking = false;
        const now = Date.now();
        if (now - lastScrollDispatch < 800) return; // Ограничение частоты опроса
        const scrollBottom = window.innerHeight + window.scrollY;
        const totalHeight = Math.max(
          document.body ? document.body.scrollHeight : 0,
          document.documentElement ? document.documentElement.scrollHeight : 0
        );
        if (totalHeight > 0 && totalHeight - scrollBottom < 300) {
          const spinner = document.querySelector('.lazyLoadingList__spinner, [class*="spinner" i]');
          if (spinner && spinner.offsetParent !== null) {
            lastScrollDispatch = now;
            // Мягкий микро-скролл для встроенного IntersectionObserver SoundCloud
            window.scrollBy(0, 1);
            window.scrollBy(0, -1);
          }
        }
      }, 250);
    };
    window.addEventListener('scroll', state._scrollHandler, { passive: true });

    setupMediaSession();
    updateEqualizer();
    refresh(document);
  }

  if (root) {
    boot();
  } else {
    document.addEventListener('DOMContentLoaded', boot, { once: true });
  }
})();
