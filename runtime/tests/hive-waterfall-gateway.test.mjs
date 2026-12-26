// The packaged gateway's real registry, delivery, cancellation and replay paths.
// Only the engine context and client identities are in-memory fixtures.
import assert from 'node:assert/strict';
import { join } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { mountDshPeer } from '../bridge/dsh-go-bridge/lib/agents/dsh-peer.js';

const prefix = process.env.DSH_PREFIX;
test('a settled hive waterfall cancels both gateway clients and cannot be replayed on reconnect',
  { skip: !prefix, timeout: 5000 }, async t => {
    const load = name => import(pathToFileURL(join(prefix, 'node_modules', '@deepseek-ai', name, 'lib/index.js')));
    const { TypertGatewayService } = await load('dsh-api-gateway');
    const { Context } = await load('cordis');
    // No real transport, runtime, model or identity: use the actual dispatch methods in isolation.
    const gateway = Object.assign(Object.create(TypertGatewayService.prototype), {
      remoteEventClients: new Map(), pendingRemoteEvents: new Map(),
      remoteEvents: { lifetime: new AbortController(), host: { home: '/fixture' } },
    });
    const cordis = new Context();
    const ctx = {
      on: cordis.on.bind(cordis),
      get: name => name === 'typertGateway' ? gateway : undefined,
    };
    const peer = mountDshPeer(ctx, { getPeers: () => undefined, wanted: () => true });
    const session = { id: 's', header: { origin: 'user' } }, agent = { session };
    const gate = Promise.withResolvers(), parent = new AbortController();
    const q = Object.freeze({ agent, signal: parent.signal, questions: [{ id: 'q', question: 'One?', options: [] }] });
    const late = Object.freeze({ ...q });
    const a = Object.freeze({ agent, signal: parent.signal, toolName: 'fixture' });
    for (const event of ['user-questions/request', 'approval/request']) ctx.on(event, async request => {
      if (request === late) await gate.promise; // the hive can finish before the gateway even starts
      return new Promise((resolve, reject) => gateway.startRemoteEvent({
        event, request, context: { subject: agent, agentId: 's', value: { effect: setup => setup() } },
        resolve: outcome => resolve(outcome.value), reject,
      }));
    });
    const clients = [];
    const connect = async () => {
      const end = new AbortController();
      const stream = gateway.openRemoteEvents({ args: {} }, end.signal, {
        principal: { kind: 'owner' }, signal: end.signal,
      });
      const ready = (await stream.next()).value;
      clients.push({ end, stream });
      return { ready, read: async () => (await stream.next()).value };
    };
    t.after(async () => {
      for (const { end, stream } of clients) { end.abort(); await stream.return(); }
    });
    const one = await connect(), two = await connect();
    const fallback = () => { throw Error('unexpected waterfall fallback'); };
    const result = cordis.waterfall('user-questions/request', q, fallback);
    const permission = cordis.waterfall('approval/request', a, fallback);
    const opened = await one.read(), remaining = await one.read();
    assert.equal(opened.event, 'user-questions/request');
    assert.equal(remaining.event, 'approval/request');
    assert.deepEqual([(await two.read()).eventId, (await two.read()).eventId], [opened.eventId, remaining.eventId]);
    await peer.driver.answer('dsh/s', 'r1', { text: 'blue' });
    assert.deepEqual(await result, { answers: [{ id: 'q', selected: [], custom: 'blue' }] });
    assert.deepEqual(gateway.getPendingRemoteEvents().map(e => e.event), ['approval/request']);
    for (const c of [one, two]) assert.deepEqual(await c.read(), { type: 'cancel', eventId: opened.eventId });
    const three = await connect();
    assert.equal((await three.read()).eventId, remaining.eventId, 'only the unrelated live request is redelivered');
    gateway.receiveRemoteEventResult(gateway.remoteEventClients.get(three.ready.clientId), {
      eventId: remaining.eventId, outcome: { kind: 'result', value: 'rejected' },
    });
    assert.equal(await permission, 'rejected', 'chat-first still returns its decision to the engine');
    assert.deepEqual(await peer.driver.answer('dsh/s', 'r2', { option: 'allowed-once' }), { already: true });
    const pending = cordis.waterfall('user-questions/request', late, fallback);
    await peer.driver.answer('dsh/s', 'r3', { text: 'red' });
    assert.equal((await pending).answers[0].custom, 'red');
    gate.resolve(); await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(gateway.getPendingRemoteEvents(), [], 'no ghost delivery from a delayed handler');
    assert.equal(parent.signal.aborted, false);
  });
