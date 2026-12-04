(() => {
  if (window.__inletPage) return;
  window.__inletPage = true;
  const SITE = location.hostname.startsWith('music.') ? 'ytmusic' : 'youtube';
  const player = () => document.querySelector('#movie_player');
  const text = (o) => (o && (o.runs ? o.runs.map((r) => r.text).join('') : o.simpleText)) || '';
  const bigThumb = (thumbs) => {
    if (!thumbs || !thumbs.length) return '';
    let u = thumbs[thumbs.length - 1].url || '';
    return u.replace(/=w\d+-h\d+/, '=w544-h544');
  };

  function queue() {
    if (SITE !== 'ytmusic') return null;
    const els = [...document.querySelectorAll('ytmusic-player-queue ytmusic-player-queue-item')];
    if (!els.length) return null;
    const cur = Math.max(0, els.findIndex((e) => e.hasAttribute('selected')));
    const from = Math.max(0, cur - 2);
    return {
      current: cur,
      total: els.length,
      items: els.slice(from, cur + 40).map((e, i) => {
        const d = e.data || (e.__data && e.__data.data) || {};
        return {
          index: from + i,
          videoId: d.videoId || '',
          title: text(d.title) || (e.querySelector('.song-title') || {}).textContent || '',
          artist: text(d.shortBylineText) || (e.querySelector('.byline') || {}).textContent || '',
          duration: text(d.lengthText) || '',
          thumb: (d.thumbnail && d.thumbnail.thumbnails && d.thumbnail.thumbnails.slice(-1)[0].url) || '',
          selected: e.hasAttribute('selected'),
        };
      }),
    };
  }

  function videoBox() {
    const v = [...document.querySelectorAll('video')].find((x) => x.getBoundingClientRect().width > 80);
    if (!v) return null;
    const r = v.getBoundingClientRect();
    let x = r.left, y = r.top, w = r.width, h = r.height;
    if (v.videoWidth && v.videoHeight) {
      const s = Math.min(w / v.videoWidth, h / v.videoHeight);
      const cw = v.videoWidth * s, ch = v.videoHeight * s;
      x += (w - cw) / 2; y += (h - ch) / 2; w = cw; h = ch;
    }
    const sx = typeof window.mozInnerScreenX === 'number' ? window.mozInnerScreenX : window.screenX + (window.outerWidth - window.innerWidth) / 2;
    const sy = typeof window.mozInnerScreenY === 'number' ? window.mozInnerScreenY : window.screenY + (window.outerHeight - window.innerHeight);
    return {
      x, y, w, h, screenX: sx, screenY: sy,
      zoom: window.devicePixelRatio / (window.screen && window.screen.availWidth ? (window.devicePixelRatio >= 2 ? 2 : 1) : 1),
      hidden: document.hidden,
      videoWidth: v.videoWidth, videoHeight: v.videoHeight,
    };
  }

  function state() {
    const p = player();
    const vd = (p && p.getVideoData && p.getVideoData()) || {};
    let art = '';
    if (SITE === 'ytmusic') {
      const img = document.querySelector('ytmusic-player-bar img.image');
      art = img && img.src && !img.src.startsWith('data:') ? img.src.replace(/=w\d+-h\d+/, '=w544-h544') : '';
    } else if (vd.video_id) {
      art = `https://i.ytimg.com/vi/${vd.video_id}/hqdefault.jpg`;
    }
    const like = document.querySelector('ytmusic-like-button-renderer');
    return {
      site: SITE,
      url: location.href,
      title: vd.title || document.title.replace(/ - YouTube( Music)?$/, ''),
      artist: SITE === 'ytmusic'
        ? ((document.querySelector('ytmusic-player-bar .byline') || {}).textContent || vd.author || '').split('•')[0].trim()
        : (vd.author || ''),
      videoId: vd.video_id || '',
      art,
      playing: !!(p && p.getPlayerState && p.getPlayerState() === 1),
      time: (p && p.getCurrentTime && p.getCurrentTime()) || 0,
      duration: (p && p.getDuration && p.getDuration()) || 0,
      liked: like ? like.getAttribute('like-status') === 'LIKE' : null,
      queue: queue(),
      video: videoBox(),
    };
  }

  let last = '';
  function push(force) {
    let s;
    try { s = state(); } catch (e) { return; }
    const key = JSON.stringify({ ...s, time: Math.round(s.time / 5) });
    if (!force && key === last) return;
    last = key;
    window.postMessage({ __inlet: 'state', state: s }, location.origin);
  }

  function click(sel) {
    const el = document.querySelector(sel);
    if (el) { (el.querySelector('button') || el).click(); return true; }
    return false;
  }

  function run(cmd) {
    const p = player();
    switch (cmd.action) {
      case 'toggle':
        if (p) (p.getPlayerState() === 1 ? p.pauseVideo() : p.playVideo());
        break;
      case 'play': p && p.playVideo(); break;
      case 'pause': p && p.pauseVideo(); break;
      case 'next':
        if (!(SITE === 'ytmusic' && click('ytmusic-player-bar .next-button'))) p && p.nextVideo();
        break;
      case 'previous':
        if (!(SITE === 'ytmusic' && click('ytmusic-player-bar .previous-button'))) p && p.previousVideo();
        break;
      case 'seek': p && p.seekTo(cmd.seconds, true); break;
      case 'like': click('ytmusic-like-button-renderer #button-shape-like'); break;
      case 'dislike': click('ytmusic-like-button-renderer #button-shape-dislike'); break;
      case 'playQueue': {
        const els = [...document.querySelectorAll('ytmusic-player-queue ytmusic-player-queue-item')];
        const el = els.find((e) => ((e.data || {}).videoId) === cmd.videoId) || els[cmd.index];
        if (!el) break;
        const btn = el.querySelector('ytmusic-play-button-renderer');
        (btn || el.querySelector('.song-info') || el).click();
        setTimeout(() => {
          if (!el.hasAttribute('selected') && p && p.playVideoAt) p.playVideoAt(els.indexOf(el));
        }, 900);
        break;
      }
    }
    setTimeout(() => push(true), 400);
  }

  window.addEventListener('message', (e) => {
    if (e.source === window && e.data && e.data.__inlet === 'cmd') run(e.data.cmd);
  });
  setInterval(() => push(false), 1000);
  ['play', 'pause', 'loadedmetadata', 'resize'].forEach((ev) => document.addEventListener(ev, () => push(true), true));
  window.addEventListener('resize', () => push(true));
  window.addEventListener('scroll', () => push(false), { passive: true });
  document.addEventListener('visibilitychange', () => push(true));
  push(true);
})();
