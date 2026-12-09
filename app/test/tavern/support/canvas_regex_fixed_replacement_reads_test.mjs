import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = readFileSync(process.env.DSH_CANVAS_PAGE, 'utf8');
const tag = '<script nonce="n0nce">';
const start = html.lastIndexOf(tag), end = html.lastIndexOf('</script></body>');
assert.ok(start >= 0 && end > start + tag.length, 'complete production parent script');
const script = html.slice(start + tag.length, end);
const marker = 's235-normal-chat-table';
const text32 = 'X'.repeat(32);
const expected32 = 'a'.repeat(32);

function variable(replacement, version) {
  return {
    target: { scope: 'chat', characterId: null, chatId: 's235-chat',
      messageId: null, messageRef: null, scriptOwner: null },
    version,
    value: { s235Marker: marker, replacement, payload: 'p'.repeat(4096) },
  };
}

async function canvas(replacement) {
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
  assert.equal(calls.length, 1, 'one real request before ready');
  assert.equal(request.type, 'call');
  assert.equal(request.method, 'snapshot');
  assert.ok(request.id !== null && request.id !== undefined);
  const answerId = request.id;
  assert.equal(calls[0].id, answerId);
  window.dsh.answer({
    id: answerId, ok: true,
    result: {
      context: { id: 's235-context', engineEpoch: 's235-epoch', instanceId: 's235-instance',
        chatId: 's235-chat', characterId: null, nodeId: null, script: null },
      engineEpoch: 's235-epoch', lastSeq: 0, pathRevision: 's235-path', messages: [],
      variables: [variable(replacement, 's235-chat-v0')],
      presetId: null, personaId: null, memberCharacterIds: [],
      resourceRefs: { regex: { rules: [{
        effective: true, enabled: true,
        raw: { findRegex: '/X/g', replaceString: '{{getvar::replacement}}', trimStrings: [],
          placement: [2], markdownOnly: true, promptOnly: false, substituteRegex: 0 },
      }] } },
    },
  });
  await ready;
  assert.deepEqual(calls, [{ method: 'snapshot', id: answerId }], 'same sole snapshot completed');
  return { window, calls, answerId, formatCalls: 0 };
}

function formatMeasured(host, text) {
  const hostStringify = JSON.stringify;
  const realmJSON = vm.runInContext('JSON', host.window);
  const descriptor = Object.getOwnPropertyDescriptor(realmJSON, 'stringify');
  const original = descriptor?.value;
  assert.notEqual(realmJSON, JSON, 'counter uses the VM JSON object');
  assert.equal(typeof original, 'function');
  assert.notEqual(original, hostStringify, 'counter uses the VM intrinsic');
  const measured = { markedTableStringifies: 0, returnedJsonUtf8Bytes: 0 };
  let armed = false;
  function countedStringify(...args) {
    const serialized = Reflect.apply(original, this, args);
    const value = args[0];
    if (armed && value !== null && typeof value === 'object' &&
        Object.prototype.hasOwnProperty.call(value, 's235Marker') &&
        value.s235Marker === marker && typeof serialized === 'string') {
      measured.markedTableStringifies += 1;
      measured.returnedJsonUtf8Bytes += Buffer.byteLength(serialized, 'utf8');
    }
    return serialized;
  }
  let result;
  Object.defineProperty(realmJSON, 'stringify', { ...descriptor, value: countedStringify });
  try {
    armed = true;
    host.formatCalls += 1;
    result = host.window.formatAsTavernRegexedString(text, 'ai_output', 'display', { depth: 0 });
  } finally {
    armed = false;
    Object.defineProperty(realmJSON, 'stringify', descriptor);
    assert.deepEqual(Object.getOwnPropertyDescriptor(realmJSON, 'stringify'), descriptor);
    assert.equal(realmJSON.stringify, original);
    assert.equal(JSON.stringify, hostStringify, 'host intrinsic stays unchanged');
  }
  assert.deepEqual(host.calls, [{ method: 'snapshot', id: host.answerId }], 'formatting adds no bridge call');
  return { result, measured };
}

test('one rule reuses a fixed replacement macro across 32 matches', async t => {
  const host = await canvas('a');
  const actual = formatMeasured(host, text32);
  t.diagnostic(JSON.stringify({ scenario: 'normal-32', ...actual.measured }));
  assert.equal(actual.result, expected32);
  assert.equal(host.formatCalls, 1);
  assert.ok(actual.measured.markedTableStringifies <= 1,
    'one rule must not repeatedly stringify the same variable table: ' + actual.measured.markedTableStringifies);
});

test('empty replacements are reused, a later cache value is visible, and no match stays lazy', async t => {
  const host = await canvas('');
  const empty = formatMeasured(host, 'XX');
  // Normal cache delivery updates variables without replacing the regex resource/rule object.
  host.window.dsh.scripts.deliver({
    kind: 'cache', seq: 1,
    delta: {
      baseRevision: 's235-path', newRevision: 's235-path-1', resourceRefs: {},
      removedRefs: [], upsertMessages: [], indexChanges: {},
      variables: [variable('b', 's235-chat-v1')],
    },
  });
  const updated = formatMeasured(host, 'XX');
  const noMatch = formatMeasured(host, 'not matched');
  t.diagnostic(JSON.stringify({
    scenario: 'empty-update-no-match',
    empty: empty.measured, updated: updated.measured, noMatch: noMatch.measured,
  }));
  assert.deepEqual([empty.result, updated.result, noMatch.result], ['', 'bb', 'not matched']);
  assert.equal(host.formatCalls, 3);
  // Evaluate every budget before asserting, after all calls/output/restoration/RPC gates.
  const budgets = {
    emptyAtMostOne: empty.measured.markedTableStringifies <= 1,
    updatedAtMostOne: updated.measured.markedTableStringifies <= 1,
    noMatchCountZero: noMatch.measured.markedTableStringifies === 0,
    noMatchBytesZero: noMatch.measured.returnedJsonUtf8Bytes === 0,
  };
  assert.deepEqual(budgets, {
    emptyAtMostOne: true, updatedAtMostOne: true, noMatchCountZero: true, noMatchBytesZero: true,
  });
});
