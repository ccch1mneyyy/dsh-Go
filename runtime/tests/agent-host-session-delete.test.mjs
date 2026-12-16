// Deleting a saved session through the backend's own catalog: a live idle
// session is closed before its store is touched, a running one is refused,
// and a backend without a delete keeps its row.
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { AgentHub as HostHub } from '../agent-host/lib/agents/hub.js';
import { createAgentCommands as hostCommands, runAgentCommand as hostRun } from '../agent-host/lib/agents/commands.js';
import { AgentHub as BridgeHub } from '../bridge/dsh-go-bridge/lib/agents/hub.js';
import { createAgentCommands as bridgeCommands, runAgentCommand as bridgeRun } from '../bridge/dsh-go-bridge/lib/agents/commands.js';

const ok = reply => { assert.equal(reply.ok, true, JSON.stringify(reply.error)); return reply.result; };
const failed = (reply, code) => { assert.equal(reply.ok, false); assert.equal(reply.error.code, code, reply.error.message); };

function fixture(t, Hub, commands, run) {
  const root = mkdtempSync(join(tmpdir(), 'agent-session-delete-'));
  const calls = [];
  let listed = 0;
  const sessions = new Map();
  const backend = (id, catalog) => ({
    id, descriptor: { label: id },
    launch: { sessionPrefs: () => ({ forget: sessionId => calls.push(['forget', id, sessionId]) }) },
    detect: async () => ({ installed: true }),
    async open(target) {
      const key = `${id}/${target.sessionId}`;
      const session = {
        ref: { backendId: id, sessionId: target.sessionId }, cwd: root, status: 'idle', capabilities: {},
        history: async () => [], subscribe: () => () => {},
        async dispose() { calls.push(['dispose', key]); session.status = 'disposed'; },
      };
      sessions.set(key, session);
      return session;
    },
    ...(catalog === undefined ? {} : { catalog }),
  });
  const claude = backend('claude', {
    async list() { listed += 1; return [{ id: 's1', title: { text: 'One' }, cwd: root, updatedAt: 1 }]; },
    async delete(sessionId, cwd) {
      calls.push(['delete', sessionId, cwd]);
      if (sessionId === 'gone') throw new Error('Session gone not found in any project directory');
      if (sessionId === 'boom') throw new Error('disk busy');
    },
  });
  const codex = backend('codex', { async list() { return []; } });
  const hub = new Hub({ dataRoot: root, maxLive: 8, load: async () => ({
    claudeBackend: claude, codexBackend: codex, ACP_PRESETS: [],
  }) });
  const ops = commands(hub);
  t.after(async () => { await hub.dispose(); rmSync(root, { recursive: true, force: true }); });
  return { root, hub, calls, sessions, call: message => run(ops, message), get listed() { return listed; },
    open: (backendId, sessionId) => hub.start({ backendId, target: { kind: 'resume', sessionId, cwd: root } }) };
}

for (const [name, Hub, commands, run] of [['host', HostHub, hostCommands, hostRun], ['bridge', BridgeHub, bridgeCommands, bridgeRun]]) {
  test(`${name}: deleting a saved session passes its cwd and forgets it in the catalog cache and prefs`, async t => {
    const f = fixture(t, Hub, commands, run);
    assert.deepEqual(ok(await f.call({ op: 'delete-session', backend: 'claude', sessionId: 's1', cwd: f.root })), { deleted: true });
    assert.deepEqual(f.calls, [['delete', 's1', f.root], ['forget', 'claude', 's1']]);

    // A cached list read before the deletion must not outlive it.
    await f.hub.sessions('claude', { cwd: f.root, cached: true });
    const before = f.listed;
    ok(await f.call({ op: 'delete-session', backend: 'claude', sessionId: 's1', cwd: f.root }));
    await f.hub.sessions('claude', { cwd: f.root, cached: true });
    assert.equal(f.listed, before + 1);
  });

  test(`${name}: an idle live session is closed before its saved session is deleted`, async t => {
    const f = fixture(t, Hub, commands, run);
    const key = await f.open('claude', 's1');
    const seen = [];
    f.hub.attach(key, message => seen.push(message.op));
    assert.deepEqual(ok(await f.call({ op: 'delete-session', backend: 'claude', sessionId: 's1', cwd: f.root })), { deleted: true });
    assert.deepEqual(f.calls.filter(call => call[0] !== 'forget'), [['dispose', key], ['delete', 's1', f.root]]);
    assert.equal(f.sessions.get(key).status, 'disposed');
    assert.deepEqual(seen, ['closed']);
    assert.deepEqual(f.hub.liveSessions(), []);
  });

  test(`${name}: a running live session is refused without touching the store`, async t => {
    const f = fixture(t, Hub, commands, run);
    const key = await f.open('claude', 's1');
    f.sessions.get(key).status = 'running';
    failed(await f.call({ op: 'delete-session', backend: 'claude', sessionId: 's1', cwd: f.root }), 'session-active');
    assert.deepEqual(f.calls, []);
    assert.equal(f.sessions.get(key).status, 'running');
  });

  test(`${name}: invalid requests, unsupported backends and backend failures keep stable codes`, async t => {
    const f = fixture(t, Hub, commands, run);
    failed(await f.call({ op: 'delete-session', backend: 'claude' }), 'bad-request');
    failed(await f.call({ op: 'delete-session', backend: 'nope', sessionId: 's1' }), 'unknown-backend');
    failed(await f.call({ op: 'delete-session', backend: 'codex', sessionId: 's1' }), 'unsupported');
    failed(await f.call({ op: 'delete-session', backend: 'claude', sessionId: 'gone', cwd: f.root }), 'not-found');
    failed(await f.call({ op: 'delete-session', backend: 'claude', sessionId: 'boom', cwd: f.root }), 'failed');
  });
}
