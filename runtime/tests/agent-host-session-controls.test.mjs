import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { AgentHub as HostHub } from '../agent-host/lib/agents/hub.js';
import { createAgentCommands as hostCommands, runAgentCommand as hostRun } from '../agent-host/lib/agents/commands.js';
import { AgentHub as BridgeHub } from '../bridge/dsh-go-bridge/lib/agents/hub.js';
import { createAgentCommands as bridgeCommands, runAgentCommand as bridgeRun } from '../bridge/dsh-go-bridge/lib/agents/commands.js';

const tick = () => new Promise(resolve => setImmediate(resolve));
const ok = reply => { assert.equal(reply.ok, true, JSON.stringify(reply.error)); return reply.result; };

function fixture(t, Hub, commands, run) {
  const root = mkdtempSync(join(tmpdir(), 'agent-session-controls-'));
  const sessions = new Map();
  const backend = id => ({ id, descriptor: { label: id }, detect: async () => ({ installed: true }), async open(target) {
    const listeners = new Set(), key = `${id}/${target.sessionId}`;
    const session = {
      ref: { backendId: id, sessionId: target.sessionId }, cwd: root, status: 'running', capabilities: {},
      history: async () => [],
      subscribe(listener) { listeners.add(listener); return () => listeners.delete(listener); },
      emit(events) { for (const listener of listeners) listener(events); },
      async dispose() { await session.block; session.status = 'disposed'; },
    };
    sessions.set(key, session);
    return session;
  } });
  const hub = new Hub({ dataRoot: root, maxLive: 8, load: async () => ({
    claudeBackend: backend('claude'), codexBackend: backend('codex'), ACP_PRESETS: [],
  }) });
  const ops = commands(hub);
  t.after(async () => { await hub.dispose(); rmSync(root, { recursive: true, force: true }); });
  return { hub, sessions, call: message => run(ops, message),
    open: (backendId, sessionId) => hub.start({ backendId, target: { kind: 'resume', sessionId, cwd: root } }) };
}

