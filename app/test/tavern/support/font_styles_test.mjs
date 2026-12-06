import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const api = {};
vm.runInNewContext(readFileSync(process.env.DSH_FONT_STYLES, 'utf8'), api);

function card() {
  let links;
  function element(tag, attrs = {}) {
    return {
      localName: tag, namespaceURI: 'http://www.w3.org/1999/xhtml', attrs,
      getAttribute: (k) => attrs[k], hasAttribute: (k) => Object.hasOwn(attrs, k),
      setAttribute: (k, v) => { attrs[k] = v; }, closest: () => null,
      blocking: { remove(k) { if (k === attrs.blocking) delete attrs.blocking; } },
      cloneNode() { return element(tag, { ...attrs }); },
      replaceWith(next) { links.splice(links.indexOf(this), 1, next); },
      remove() { links.splice(links.indexOf(this), 1); },
      content: { appendChild(el) { this.firstElementChild = el; } },
    };
  }
  const regular = element('link', { rel: 'stylesheet', href: 'https://cards.example/layout.css' });
  const attrs = { rel: 'stylesheet', href: '//fonts.googleapis.com/css2?family=Inter', integrity: 'sha384-example', crossorigin: 'anonymous' };
  const originals = [
    element('link', { ...attrs, blocking: 'render' }), regular, element('link', { ...attrs, href: 'https://fonts.bunny.net/css?family=Inter' }),
    element('link', { ...attrs, media: 'print' }), element('link', { ...attrs, disabled: '' }),
    element('link', { ...attrs, rel: 'alternate stylesheet', title: 'Alternative' }),
  ];
  links = originals.slice();
  const doc = {
    createElement: element,
    querySelectorAll: (selector) => links.filter((el) => selector === 'link[href]' ? el.localName === 'link' : el.localName === 'template'),
  };
  return { doc, links, originals };
}

test('the two font-service sheets are inert through parsing and installed once in place after it', () => {
  const { doc, links, originals } = card();
  api.dshPrepareFontStyles(doc, false);
  assert.deepEqual(links.map((el) => el.localName), ['template', 'link', 'template', 'link', 'link', 'link']);
  api.dshLoadFontStyles(doc, false);
  assert.notEqual(links[0], originals[0]); // dynamically installed, without parser-blocking ownership
  assert.equal(links[0].attrs.blocking, undefined);
  assert.equal(links[0].attrs.integrity, 'sha384-example');
  assert.equal(links[0].attrs.crossorigin, 'anonymous');
  assert.deepEqual(links.map((el) => el.attrs.href), originals.map((el) => el.attrs.href));
  for (const i of [1, 3, 4, 5]) assert.equal(links[i], originals[i]);
  const installed = links.slice();
  api.dshLoadFontStyles(doc, false);
  assert.deepEqual(links, installed);
});

test('offline preparation and activation leave zero external font links', () => {
  for (const initiallyOffline of [true, false]) {
    const { doc, links, originals } = card();
    api.dshPrepareFontStyles(doc, initiallyOffline);
    if (!initiallyOffline) api.dshPrepareFontStyles(doc, true);
    api.dshLoadFontStyles(doc, true);
    assert.deepEqual(links, [originals[1]]);
  }
});
