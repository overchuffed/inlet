(() => {
  const api = globalThis.browser || globalThis.chrome;
  if (typeof browser !== 'undefined' && !document.documentElement.dataset.inletInjected) {
    document.documentElement.dataset.inletInjected = '1';
    const s = document.createElement('script');
    s.src = api.runtime.getURL('page.js');
    s.onload = () => s.remove();
    (document.head || document.documentElement).appendChild(s);
  }
  window.addEventListener('message', (e) => {
    if (e.source !== window || !e.data || e.data.__inlet !== 'state') return;
    try { api.runtime.sendMessage({ type: 'state', state: e.data.state }); } catch (_) {}
  });
  api.runtime.onMessage.addListener((m) => {
    if (m && m.type === 'cmd') window.postMessage({ __inlet: 'cmd', cmd: m.cmd }, location.origin);
  });
})();
