// Run the generated canvas and its bridge. Each front end has a separate
// vm global; the fixture delivers DOMContentLoaded and pagehide explicitly.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = readFileSync(process.env.DSH_CANVAS_FRAMES_PAGE, 'utf8');
const script = html.match(/<script nonce="n0nce">([\s\S]*)<\/script><\/body>/)[1];
const turn = () => new Promise((resolve) => setTimeout(resolve, 0));

function canvas() {
  const messages = Array.from({ length: 5 }, (_, id) => ({
    ref: { chatId: 'chat', nodeId: 'node-' + id }, messageId: id,
    data: { stat_data: { text: '楼' + id } },
  }));
  const chat = { children: [], addEventListener() {}, querySelectorAll: () => [] };
  const host = {
    setTimeout, clearTimeout, addEventListener() {}, scrollTo() {},
    document: { body: {}, documentElement: {}, getElementById: () => chat, querySelectorAll: () => [] },
    IntersectionObserver: class {}, MutationObserver: class { observe() {} },
    customElements: { get: () => true },
    getComputedStyle: () => ({ getPropertyValue: () => '', fontSize: '16px', lineHeight: '24px', fontFamily: 'sans-serif' }),
    DshTavern: { postMessage(raw) {
      const call = JSON.parse(raw);
      if (call.type !== 'call') return;
      const result = call.method === 'snapshot' ? { lastSeq: 0, pathRevision: 'r1', messages } : {};
      queueMicrotask(() => host.dsh.answer({ id: call.id, ok: true, result }));
    } },
  };
  host.window = host;
  vm.runInNewContext(script, host);
  host.dsh.render([]);
  return { host, messages };
}

function front(host, id) {
  const app = { textContent: '' }, spinner = { hidden: false };
  const doc = Object.assign(new EventTarget(), {
    readyState: 'loading',
    head: { insertBefore() {} }, body: { scrollHeight: 64, getBoundingClientRect: () => ({ bottom: 64 }) },
    createElement: () => ({}), getElementById: (key) => key === 'app' ? app : spinner,
  });
  const message = {
    isConnected: true, dataset: { node: 'node-' + id },
    classList: { contains: (key) => key === 'mes' }, getAttribute: () => String(id),
  };
  const frame = {
    ownerDocument: host.document, parentNode: message, isConnected: true,
    hasAttribute: (key) => key === 'data-dsh-message', dataset: { dshMessage: '0' }, style: {},
  };
  const events = new EventTarget();
  const child = { document: doc, frameElement: frame, parent: host, scrollY: 0, setTimeout,
    addEventListener: events.addEventListener.bind(events) };
  child.window = child;
  vm.createContext(child);
  host.dsh.openFront(child);
  return { doc, events, child, frame, app, spinner };
}

test('five independent front ends read and update their own floor after ready, a timer and a Promise', async () => {
  const { host, messages } = canvas();
  await host.waitGlobalInitialized('Mvu');
  const rows = messages.map((_, i) => front(host, i));
  const card = `
    const app=document.getElementById('app'), spinner=document.getElementById('loading');
    function draw(){
      const floor=getCurrentMessageId(), scope={type:'message',message_id:floor};
      app.textContent=[getIframeName(),TavernHelper.getVariables(scope).stat_data.text,
        Mvu.getMvuData(scope).stat_data.text,Mvu.getCurrentMvuData().stat_data.text].join('|');
      spinner.hidden=true;
    }
    document.addEventListener('DOMContentLoaded',()=>setTimeout(()=>Promise.resolve().then(draw),0));
    TavernHelper.eventOn('changed',draw);
  `;
  for (const row of rows) {
    vm.runInContext(card, row.child);
    row.doc.dispatchEvent(new Event('DOMContentLoaded'));
  }
  await turn();
  function expected(id, text) { return ['TH-message--' + id + '--0', text, text, text].join('|'); }
  for (const [id, row] of rows.entries()) {
    assert.equal(row.app.textContent, expected(id, '楼' + id));
    assert.equal(row.spinner.hidden, true);
    assert.equal(row.frame.style.height, '64px');
  }
  rows[1].events.dispatchEvent(new Event('pagehide'));
  host.dsh.scripts.deliver({ kind: 'cache', seq: 1, delta: {
    baseRevision: 'r1', newRevision: 'r1', variables: messages.map((m) => ({
      target: { scope: 'message', messageRef: m.ref }, value: { stat_data: { text: '更新' + m.messageId } },
    })),
  } });
  await host.eventEmit('changed');
  for (const [id, row] of rows.entries()) {
    assert.equal(row.app.textContent, expected(id, (id === 1 ? '楼' : '更新') + id));
  }
});
