if (typeof importScripts === 'function') importScripts('config.js');
const api = globalThis.browser || globalThis.chrome;
const tabs = new Map();
let ws = null;
let ready = false;

function send(obj) {
  if (ws && ready) { try { ws.send(JSON.stringify(obj)); } catch (_) {} }
}

function connect() {
  try { ws = new WebSocket('ws://127.0.0.1:7789'); } catch (_) { return setTimeout(connect, 5000); }
  ws.onopen = () => {
    ws.send(JSON.stringify({ type: 'hello', token: INLET_TOKEN, browser: INLET_BROWSER }));
    ready = true;
    for (const [tabId, state] of tabs) send({ type: 'state', tabId, state });
  };
  ws.onmessage = (e) => {
    let m; try { m = JSON.parse(e.data); } catch (_) { return; }
    if (m.type === 'cmd' && typeof m.tabId === 'number') {
      const p = api.tabs.sendMessage(m.tabId, { type: 'cmd', cmd: m.cmd });
      if (p && p.catch) p.catch(() => {});
    } else if (m.type === 'focusTab' && typeof m.tabId === 'number') {
      api.tabs.update(m.tabId, { active: true });
      api.tabs.get(m.tabId, (t) => t && api.windows.update(t.windowId, { focused: true }));
    }
  };
  ws.onclose = () => { ready = false; ws = null; setTimeout(connect, 3000); };
  ws.onerror = () => {};
}

api.runtime.onMessage.addListener((m, sender) => {
  if (m && m.type === 'state' && sender.tab) {
    const state = { ...m.state, tabActive: sender.tab.active, windowId: sender.tab.windowId };
    tabs.set(sender.tab.id, state);
    send({ type: 'state', tabId: sender.tab.id, state });
  }
});
api.tabs.onRemoved.addListener((tabId) => { tabs.delete(tabId); send({ type: 'gone', tabId }); });
api.tabs.onActivated.addListener(() => { for (const [tabId, s] of tabs) api.tabs.get(tabId, (t) => t && send({ type: 'state', tabId, state: { ...s, tabActive: t.active } })); });

setInterval(() => send({ type: 'ping' }), 20000);
connect();
