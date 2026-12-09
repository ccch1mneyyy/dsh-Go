import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = fs.readFileSync(process.env.DSH_CANVAS_PAGE, 'utf8');
const tag = '<script nonce="n0nce">';
const start = html.lastIndexOf(tag);
const end = html.lastIndexOf('</script></body>');
assert.ok(start >= 0 && end > start, 'the generated canvas contains its parent script');
const script = html.slice(start + tag.length, end);

async function canvas(raw) {
  const requests = [];
  const chat = { children: [], addEventListener() {} };
  const window = {
    setTimeout, clearTimeout, addEventListener() {},
    document: { getElementById: () => chat },
    customElements: { get: () => true },
    IntersectionObserver: class {},
    DshTavern: {
      postMessage: value => {
        const message = JSON.parse(value);
        if (message.type === 'call') requests.push(message);
      },
    },
  };
  window.window = window;
  vm.createContext(window);
  vm.runInContext(script, window);
  const ready = window.dsh.scripts.ready();
  assert.equal(requests.length, 1, 'ready requests one snapshot');
  const request = requests[0];
  assert.equal(request.method, 'snapshot');
  assert.notEqual(request.id, undefined);
  window.dsh.answer({
    id: request.id, ok: true,
    result: {
      messages: [], variables: [], lastSeq: 0, pathRevision: 'r',
      resourceRefs: { regex: { rules: [{ effective: true, raw }] } },
    },
  });
  await ready;
  assert.equal(requests.length, 1, 'ready completes without another request');
  return (text, destination = 'display') =>
    window.formatAsTavernRegexedString(text, 'ai_output', destination);
}

const rule = (findRegex, replaceString) => ({
  findRegex, replaceString, trimStrings: [], placement: [2],
  markdownOnly: true, promptOnly: true,
});

test('missing named captures ignore inherited fields in display and prompt', async () => {
  const format = await canvas(rule(
    '/x/g', '[$<constructor>|$<toString>|$<__proto__>|$<missing>]',
  ));
  const actual = [format('x', 'display'), format('x', 'prompt')];
  assert.deepEqual(actual, ['[|||]', '[|||]']);
});

test('declared named captures and numbered captures remain available', async () => {
  const format = await canvas(rule(
    '/(?<constructor>a)(?<toString>b)(?<__proto__>c)(?<missing>d)/g',
    '[$<constructor>|$<toString>|$<__proto__>|$<missing>|$1]',
  ));
  assert.equal(format('abcd', 'display'), '[a|b|c|d|a]');
});