for (const [name, Hub, commands, run] of [['host', HostHub, hostCommands, hostRun], ['bridge', BridgeHub, bridgeCommands, bridgeRun]]) {
  test(`${name}: negotiated agent window pages retained turns without splitting live work`, async t => {
    const f = fixture(t, Hub, commands, run), key = await f.open('codex', 'window');
    const session = f.sessions.get(key);
    session.emit([{ type: 'session.title', title: 'keep' }]);
    for (let turn = 1; turn <= 100; turn++) session.emit([
      { type: 'turn.start', turn }, { type: 'user.message', id: `u${turn}`, text: '问题'.repeat(50) },
      { type: 'assistant.message', blocks: [{ type: 'text', text: '回答'.repeat(100) }] }, { type: 'turn.end', turn },
    ]);
    session.emit([
      { type: 'turn.start', turn: 101 }, { type: 'tool.call', callId: 't' },
      { type: 'tool.output', callId: 't', text: 'progress' },
      { type: 'permission.request', request: { requestId: 'r', callId: 't' } },
      { type: 'assistant.delta', attemptId: 'a', text: 'draft' },
    ]);
    const legacy = ok(await f.call({ op: 'attach', key }));
    const view = ok(await f.call({ op: 'attach', key, feed: true, window: 30 }));
    assert.equal(view.activeTurn.turn, 101);
    assert.equal(view.window.seed[0].title, 'keep');
    const feed = f.hub.node.feeds.get(`s/${key}`);
    const tail = feed.after(view.window.before - 1);
    let events = tail.map(([, e]) => e).filter(e => !e.type.startsWith('host.'));
    assert.equal(events[0].turn, 72);
    const snapshot = ok(await f.call({ op: 'attach', key, window: 30 }));
    assert.deepEqual(snapshot.events, events);
    assert.deepEqual(snapshot.window, view.window);
    assert.deepEqual(events.slice(-4).map(e => e.type), ['tool.call', 'tool.output', 'permission.request', 'assistant.delta']);
    const bytes = obj => Buffer.byteLength(JSON.stringify(obj));
    t.diagnostic(`UTF-8 legacy=${bytes(legacy)} window(view+feed)=${bytes(view) + bytes(tail)}`);
    assert.ok(bytes(view) + bytes(tail) < bytes(legacy) / 3);
    session.emit([{ type: 'notice', text: 'after' }]);
    let cursor = view.window;
    while (cursor) {
      const page = ok(await f.call({ op: 'agent-history', key, epoch: cursor.epoch, before: cursor.before }));
      events = [...page.events, ...events];
      cursor = page.window;
    }
    assert.deepEqual(events, legacy.events);
    assert.equal((await f.call({ op: 'agent-history', key, epoch: 'old', before: 30 })).ok, false);
  });

  test(`${name}: window preserves promotion progress but drops completed re-keyed lanes`, async t => {
    const f = fixture(t, Hub, commands, run), key = await f.open('codex', 'lanes');
    const active = [
      { type: 'subagent.start', agentId: 'live', parentCallId: 'tool' },
      { type: 'subagent.progress', agentId: 'live', lastTool: 'read', summary: 'working', usage: { total: 12 } },
      { type: 'subagent.start', agentId: 'live', parentCallId: 'tool', background: true },
    ];
    f.sessions.get(key).emit([
      { type: 'subagent.start', agentId: 'call', parentCallId: 'call' },
      { type: 'subagent.start', agentId: 'task', parentCallId: 'call' },
      { type: 'subagent.end', agentId: 'task' },
      ...active,
      ...Array.from({ length: 31 }, (_, i) => ({ type: 'user.message', id: `u${i}`, text: 'same' })),
    ]);
    const { window } = ok(await f.call({ op: 'attach', key, feed: true, window: 30 }));
    assert.deepEqual(window.seed.filter(e => e.type.startsWith('subagent.')).map(({ seq, ...event }) => event), active);
  });

  test(`${name}: unnumbered messages page by position with pending state from before the cut`, async t => {
    const f = fixture(t, Hub, commands, run), key = await f.open('codex', 'messages');
    f.sessions.get(key).emit([
      { type: 'tool.call', callId: 't' },
      { type: 'permission.request', request: { requestId: 'p', callId: 't' } },
      { type: 'subagent.start', agentId: 'a', parentCallId: 't' },
      { type: 'subagent.progress', agentId: 'a', summary: 'running' },
      { type: 'subagent.start', agentId: 'b' },
      { type: 'subagent.start', agentId: 'done' },
      { type: 'subagent.end', agentId: 'done' },
      ...Array.from({ length: 31 }, (_, i) => ({ type: 'user.message', id: `u${i}`, text: 'same' })),
    ]);
    const snapshot = ok(await f.call({ op: 'open', backend: 'codex', window: 30, target: { kind: 'resume', sessionId: 'messages' } }));
    assert.equal(snapshot.events.length, 30);
    assert.equal(snapshot.events[0].id, 'u1');
    assert.deepEqual(snapshot.window.seed.map(e => e.type), ['tool.call', 'permission.request', 'subagent.start', 'subagent.progress', 'subagent.start']);
    assert.deepEqual(snapshot.window.seed.slice(2).map(e => e.agentId), ['a', 'a', 'b']);
    const page = ok(await f.call({ op: 'agent-history', key, ...snapshot.window }));
    assert.equal(page.events.at(-1).id, 'u0');
    assert.equal(page.window, undefined);
  });

  test(`${name}: live status reports instance start, activity and attached observer count`, async t => {
    t.mock.timers.enable({ apis: ['Date'], now: 1000 });
    const f = fixture(t, Hub, commands, run);
    const key = await f.open('codex', 'saved');
    const view = async () => ok(await f.call({ op: 'list' })).live[0];
    let row = await view();
    assert.equal(row.startedAt, 1000);
    assert.equal(row.lastActive, 1000);
    assert.equal(row.clients, 0);
    t.mock.timers.tick(10);
    const first = f.hub.attach(key, () => {});
    t.mock.timers.tick(10);
    const second = f.hub.attach(key, () => {});
    row = await view();
    assert.equal(row.clients, 2);
    assert.equal(row.lastActive, 1020);
    assert.equal(row.startedAt, 1000);
    t.mock.timers.tick(10);
    first.detach();
    assert.equal((await view()).clients, 1);
    t.mock.timers.tick(10);
    f.sessions.get(key).emit([{ type: 'session.title', title: 'active', source: 'auto' }]);
    row = await view();
    assert.equal(row.lastActive, 1040);
    assert.equal(row.startedAt, 1000);
    second.detach();
    await f.hub.close(key);
    t.mock.timers.tick(10);
    await f.open('codex', 'saved');
    row = await view();
    assert.equal(row.startedAt, 1050);
    assert.equal(row.clients, 0);
  });

  test(`${name}: close-all filters a backend, closes busy sessions and waits for disposal`, async t => {
    const f = fixture(t, Hub, commands, run);
    const keys = [await f.open('codex', 'one'), await f.open('codex', 'two'), await f.open('claude', 'other')];
    const observed = new Map(keys.map(key => [key, []]));
    for (const key of keys) f.hub.attach(key, message => observed.get(key).push(message));
    const gate = Promise.withResolvers();
    f.sessions.get(keys[0]).block = gate.promise;
    let settled = false, reply;
    const closing = f.call({ op: 'close-all', backend: 'codex' }).then(value => { settled = true; return value; });
    try {
      await tick();
      assert.equal(settled, false);
      assert.deepEqual(f.hub.liveSessions().map(row => row.key), [keys[2]]);
      for (const key of keys.slice(0, 2)) assert.deepEqual(observed.get(key), [{ op: 'closed', key, reason: 'closed' }]);
      assert.deepEqual(observed.get(keys[2]), []);
    } finally { gate.resolve(); reply = await closing; }
    assert.deepEqual(ok(reply), { closed: 2 });
    for (const key of keys.slice(0, 2)) assert.equal(f.sessions.get(key).status, 'disposed');
    assert.equal(f.sessions.get(keys[2]).status, 'running');
    assert.deepEqual(ok(await f.call({ op: 'close-all' })), { closed: 1 });
    assert.deepEqual(f.hub.liveSessions(), []);
    assert.deepEqual(ok(await f.call({ op: 'close-all' })), { closed: 0 });
  });

  test(`${name}: close-all waits for a captured session closed by another observer callback`, async t => {
    const f = fixture(t, Hub, commands, run);
    const first = await f.open('codex', 'first');
    const second = await f.open('codex', 'second');
    const gate = Promise.withResolvers();
    f.sessions.get(second).block = gate.promise;
    let nested, settled = false, reply;
    f.hub.attach(first, message => {
      if (message.op === 'closed') nested = f.hub.close(second);
    });
    const closing = f.call({ op: 'close-all' }).then(value => { settled = true; return value; });
    try {
      await tick();
      assert.ok(nested);
      assert.deepEqual(f.hub.liveSessions(), []);
      assert.equal(f.sessions.get(second).status, 'running');
      assert.equal(settled, false);
    } finally {
      gate.resolve();
      reply = await closing;
      await nested;
    }
    assert.deepEqual(ok(reply), { closed: 2 });
    assert.equal(f.sessions.get(second).status, 'disposed');
  });

  test(`${name}: a malformed close-all filter cannot turn into closing every session`, async t => {
    const f = fixture(t, Hub, commands, run);
    const key = await f.open('codex', 'keep');
    for (const backend of [null, '']) {
      const reply = await f.call({ op: 'close-all', backend });
      assert.equal(reply.ok, false);
      assert.equal(reply.error.code, 'bad-request');
      assert.equal(f.hub.liveSessions()[0].key, key);
    }
    assert.deepEqual(ok(await f.call({ op: 'close-all', backend: 'unknown' })), { closed: 0 });
    assert.equal(f.sessions.get(key).status, 'running');
  });
}
