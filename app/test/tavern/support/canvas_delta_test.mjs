import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const fixture = JSON.parse(readFileSync(process.env.DSH_CANVAS_DELTA, 'utf8'));

class Element {
  children = [];
  dataset = {};
  attrs = new Map();
  classList = { contains: (s) => this.className === s, toggle() {} };
  addEventListener() {}
  setAttribute(key, value) { this.attrs.set(key, value); }
  getAttribute(key) { return this.attrs.get(key); }
  get firstElementChild() { return this.children[0]; }
  get firstChild() { return this.firstElementChild; }
  get lastElementChild() { return this.children.at(-1); }
  get nextElementSibling() { return this.parent.children[this.parent.children.indexOf(this) + 1]; }
  appendChild(el) { this.insertBefore(el, null); }
  insertBefore(el, before) {
    el.remove();
    el.parent = this;
    this.children.splice(before ? this.children.indexOf(before) : this.children.length, 0, el);
  }
  remove() {
    if (this.parent) this.parent.children.splice(this.parent.children.indexOf(this), 1);
    this.parent = null;
  }
  querySelectorAll(selector) {
    return this.children.flatMap((el) => [
      ...(selector === '.' + el.className ? [el] : []), ...el.querySelectorAll(selector),
    ]);
  }
  querySelector(selector) { return this.querySelectorAll(selector)[0]; }
}

test('full draw, append, reorder, edit, remove, empty and new path', () => {
  const chat = new Element();
  const document = { body: {}, createElement: () => new Element(), getElementById: () => chat };
  const w = {
    document, setTimeout, clearTimeout, scrollTo() {},
    customElements: { get: () => true },
    IntersectionObserver: class { observe() {} unobserve() {} },
    DshTavern: { postMessage() {} },
  };
  w.window = w;
  const script = fixture.page.match(/<script nonce="test">([\s\S]*)<\/script><\/body>/)[1];
  vm.runInNewContext(script, w);
  let retained;
  fixture.updates.forEach((update, i) => {
    w.dsh.render(update);
    const expected = fixture.expected[i];
    assert.deepEqual(chat.children.map((m) => [m.dataset.node, m.getAttribute('mesid'),
      m.getAttribute('ch_name'), m.querySelector('.mes_text').innerHTML]),
      expected.map((e) => [e.node, String(e.mesid), e.name, e.html]));
    if (i === 0) retained = chat.children[2];
    if (i >= 1 && i <= 3) assert.equal(chat.children.find((m) => m.dataset.node === 'node-13'), retained);
  });
});
