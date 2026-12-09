import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = fs.readFileSync(process.env.DSH_NAMED_GROUP_PAGE, 'utf8');
const tag = '<script nonce="n0nce">';
const start = html.lastIndexOf(tag);
const end = html.lastIndexOf('</script></body>');
assert.ok(start >= 0 && end > start + tag.length, 'complete canvas parent script');
const script = html.slice(start + tag.length, end);

async function canvas(rules, onReady) {
  let request;
  const calls = [];
  const chat = { children: [], addEventListener() {} };
  const window = {
    setTimeout, clearTimeout, addEventListener() {},
    document: { getElementById: () => chat },
    customElements: { get: () => true },
    IntersectionObserver: class {},
    DshTavern: {
      postMessage: value => {
        request = JSON.parse(value);
        if (request.type === 'call') calls.push(request);
      },
    },
  };
  window.window = window;
  vm.createContext(window);
  vm.runInContext(script, window);
  const ready = window.dsh.scripts.ready();
  assert.equal(calls.length, 1);
  assert.equal(calls[0].method, 'snapshot');
  assert.notEqual(calls[0].id, undefined);
  assert.notEqual(calls[0].id, null);
  assert.equal(request.id, calls[0].id);
  const id = request.id;
  window.dsh.answer({
    id, ok: true,
    result: {
      messages: [], variables: [], lastSeq: 0, pathRevision: 'r',
      resourceRefs: { regex: { rules: rules.map(raw => ({ effective: true, raw })) } },
    },
  });
  await ready;
  assert.equal(calls.length, 1);
  assert.equal(calls[0].id, id);
  onReady?.(window);
  return (text, destination = 'display') => window.formatAsTavernRegexedString(text, 'ai_output', destination);
}

const rule = (findRegex, replaceString, trimStrings = []) => ({
  findRegex, replaceString, trimStrings,
  placement: [2], markdownOnly: true, promptOnly: true,
});

test('a numbered groups object retains the display rule input and continues later rules', async () => {
  const format = await canvas([
    rule('Q', 'a'),
    rule('(?<n>x)', '$4'),
    rule('x', 'Y'),
  ]);
  assert.equal(format('Qx'), 'aY');
});

test('capture, named, missing, offset and input references retain their values', async () => {
  const format = await canvas([
    rule('(?<n>x)(y)?', '<$0|$1|$2|$<n>|$<missing>|$3|$4|$99>'),
  ]);
  assert.equal(format('ax'), 'a<x|x||x||1|ax|>');
});

test('prompt groups errors and unrelated display TypeErrors still propagate', async () => {
  const prompt = await canvas([rule('(?<n>x)', '$4')]);
  assert.throws(
    () => prompt('ax', 'prompt'),
    error => error?.name === 'TypeError' && error.message === 'Cannot convert object to primitive value',
  );

  const expected = new TypeError('interrupted while trimming a real capture');
  const format = await canvas([rule('(x)', '$1', ['X'])], window => {
    window.expectedError = expected;
    vm.runInContext(`
      const split = String.prototype.split;
      String.prototype.split = function (separator, limit) {
        if (separator === 'X') throw window.expectedError;
        return split.call(this, separator, limit);
      };
    `, window);
  });
  assert.throws(() => format('x'), error => error === expected);
});
