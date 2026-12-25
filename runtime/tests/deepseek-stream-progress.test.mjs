// Real adapter, parser, translator and watchdog; only fetch and the timer clock are synthetic.
import assert from 'node:assert/strict';
import { setImmediate as flush } from 'node:timers/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import test from 'node:test';

const prefix = process.env.DSH_TEST_PREFIX ?? process.env.DSH_PREFIX;
if (!prefix) throw Error('Set DSH_TEST_PREFIX or DSH_PREFIX to the prepared runtime');
const { DeepSeekAdapter, resolveAdapterOptions } = await import(pathToFileURL(resolve(prefix,
  'node_modules/@deepseek-ai/dsh-llm-deepseek/lib/index.js')));
const frame = (type, fields = {}) => 'data: ' + JSON.stringify({ type, ...fields }) + '\n\n';
const start = frame('message_start', { message: {} });
const thinking = frame('content_block_start', { index: 0, content_block: { type: 'thinking', thinking: '' } });
const finish = frame('content_block_stop', { index: 0 }) +
  frame('message_delta', { delta: { stop_reason: 'end_turn' } }) + frame('message_stop');

async function fixture(t, purpose) {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const connection = resolveAdapterOptions({ streamIdleTimeoutMs: 100 });
  const adapter = new DeepSeekAdapter({ options: () => connection, resolveAuth: async () => ({ headers: {} }),
    resolveUserId: () => 'fixture', prepareExtensions: async () => ({ fields: {}, accept: async () => {} }) });
  const ready = Promise.withResolvers(), caller = new AbortController(), chunks = [];
  let input, error, done = false, calls = 0;
  t.mock.method(globalThis, 'fetch', async (_url, init) => {
    calls++;
    return new Response(new ReadableStream({ start(c) {
      input = c; init.signal.addEventListener('abort', () => c.error(init.signal.reason), { once: true });
      ready.resolve();
    } }));
  });
  const collected = (async () => {
    try {
      for await (const c of adapter.stream({ provider: 'fixture', model: 'deepseek-flash', purpose,
        signal: caller.signal, messages: [{ role: 'user', content: [{ type: 'text', text: 'fixture' }] }] })) chunks.push(c);
    } catch (cause) { error = cause; } finally { done = true; }
  })();
  t.after(async () => { caller.abort(); await collected; assert.equal(calls, 1); });
  await Promise.race([ready.promise, collected.then(() => { throw error ?? Error('fetch not entered'); })]); await flush();
  return {
    async send(text) { input.enqueue(new TextEncoder().encode(text)); await flush(); },
    async advance(ms) { t.mock.timers.tick(ms); await flush(); },
    abort() { caller.abort(); }, get done() { return done; }, get code() { return error?.code; }, chunks,
  };
}

for (const [name, signal, purpose] of [
  ['SSE comments', ': keepalive\n\n'], ['ping during auto review', frame('ping'), 'auto-review'],
  ['ignored future event', frame('future_provider_notice')],
]) {
  test(name + ' cannot postpone the existing idle deadline', async t => {
    const s = await fixture(t, purpose);
    for (let i = 0; i < 3; ++i) { await s.advance(30); await s.send(signal); }
    assert.equal(s.done, false);
    await s.advance(10);
    assert.equal(s.code, 'TIMEOUT'); assert.deepEqual(s.chunks, []);
  });
}

test('actual signature progress keeps a long message alive; no whole-call time limit', async t => {
  const s = await fixture(t);
  await s.advance(75); await s.send(frame('ping') + start + thinking);
  for (let i = 0; i < 3; ++i) {
    await s.advance(75);
    await s.send(frame('content_block_delta', { index: 0, delta: { type: 'signature_delta', signature: 's' } }));
  }
  await s.advance(75); await s.send(finish);
  assert.ok(s.done); assert.equal(s.code, undefined);
  assert.equal(s.chunks.at(-1)?.type, 'finish');
});

test('caller cancellation is not a fabricated timeout or finish', async t => {
  const s = await fixture(t);
  await s.send(frame('ping')); await s.advance(25); s.abort(); await flush();
  assert.equal(s.code, 'ABORTED'); assert.deepEqual(s.chunks, []);
});
