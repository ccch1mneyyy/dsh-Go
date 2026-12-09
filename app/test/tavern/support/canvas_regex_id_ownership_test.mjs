import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = readFileSync(process.env.DSH_REGEX_ID_PAGE, 'utf8');
const tag = '<script nonce="n0nce">';
const start = html.lastIndexOf(tag), end = html.lastIndexOf('</script></body>');
assert.ok(start >= 0 && end > start + tag.length);
const script = html.slice(start + tag.length, end);
const clone = value => JSON.parse(JSON.stringify(value));

function inputs(kind) {
  const raw = {
    id: 'constructor', scriptName: kind + ' identity', findRegex: '/x/g',
    replaceString: 'y', trimStrings: [], placement: [2], disabled: false,
    markdownOnly: true, promptOnly: false, runOnEdit: false, substituteRegex: 0,
    minDepth: null, maxDepth: null, foreign_rule: { keep: kind + '-only' },
  };
  const managed = kind === 'managed';
  const engineId = 'managed-rule-1';
  const sourceRef = managed
    ? { kind: 'managedGlobal', scope: 'global', resourceId: engineId, index: 0,
        writeTarget: { kind: 'globalLibrary' } }
    : { kind: 'inlineGlobal', scope: 'global', field: 'globalRegexScripts',
        index: 0, version: 'inline-view-1', writeTarget: { kind: 'globalInline' } };
  const snapshot = {
    context: { id: 'regex-id-context', engineEpoch: 'regex-id-epoch',
      instanceId: 'regex-id-instance', chatId: 'regex-id-chat',
      characterId: null, nodeId: null, script: null },
    engineEpoch: 'regex-id-epoch', lastSeq: 0, pathRevision: 'regex-id-path',
    messages: [], presetId: null, personaId: null, memberCharacterIds: [],
    variables: ['chat', 'global'].map(scope => ({
      target: { scope, characterId: null, chatId: scope === 'chat' ? 'regex-id-chat' : null,
        messageId: null, messageRef: null, scriptOwner: null },
      version: scope + '-v0', value: {},
    })),
    resourceRefs: { regex: { version: 'regex-v1', rules: [{
      source: 'global', sourceRef, stId: 'constructor', raw,
      ...(managed ? { engineId } : {}), enabled: true, effective: true, diagnostics: [],
    }], issues: [] } },
  };
  const reads = {
    globalLibrary: {
      target: { kind: 'globalLibrary' }, version: 'library-v1',
      source: { kind: 'managedGlobal', scope: 'global', field: 'scripts', present: true },
      items: managed ? [{ engineId, raw }] : [], diagnostics: [],
    },
    globalInline: {
      target: { kind: 'globalInline' }, version: 'inline-v1',
      source: { kind: 'inlineGlobal', scope: 'global', field: 'globalRegexScripts',
        present: true, isNull: false },
      items: managed ? [] : [{ raw }], diagnostics: [],
    },
  };
  return { raw, engineId, snapshot, reads };
}

async function firstWrite(kind) {
  const input = inputs(kind);
  const calls = [], pending = [], answered = new Set();
  const chat = { children: [], addEventListener() {} };
  const w = {
    setTimeout, clearTimeout, addEventListener() {},
    document: { getElementById: () => chat },
    customElements: { get: () => true }, IntersectionObserver: class {},
    DshTavern: { postMessage(value) {
      const message = JSON.parse(value);
      // Production ready/audioNow notifications are not RPC calls.
      if (message.type === 'call') { calls.push(message); pending.push(message); }
    } },
  };
  w.window = w;
  vm.createContext(w);
  vm.runInContext(script, w);
  async function next(method) {
    await new Promise(resolve => setImmediate(resolve));
    const request = pending.shift();
    assert.equal(request?.method, method);
    assert.ok(request.id != null);
    assert.equal(calls.filter(x => x.id === request.id).length, 1);
    return request;
  }
  function answer(request, ok, value) {
    assert.ok(calls.includes(request));
    assert.ok(!answered.has(request.id));
    answered.add(request.id);
    w.dsh.answer({ id: request.id, ok, [ok ? 'result' : 'error']: value });
  }

  const ready = w.dsh.scripts.ready();
  const initial = await next('snapshot');
  assert.equal(calls.length, 1);
  answer(initial, true, input.snapshot);
  await ready;
  assert.equal(calls.length, 1);
  assert.equal(pending.length, 0);

  // Exactly one public getter and one public replace, with its original array.
  const list = w.getTavernRegexes({ type: 'global' });
  assert.equal(list.length, 1);
  assert.equal(list[0].id, 'constructor');
  assert.equal(list[0].scope, 'global');
  assert.equal(list[0].find_regex, '/x/g');
  assert.equal(list[0].replace_string, 'y');
  assert.equal(list[0].enabled, true);
  assert.equal(list[0].source.ai_output, true);
  assert.equal(list[0].destination.display, true);
  assert.equal(calls.length, 1);
  const promise = w.replaceTavernRegexes(list, { type: 'global' });
  const settled = Promise.resolve(promise).then(
    value => ({ kind: 'resolved', value }),
    error => ({ kind: 'rejected', error }),
  );
  const reads = [await next('readTavernRegexesForWrite'), await next('readTavernRegexesForWrite')];
  assert.deepEqual(reads.map(x => x.params.target.kind).sort(), ['globalInline', 'globalLibrary']);
  assert.equal(calls.length, 3);
  assert.equal(pending.length, 0);
  for (const request of reads) {
    const target = request.params.target.kind;
    assert.deepEqual(request.params, { target: { kind: target } });
    answer(request, true, input.reads[target]);
  }
  const first = await next('replaceTavernRegexes');
  assert.equal(calls.length, 4);
  assert.deepEqual(first.params.target, { kind: 'globalLibrary' });
  assert.equal(first.params.expectedVersion, input.reads.globalLibrary.version);
  assert.ok(Array.isArray(first.params.items));
  const payload = clone(first.params);

  // Settle the real public Promise before checking the payload.
  // No native write is accepted and no later inline write is simulated.
  const cleanup = { code: 'revisionConflict', message: 'Controlled cleanup; no write accepted.',
    committed: false, fieldPath: null };
  answer(first, false, cleanup);
  const outcome = await settled;
  assert.equal(outcome.kind, 'rejected');
  assert.equal(outcome.error.code, cleanup.code);
  assert.equal(outcome.error.message, cleanup.message);
  assert.equal(outcome.error.committed, false);
  assert.equal(outcome.error.fieldPath, null);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(calls.length, 4);
  assert.equal(pending.length, 0);
  assert.equal(answered.size, 4);
  assert.equal(new Set(calls.map(x => x.id)).size, 4);
  assert.deepEqual(calls.map(x => x.method), [
    'snapshot', 'readTavernRegexesForWrite', 'readTavernRegexesForWrite', 'replaceTavernRegexes',
  ]);
  return { payload, input };
}

test('an inline constructor id is absent from the managed-library write', async () => {
  const { payload } = await firstWrite('inline');
  assert.deepEqual(payload.items, []);
});

test('a managed constructor id retains its engine identity and original raw fields', async () => {
  const { payload, input } = await firstWrite('managed');
  assert.deepEqual(payload.items, [{ engineId: input.engineId, raw: input.raw }]);
});
