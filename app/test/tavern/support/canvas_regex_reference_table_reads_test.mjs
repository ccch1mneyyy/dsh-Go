import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = readFileSync(process.env.DSH_CANVAS_PAGE, 'utf8');
const tag = '<script nonce="n0nce">';
const start = html.lastIndexOf(tag), end = html.lastIndexOf('</script></body>');
assert.ok(start >= 0 && end > start + tag.length, 'complete production parent script');
const script = html.slice(start + tag.length, end);
const marker = 'reference-macro-table-reads';
const text32 = Array.from({ length: 32 }, (_, i) => i % 2 ? 'Xb' : 'Xa').join(' ');
const expected32 = Array.from({ length: 32 }, (_, i) => i % 2 ? 'B' : 'A').join(' ');

function variable(a, b, version) {
  return {
    target: { scope: 'chat', characterId: null, chatId: 's240-chat',
      messageId: null, messageRef: null, scriptOwner: null },
    version,
    value: { s240Marker: marker, a, b, payload: 'p'.repeat(4096) },
  };
}

function rule(findRegex, replaceString) {
  return {
    effective: true, enabled: true,
    raw: { findRegex, replaceString, trimStrings: [],
      placement: [2], markdownOnly: true, promptOnly: false, substituteRegex: 0 },
  };
}

async function canvas(captureMacros = false) {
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
  const rules = [rule('/X([ab])/g', '{{getvar::$1}}')];
  // This rule has no macro in its replacement template; its capture supplies one.
  if (captureMacros) rules.push(rule('/(\\{\\{getvar::[ab]\\}\\})/g', '$1'));
  window.dsh.answer({
    id: answerId, ok: true,
    result: {
      context: { id: 's240-context', engineEpoch: 's240-epoch', instanceId: 's240-instance',
        chatId: 's240-chat', characterId: null, nodeId: null, script: null },
      engineEpoch: 's240-epoch', lastSeq: 0, pathRevision: 's240-path', messages: [],
      variables: [variable('A', 'B', 's240-chat-v0')],
      presetId: null, personaId: null, memberCharacterIds: [],
      resourceRefs: { regex: { rules } },
    },
  });
  await ready;
  assert.deepEqual(calls, [{ method: 'snapshot', id: answerId }], 'same sole snapshot completed');
  return { window, calls, answerId, formatCalls: 0, macroCalls: 0 };
}

function measuredCall(host, invoke) {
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
        Object.prototype.hasOwnProperty.call(value, 's240Marker') &&
        value.s240Marker === marker && typeof serialized === 'string') {
      measured.markedTableStringifies += 1;
      measured.returnedJsonUtf8Bytes += Buffer.byteLength(serialized, 'utf8');
    }
    return serialized;
  }
  let result;
  Object.defineProperty(realmJSON, 'stringify', { ...descriptor, value: countedStringify });
  try {
    armed = true;
    result = invoke();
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

function formatMeasured(host, text) {
  return measuredCall(host, () => {
    host.formatCalls += 1;
    return host.window.formatAsTavernRegexedString(text, 'ai_output', 'display', { depth: 0 });
  });
}

function macroMeasured(host, text, extra) {
  return measuredCall(host, () => {
    host.macroCalls += 1;
    return host.window.substitudeMacros(text, extra);
  });
}

test('capture-dependent macros reuse one table while choosing different fields', async t => {
  const host = await canvas();
  const actual = formatMeasured(host, text32);
  assert.equal(actual.result, expected32);
  assert.equal(host.formatCalls, 1);
  assert.equal(host.macroCalls, 0);
  t.diagnostic(JSON.stringify({ scenario: 'alternating-32', ...actual }));
  assert.ok(actual.measured.markedTableStringifies <= 1,
    'one rule must not repeatedly stringify the same variable table: ' + actual.measured.markedTableStringifies);
});

test('later cache data, unmatched text, captured macros and the public extra argument keep their contracts', async t => {
  const host = await canvas(true);
  const before = formatMeasured(host, 'Xa Xb');
  // A normal variable delta with no resources retains the actual regex/rule objects.
  host.window.dsh.scripts.deliver({
    kind: 'cache', seq: 1,
    delta: {
      baseRevision: 's240-path', newRevision: 's240-path-1', resourceRefs: {},
      removedRefs: [], upsertMessages: [], indexChanges: {},
      variables: [variable('C', 'D', 's240-chat-v1')],
    },
  });
  const updated = formatMeasured(host, 'Xa Xb');
  const noMatch = formatMeasured(host, 'not matched');
  const captured = formatMeasured(host, '{{getvar::a}} {{getvar::b}}');
  const extra = { chat: { a: 'wrong-a', b: 'wrong-b' } };
  const publicMacro = macroMeasured(host, '{{getvar::a}}/{{getvar::b}}', extra);
  assert.deepEqual([before.result, updated.result, noMatch.result, captured.result, publicMacro.result],
    ['A B', 'C D', 'not matched', 'C D', 'C/D']);
  assert.equal(host.window.substitudeMacros.length, 1, 'public entry remains single-argument');
  assert.deepEqual(extra, { chat: { a: 'wrong-a', b: 'wrong-b' } });
  assert.equal(host.formatCalls, 4);
  assert.equal(host.macroCalls, 1);
  t.diagnostic(JSON.stringify({
    scenario: 'update-no-match-captured-macro-public-extra',
    before, updated, noMatch, captured, publicMacro,
  }));
  // All calls, value checks, restoration/RPC gates and diagnostics precede the budgets.
  const budgets = {
    beforeAtMostOne: before.measured.markedTableStringifies <= 1,
    updatedAtMostOne: updated.measured.markedTableStringifies <= 1,
    capturedAtMostOne: captured.measured.markedTableStringifies <= 1,
    publicAtMostOne: publicMacro.measured.markedTableStringifies <= 1,
    noMatchCountZero: noMatch.measured.markedTableStringifies === 0,
    noMatchBytesZero: noMatch.measured.returnedJsonUtf8Bytes === 0,
  };
  assert.deepEqual(budgets, {
    beforeAtMostOne: true, updatedAtMostOne: true, capturedAtMostOne: true,
    publicAtMostOne: true, noMatchCountZero: true, noMatchBytesZero: true,
  });
});
