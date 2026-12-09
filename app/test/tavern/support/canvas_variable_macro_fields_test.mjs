import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = readFileSync(process.env.DSH_CANVAS_PAGE, 'utf8');
const tag = '<script nonce="n0nce">';
const start = html.lastIndexOf(tag), end = html.lastIndexOf('</script></body>');
assert.ok(start >= 0 && end > start + tag.length, 'complete parent script markers');
const script = html.slice(start + tag.length, end);

async function canvas(chatValue, globalValue) {
  let request;
  const calls = [];
  const chat = { children: [], addEventListener() {} };
  const window = {
    setTimeout, clearTimeout, addEventListener() {},
    document: { getElementById: () => chat },
    customElements: { get: () => true },
    IntersectionObserver: class {},
    DshTavern: { postMessage: value => {
      request = JSON.parse(value);
      if (request.type === 'call') calls.push({ method: request.method, id: request.id });
    } },
  };
  window.window = window;
  vm.createContext(window);
  vm.runInContext(script, window);
  const ready = window.dsh.scripts.ready();
  assert.equal(calls.length, 1, 'only one bridge call before snapshot answer');
  assert.equal(request.type, 'call');
  assert.equal(request.method, 'snapshot');
  assert.ok(request.id !== null && request.id !== undefined, 'snapshot has an actual id');
  assert.equal(calls[0].id, request.id);
  const answerId = request.id;
  const variable = (scope, value) => ({
    target: { scope, characterId: null, chatId: scope === 'chat' ? 's220-chat' : null,
      messageId: null, messageRef: null, scriptOwner: null },
    version: 's220-' + scope + '-v0', value,
  });
  window.dsh.answer({
    id: answerId, ok: true,
    result: {
      context: { id: 's220-context', engineEpoch: 's220-epoch', instanceId: 's220-instance',
        chatId: 's220-chat', characterId: null, nodeId: null, script: null },
      engineEpoch: 's220-epoch', lastSeq: 0, pathRevision: 's220-path', messages: [],
      variables: [variable('chat', chatValue), variable('global', globalValue)],
      presetId: null, personaId: null, memberCharacterIds: [], resourceRefs: { regex: { rules: [] } },
    },
  });
  await ready;
  assert.deepEqual(calls, [{ method: 'snapshot', id: answerId }], 'ready completed with the same sole request');
  return { window, calls, answerId };
}

test('missing chat and global macro names do not read inherited object fields', async () => {
  const { window, calls, answerId } = await canvas({}, {});
  const text = '[{{getvar::constructor}}|{{getvar::toString}}|{{getvar::__proto__}}|{{getvar::missing}}]' +
    '|[{{getglobalvar::constructor}}|{{getglobalvar::toString}}|{{getglobalvar::__proto__}}|{{getglobalvar::missing}}]';
  const result = window.substitudeMacros(text);
  assert.deepEqual(calls, [{ method: 'snapshot', id: answerId }], 'macro reads add no bridge call');
  assert.equal(result, '[|||]|[|||]');
});

test('own variable names retain their scope and original value conversion', async () => {
  const { window, calls, answerId } = await canvas({
    constructor: 'chat-value', toString: 0, hasOwnProperty: false, nil: null, object: { ok: 1 },
  }, { constructor: 'global-value' });
  const result = window.substitudeMacros(
    '{{getvar::constructor}}|{{getvar::toString}}|{{getvar::hasOwnProperty}}|' +
    '{{getvar::nil}}|{{getvar::object}}|{{getglobalvar::constructor}}',
  );
  assert.deepEqual(calls, [{ method: 'snapshot', id: answerId }], 'macro reads add no bridge call');
  assert.equal(result, 'chat-value|0|false|null|{"ok":1}|global-value');
});
