// How the hub reaches a session that works, by what its agent can do, and whose goal an interrupt takes up again.
// Fake agents only; a real DSH is in hive-steer-dsh.test.mjs.
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { AgentHub } from '../agent-host/lib/agents/hub.js';
import { DshTurns } from '../agent-host/lib/agents/dsh-turns.js';
import { interrupt } from '../agent-host/lib/agents/dsh-steer.js';

const tick = () => new Promise(resolve => setImmediate(resolve));

async function hubWith(t) {
  const root = mkdtempSync(join(tmpdir(), 'hive-steer-hosts-')), sessions = new Map();
  const backend = id => ({ id, descriptor: { label: id }, detect: async () => ({ installed: true, auth: 'ok' }), async open() {
    const listeners = new Set(), session = {
      ref: { backendId: id, sessionId: 's' }, cwd: root, status: 'idle', capabilities: { native: {} }, got: [], history: async () => [],
      subscribe(fn) { listeners.add(fn); return () => listeners.delete(fn); }, emit: (...events) => { for (const fn of listeners) fn(events); },
      async submit({ text }, placement) { session.got.push([text, placement]); return { accepted: true }; },
      cancel: async () => ({ outcome: 'confirmed' }), dispose: async () => {},
    };
    sessions.set(`${id}/s`, session);
    return session;
  } });
  const hub = new AgentHub({ dataRoot: root, peers: [], load: async () => ({ claudeBackend: backend('claude'), codexBackend: backend('codex'),
    ACP_PRESETS: [{ key: 'other', label: 'Other' }], createAcpBackend: spec => backend(`acp:${spec.key}`) }) });
  t.after(async () => { await hub.dispose(); rmSync(root, { recursive: true, force: true }); });
  return { hub, sessions, open: async backendId => {
    const key = await hub.start({ backendId, target: { kind: 'create', cwd: root } }), session = sessions.get(key);
    session.status = 'running';
    session.emit({ type: 'turn.start', turn: 1 });
    return { key, session };
  } };
}
/** The hub's own driver, as peers.js has it. */
const sendTo = async (hub, from, key, args) => hub.peers.call(from, 'send', { to: key, ...args });

test('Claude and Codex are steered and interrupted with what they have; another ACP agent can only queue', async t => {
  const s = await hubWith(t), codex = await s.open('codex'), claude = await s.open('claude'), other = await s.open('acp:other');
  assert.deepEqual(s.hub.peers.describe(claude.key).modes, ['steer', 'queue', 'interrupt']);
  assert.equal(s.hub.peers.describe(other.key).modes, undefined);
  await s.hub.submit(codex.key, { text: 'ask it now', clientMessageId: 'mine' });
  codex.session.emit({ type: 'user.message', id: 'mine', turn: 1, text: 'ask it now' });
  await sendTo(s.hub, codex.key, claude.key, { message: 'one' });
  await sendTo(s.hub, codex.key, claude.key, { message: 'two', mode: 'interrupt', quote: 'ask it now' });
  await tick(); await tick();
  assert.deepEqual(claude.session.got.map(([, placement]) => placement), ['steer', 'now']);
  await sendTo(s.hub, codex.key, other.key, { message: 'three' });
  await tick();
  assert.deepEqual(other.session.got, []);
  // The turn it broke off was not stopped by the person.
  const ended = [], { peers } = s.hub, was = peers.ended.bind(peers);
  peers.ended = (key, outcome, why) => { ended.push(outcome); return was(key, outcome, why); };
  claude.session.emit({ type: 'turn.end', turn: 1, reason: { kind: 'interrupted' } });
  assert.deepEqual(ended, ['interrupted']);
});

test('a running tool is described with the time it began, and no longer once it is done', async t => {
  const s = await hubWith(t), { key, session } = await s.open('codex');
  const before = Date.now();
  session.emit({ type: 'tool.call', turn: 1, callId: 'c', name: 'Bash', argsJson: '{}' });
  const { doing } = s.hub.peers.describe(key);
  assert.equal(doing.name, 'Bash');
  assert.ok(doing.since >= before && doing.since <= Date.now());
  session.emit({ type: 'tool.result', turn: 1, callId: 'c', content: [] });
  assert.equal(s.hub.peers.describe(key).doing, undefined);
});

/** DSH as far as an interrupt sees it. `meanwhile` happens between the interrupt and the end of the turn. */
async function goalAfter(meanwhile = () => {}) {
  const events = new EventEmitter(), resumed = [];
  let goal = { id: 'g', revision: 1, phase: 'active', activation: 'armed' };
  const change = (operation, next) => { goal = { ...goal, ...next, revision: goal.revision + 1 }; events.emit('goal/changed', { agent, change: { operation, goal } }); };
  const goals = { get: () => goal, resume: (_agent, ref) => { resumed.push(ref); change('resume', { phase: 'active', activation: 'armed' }); } };
  const agent = {
    status: 'running', woken: 0, cancels: [], inbox: { nextStep: [{ id: 'm', source: { kind: 'user', rpcId: 'peer-1' } }], nextTurn: [] },
    cancel(cause, { keepInbox } = {}) { this.cancels.push(Boolean(keepInbox)); }, wake() { this.woken++; },
  };
  const ctx = { get: () => goals, on: (name, fn) => { events.on(name, fn); return () => events.off(name, fn); } };
  const { cancel } = agent;
  interrupt(ctx, agent, 'peer-1');
  meanwhile({ agent, change });
  agent.status = 'idle';
  events.emit('agent/status', { agent, status: 'idle' });
  if (goal.phase === 'active') change('pause', { phase: 'paused', activation: 'disarmed' }); // DSH's own
  await tick();
  assert.equal(agent.cancel, cancel, 'the agent is as it was');
  assert.equal(events.listenerCount('goal/changed'), 0);
  assert.deepEqual([agent.cancels[0], agent.woken], [true, 1]);
  return resumed.length;
}

test('an interrupt takes up the goal it paused, and no goal the person touched meanwhile', async () => {
  assert.equal(await goalAfter(), 1);
  assert.equal(await goalAfter(({ change }) => change('pause', { phase: 'paused', activation: 'disarmed' })), 0, 'paused');
  assert.equal(await goalAfter(({ change }) => change('edit', { objective: 'another' })), 0, 'changed');
  assert.equal(await goalAfter(({ agent }) => agent.cancel({ kind: 'user' })), 0, 'stopped');
});

test('a message that came whole, without an attempt, passes as it is', () => {
  const turns = new DshTurns(), message = { type: 'assistant.message', turn: 1, blocks: [{ type: 'text', text: 'whole' }] };
  turns.pass([{ type: 'turn.start', turn: 1, origin: 'user' }]);
  assert.deepEqual(turns.pass([message]), [message]);
});
