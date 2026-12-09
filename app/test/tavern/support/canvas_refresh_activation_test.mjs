// Complete generated parent JS in a small, self-contained DOM/IO/RPC host.
// Only the well-formed markup below is parsed. This is not a browser or a
// general HTML parser: srcdoc scripts, load events, timers and RAF never run.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = readFileSync(process.env.DSH_REFRESH_ACTIVATION_PAGE, 'utf8');
const tag = '<script nonce="n0nce">';
const start = html.lastIndexOf(tag), end = html.lastIndexOf('</script></body>');
assert.ok(start >= 0 && end > start, 'the real canvas document supplies its parent script');
const code = html.slice(start + tag.length, end);
const turn = () => new Promise(resolve => setImmediate(resolve));
const escape = value => String(value).replace(/[&<>"]/g, c => ({
  '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;',
})[c]);
const decode = value => value.replace(/&(amp|lt|gt|quot);/g, (_, name) => ({
  amp: '&', lt: '<', gt: '>', quot: '"',
})[name]);

// Adapted from the repository's display/queue/startup fixtures. Unlike their
// earlier subset, this host serializes current children, detaches replaced
// subtrees, and returns an html/head/body tree for frontDocument's real boot.
function documentFor(execute) {
  let doc;
  const dataKey = name => name.slice(5).replace(/-([a-z])/g, (_, c) => c.toUpperCase());
  const dataAttribute = key => 'data-' + key.replace(/[A-Z]/g, c => '-' + c.toLowerCase());
  const voidTags = new Set(['br', 'hr', 'img', 'input', 'link', 'meta']);

  class Node {
    constructor(name, data = '') {
      this.tag = name;
      this.nodeType = name === '#text' ? 3 : name === '#fragment' ? 11 : 1;
      this.data = data;
      this.childNodes = [];
      this.attrs = new Map();
      this.dataset = {};
      this.style = {
        setProperty(k, v) { this[k] = String(v); },
        getPropertyValue(k) { return this[k] || ''; },
        getPropertyPriority() { return ''; },
        removeProperty(k) { delete this[k]; },
      };
      this.classList = {
        contains: c => this.className.split(/\s+/).includes(c),
        toggle: (c, force) => {
          const names = new Set(this.className.split(/\s+/).filter(Boolean));
          const add = force === undefined ? !names.has(c) : force;
          if (add) names.add(c); else names.delete(c);
          this.className = [...names].join(' ');
          return add;
        },
      };
      this.classList.add = c => this.classList.toggle(c, true);
      this.classList.remove = c => this.classList.toggle(c, false);
      if (name === 'template') this.content = new Node('#fragment');
    }
    get ownerDocument() { return doc; }
    get localName() { return this.nodeType === 1 ? this.tag : undefined; }
    get className() { return this.attrs.get('class') || ''; }
    set className(value) { this.attrs.set('class', String(value)); }
    get children() { return this.childNodes.filter(n => n.nodeType === 1); }
    get firstChild() { return this.childNodes[0] || null; }
    get firstElementChild() { return this.children[0] || null; }
    get lastElementChild() { return this.children.at(-1) || null; }
    get parentElement() { return this.parentNode?.nodeType === 1 ? this.parentNode : null; }
    get nextSibling() {
      const nodes = this.parentNode?.childNodes || [];
      return nodes[nodes.indexOf(this) + 1] || null;
    }
    get nextElementSibling() {
      const nodes = this.parentNode?.children || [];
      return nodes[nodes.indexOf(this) + 1] || null;
    }
    get isConnected() { return this.parentNode === doc || !!this.parentNode?.isConnected; }
    get attributes() {
      const values = new Map(this.attrs);
      for (const [k, v] of Object.entries(this.dataset)) values.set(dataAttribute(k), String(v));
      return [...values].map(([name, value]) => ({ name, value }));
    }
    setAttribute(k, v) {
      this.attrs.set(k, String(v));
      if (k.startsWith('data-')) this.dataset[dataKey(k)] = String(v);
    }
    getAttribute(k) {
      if (k.startsWith('data-') && Object.hasOwn(this.dataset, dataKey(k))) return this.dataset[dataKey(k)];
      return this.attrs.get(k) ?? null;
    }
    hasAttribute(k) { return this.getAttribute(k) !== null; }
    removeAttribute(k) {
      this.attrs.delete(k);
      if (k.startsWith('data-')) delete this.dataset[dataKey(k)];
    }
    contains(n) {
      for (; n; n = n.parentNode) if (n === this) return true;
      return false;
    }
    insertBefore(n, at) {
      if (n === at) return n;
      n.remove();
      const index = at === null ? this.childNodes.length : this.childNodes.indexOf(at);
      assert.ok(index >= 0, 'fixture insertion reference belongs to its parent');
      this.childNodes.splice(index, 0, n);
      n.parentNode = this;
      return n;
    }
    appendChild(n) { return this.insertBefore(n, null); }
    after(n) { return this.parentNode.insertBefore(n, this.nextSibling); }
    remove() {
      if (this.parentNode) {
        const children = this.parentNode.childNodes;
        children.splice(children.indexOf(this), 1);
      }
      this.parentNode = null;
    }
    replaceChild(n, old) {
      this.insertBefore(n, old);
      old.remove();
      // InnerHTML stays inert; only the production runIn replacement starts
      // a connected classic script. No child browsing context is executed.
      if (n.tag === 'script' && n.isConnected) {
        assert.equal(n.hasAttribute('src'), false, 'this host has no network loader');
        assert.notEqual(n.getAttribute('type'), 'module', 'this host has no module loader');
        execute(n.text);
      }
      return old;
    }
    addEventListener() {}
    removeEventListener() {}
    getBoundingClientRect() { return { top: 0, bottom: 160, height: 160, left: 0, right: 320, width: 320 }; }
    get textContent() {
      return this.nodeType === 3 ? this.data : this.childNodes.map(n => n.textContent).join('');
    }
    set textContent(value) {
      for (const n of [...this.childNodes]) n.remove();
      if (String(value)) this.appendChild(new Node('#text', String(value)));
    }
    get text() { return this.textContent; }
    set text(value) { this.textContent = value; }
    get innerHTML() {
      const nodes = this.content ? this.content.childNodes : this.childNodes;
      return nodes.map(n => this.tag === 'script' || this.tag === 'style' ? n.textContent : n.outerHTML).join('');
    }
    set innerHTML(value) {
      const target = this.content || this;
      for (const n of [...target.childNodes]) n.remove();
      parse(String(value), target);
    }
    get outerHTML() {
      if (this.nodeType === 3) return escape(this.data);
      if (this.nodeType === 11) return this.innerHTML;
      const attrs = this.attributes.map(a => ' ' + a.name + '="' + escape(a.value) + '"').join('');
      const open = '<' + this.tag + attrs + '>';
      return voidTags.has(this.tag) ? open : open + this.innerHTML + '</' + this.tag + '>';
    }
    matches(selector) {
      if (selector === '*') return true;
      const match = /^([a-z][\w-]*)?(\.[\w-]+)?(?:\[([\w-]+)(?:="([^"]*)")?\])?$/.exec(selector);
      assert.ok(match, 'unsupported fixture selector: ' + selector);
      return (!match[1] || this.tag === match[1]) &&
        (!match[2] || this.classList.contains(match[2].slice(1))) &&
        (!match[3] || (this.hasAttribute(match[3]) && (match[4] === undefined || this.getAttribute(match[3]) === match[4])));
    }
    querySelectorAll(selector) {
      const alternatives = selector.split(',').map(s => s.trim());
      return this.children.flatMap(n => [
        ...(alternatives.some(s => n.matches(s)) ? [n] : []), ...n.querySelectorAll(selector),
      ]);
    }
    querySelector(selector) { return this.querySelectorAll(selector)[0] || null; }
    closest(selector) {
      for (let n = this; n?.nodeType === 1; n = n.parentElement) if (n.matches(selector)) return n;
      return null;
    }
  }

  function parse(markup, target) {
    const stack = [{ tag: null, node: target }];
    const tokens = /<!doctype[^>]*>|<\/?([a-z][\w-]*)([^>]*?)>|([^<]+)/gi;
    let match, consumed = 0;
    while ((match = tokens.exec(markup))) {
      assert.equal(match.index, consumed, 'fixture markup is the documented well-formed subset');
      consumed = tokens.lastIndex;
      const parent = stack.at(-1).node;
      if (match[3] !== undefined) {
        parent.appendChild(new Node('#text', decode(match[3])));
        continue;
      }
      if (/^<!doctype/i.test(match[0])) continue;
      const name = match[1].toLowerCase();
      if (match[0].startsWith('</')) {
        assert.equal(stack.at(-1).tag, name, 'fixture closing tag matches');
        stack.pop();
        continue;
      }
      const n = new Node(name);
      for (const attr of match[2].matchAll(/([^\s=/"']+)(?:="([^"]*)")?/g)) {
        n.setAttribute(attr[1], decode(attr[2] ?? ''));
      }
      parent.appendChild(n);
      if (name === 'script' || name === 'style') {
        const close = '</' + name + '>', at = markup.toLowerCase().indexOf(close, consumed);
        assert.ok(at >= consumed, 'fixture raw-text element closes');
        n.textContent = markup.slice(consumed, at);
        tokens.lastIndex = consumed = at + close.length;
      } else if (!voidTags.has(name)) {
        stack.push({ tag: name, node: n.content || n });
      }
    }
    assert.equal(consumed, markup.length, 'fixture consumes the complete markup');
    assert.equal(stack.length, 1, 'fixture markup closes its elements');
  }

  doc = {
    nodeType: 9, isConnected: true, childNodes: [],
    createElement: tag => new Node(tag), createTextNode: text => new Node('#text', text),
    addEventListener() {}, removeEventListener() {},
    querySelectorAll(selector) {
      return [
        ...(selector.split(',').some(s => doc.documentElement.matches(s.trim())) ? [doc.documentElement] : []),
        ...doc.documentElement.querySelectorAll(selector),
      ];
    },
    getElementById(id) { return doc.querySelectorAll('[id]').find(n => n.getAttribute('id') === id) || null; },
  };
  doc.documentElement = new Node('html');
  doc.head = new Node('head');
  doc.body = new Node('body');
  doc.documentElement.appendChild(doc.head);
  doc.documentElement.appendChild(doc.body);
  doc.documentElement.parentNode = doc;
  doc.childNodes.push(doc.documentElement);
  doc.body.scrollHeight = 600;
  return doc;
}

function page() {
  const calls = [], pending = [], observers = [], timers = [], raf = [], effects = [];
  let context;
  const document = documentFor(source => vm.runInContext(source, context));
  const chat = document.createElement('div');
  chat.setAttribute('id', 'chat');
  document.body.appendChild(chat);
  class IO {
    constructor(callback, options) { this.callback = callback; this.options = options; this.targets = new Set(); observers.push(this); }
    observe(node) { this.targets.add(node); }
    unobserve(node) { this.targets.delete(node); }
    disconnect() { this.targets.clear(); }
    takeRecords() { return []; }
  }
  const w = {
    document, effects, innerHeight: 600, scrollY: 0,
    addEventListener() {}, removeEventListener() {}, getSelection: () => '',
    scrollTo() {}, customElements: { get: () => true },
    IntersectionObserver: IO, MutationObserver: class { observe() {} disconnect() {} },
    setTimeout(fn, delay) { timers.push({ fn, delay }); return timers.length; }, clearTimeout() {},
    requestAnimationFrame(fn) { raf.push(fn); return raf.length; }, cancelAnimationFrame() {},
    DOMParser: class {
      parseFromString(markup, type) {
        assert.equal(type, 'text/html');
        const d = documentFor(() => { throw new Error('a parsed child script must remain inert'); });
        const container = d.createElement('div');
        container.innerHTML = markup;
        const root = container.querySelector('html');
        assert.ok(root, 'frontDocument receives the full HTML from template.content');
        root.remove();
        d.documentElement.parentNode = null;
        root.parentNode = d;
        d.childNodes = [root];
        d.documentElement = root;
        d.head = root.querySelector('head');
        d.body = root.querySelector('body');
        assert.ok(d.head && d.body, 'the controlled front has head and body');
        return d;
      }
    },
    DshTavern: { postMessage(raw) {
      const message = JSON.parse(raw);
      if (message.type !== 'call') return;
      assert.equal(message.method, 'snapshot', 'this test uses only real snapshot calls');
      calls.push(message);
      pending.push(message);
    } },
  };
  w.window = w;
  context = vm.createContext(w);
  vm.runInContext(code, context);
  assert.equal(w.jQuery, undefined, 'use the public DOM-return fallback');
  function answer(entries, revision) {
    assert.equal(pending.length, 1, 'answer the sole actual pending request');
    const call = pending.shift();
    w.dsh.answer({ id: call.id, ok: true, result: {
      lastSeq: 0, pathRevision: revision, variables: [], resourceRefs: {},
      messages: entries.map(e => ({
        ref: { chatId: 'chat', nodeId: e.node }, messageId: e.mesid,
        name: e.name, role: 'assistant', message: 'Story ' + e.node, data: {},
      })),
    } });
  }
  async function initial(entries = [{ mesid: 0, node: 'old', name: 'Writer', html: '<p>Old</p>' }]) {
    w.dsh.render(entries);
    const ready = w.dsh.scripts.ready();
    answer(entries, 'initial');
    await ready;
    await turn();
  }
  function visible() {
    const io = observers.find(o => o.options?.rootMargin === '160px 0px');
    assert.ok(io, 'production mountFronts registered the front observer');
    const targets = [...io.targets].filter(n => n.isConnected);
    io.callback(targets.map(target => ({ target, isIntersecting: true })));
    assert.ok(targets.length <= 8, 'these inputs do not exhaust the production quota');
    return targets;
  }
  return { w, chat, calls, pending, effects, initial, answer, visible };
}

function entry(node, mesid, ordinary = false) {
  const front = '<!doctype html><html><head><title>Panel</title></head><body><div data-card="' +
    node + '">Payload ' + node + '</div></body></html>';
  return { node, mesid, name: 'Writer', user: false, system: false,
    html: '<template data-dsh-front>' + escape(front) + '</template>' +
      (ordinary ? '<script>effects.push(' + JSON.stringify(node) + ');</script>' : ''),
  };
}
const fronts = row => row.querySelectorAll('iframe[data-dsh-message]');
function frameMode(frame, dynamic, node) {
  assert.equal(frame.getAttribute('sandbox'), dynamic ? null : 'allow-same-origin');
  assert.equal(frame.srcdoc.includes('parent.dsh.openFront(window)'), dynamic);
  assert.ok(frame.srcdoc.includes('data-card="' + node + '"'));
}

test('a target preview remains the only front when its pending snapshot succeeds', async () => {
  const p = page();
  await p.initial();
  const c = entry('C', 0);
  p.w.dsh.render([c]);
  assert.equal(p.pending.length, 1);
  const ready = p.w.dsh.scripts.ready(), row = p.chat.firstElementChild;
  const body = p.w.retrieveDisplayedMessage(0), source = body.querySelector('template');
  await p.w.renderOneMessage(0, body);
  const replacement = body.querySelector('template');
  assert.equal(row.querySelector('.mes_text'), body);
  assert.notEqual(replacement, source);
  assert.equal(source.isConnected, false);
  assert.equal(p.visible().length, 1);
  const preview = fronts(row)[0];
  frameMode(preview, false, 'C');
  p.answer([c], 'C');
  await ready;
  await turn();
  assert.equal(p.visible().length, 1, 'the old activation cannot register the replacement template');
  assert.equal(p.chat.firstElementChild, row);
  assert.equal(body.querySelector('template'), replacement);
  assert.deepEqual(fronts(row), [preview]);
  await p.w.dsh.scripts.ready();
  await turn();
  assert.equal(p.visible().length, 1);
  assert.deepEqual(fronts(row), [preview]);
  assert.equal(p.calls.length, 2);
  assert.equal(p.pending.length, 0);
});

test('two cross-row target refreshes invalidate B while the same batch still activates A', async () => {
  const p = page();
  await p.initial();
  const a = entry('A', 0, true), b = entry('B', 1, true);
  p.w.dsh.render([a, b]);
  const ready = p.w.dsh.scripts.ready(), rowA = p.chat.children[0], rowB = p.chat.children[1];
  const sourceA = rowA.querySelector('template'), bodyB = p.w.retrieveDisplayedMessage(b.mesid);
  assert.equal(p.pending.length, 1);
  await p.w.renderOneMessage(a.mesid, p.w.retrieveDisplayedMessage(b.mesid));
  const sourceB1 = bodyB.querySelector('template');
  p.visible();
  const preview1 = fronts(rowB)[0];
  frameMode(preview1, false, 'A');
  await p.w.renderOneMessage(a.mesid, p.w.retrieveDisplayedMessage(b.mesid));
  const sourceB2 = bodyB.querySelector('template');
  assert.notEqual(sourceB2, sourceB1);
  assert.equal(sourceB1.isConnected, false);
  assert.equal(preview1.isConnected, false);
  assert.equal(p.w.retrieveDisplayedMessage(b.mesid), bodyB);
  assert.equal(rowA.querySelector('template'), sourceA);
  assert.equal(p.visible().length, 1);
  const preview2 = fronts(rowB)[0];
  frameMode(preview2, false, 'A');
  assert.deepEqual(p.effects, []);
  p.answer([a, b], 'AB');
  await ready;
  await turn();
  assert.equal(p.visible().length, 2);
  assert.equal(p.chat.children[0], rowA);
  assert.equal(p.chat.children[1], rowB);
  assert.equal(rowA.querySelector('template'), sourceA);
  assert.equal(fronts(rowA).length, 1, 'A is the source, not the invalidated target');
  frameMode(fronts(rowA)[0], true, 'A');
  assert.deepEqual(fronts(rowB), [preview2]);
  assert.deepEqual(p.effects, ['A'], 'ordinary scripts of the untouched row still start once');
  assert.equal(p.calls.length, 2);
  assert.equal(p.pending.length, 0);
});

test('whole-row refresh activates its new row and preserves an unrelated live front', async () => {
  const p = page(), h = entry('H', 0), c = entry('C', 1, true);
  await p.initial([h]);
  p.visible();
  const rowH = p.chat.firstElementChild, existing = fronts(rowH)[0];
  frameMode(existing, true, 'H');
  p.w.dsh.render([h, c]);
  const oldC = p.chat.children[1], ready = p.w.dsh.scripts.ready();
  const refresh = p.w.renderOneMessage(c.mesid);
  const newC = p.chat.children[1];
  assert.notEqual(newC, oldC);
  assert.equal(oldC.isConnected, false);
  assert.equal(p.pending.length, 1);
  p.answer([h, c], 'HC');
  await Promise.all([ready, refresh]);
  await turn();
  assert.equal(p.visible().length, 2);
  assert.equal(p.chat.firstElementChild, rowH);
  assert.deepEqual(fronts(rowH), [existing]);
  assert.equal(existing.isConnected, true);
  assert.equal(fronts(newC).length, 1);
  frameMode(fronts(newC)[0], true, 'C');
  assert.deepEqual(p.effects, ['C']);
  assert.equal(p.calls.length, 2);
  assert.equal(p.pending.length, 0);
  // Identity/attachment are the control. No child script or real frontApi
  // release/listener/wait cleanup is executed or inferred by this host.
});
