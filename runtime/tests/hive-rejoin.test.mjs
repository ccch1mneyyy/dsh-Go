// A conversation that was let into the hive is in it again after WebDSH, this host or both started again, once the
// person opens it. The real loopback protocol and plugin; DSH is a stand-in whose conversations outlive it.
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { AgentHub } from '../agent-host/lib/agents/hub.js';
import { Joined } from '../agent-host/lib/web-hive-joined.js';
import { createWebHive } from '../agent-host/lib/web-hive.js';
import { startAgentHost } from '../agent-host/lib/server.js';
import { apply } from '../agent-host/lib/web-hive-plugin.js';

async function until(check, what) {
  for (let i = 0; i < 400; i++) { const value = await check(); if (value) return value; await delay(20); }
  assert.fail(`timed out waiting for ${what}`);
}

/** What DSH keeps on disk: session id -> its events. */
const disk = () => new Map([['one', [{ seq: 1, type: 'user/message', data: { source: { kind: 'user' }, content: [{ type: 'text', text: 'private' }] } }]], ['other', []]]);

function dsh(dataRoot, saved, { desktop = false, broken } = {}) {
  const callbacks = new Map(), agents = new Map(), resolved = [];
  let dispose;
  const fire = (name, ...args) => { for (const fn of callbacks.get(name) ?? []) fn(...args); };
  const open = id => {
    if (agents.has(id)) return agents.get(id);
    const tools = new Map(), events = saved.get(id);
    const agent = {
      session: { id, header: { cwd: dataRoot }, snapshotEvents: () => events }, status: 'idle', tools, notes: [],
      inbox: { nextStep: [], nextTurn: [], remove() {} }, steer() {}, cancel() {}, wake() {},
      inject(message) { agent.notes.push(message.content[0].text); },
      ctx: { plugin: plugin => { if (broken) throw new Error(broken); plugin.apply({ tools: { register: tool => tools.set(tool.name, tool) } }); return { dispose: () => tools.clear() }; } },
      say(text) { const event = { seq: events.length + 1, type: 'user/message', data: { source: { kind: 'user' }, content: [{ type: 'text', text }] } }; events.push(event); fire('session/event', agent.session, event); },
      call: (name, args = {}) => tools.get(name).execute(args, { agent }),
    };
    agents.set(id, agent);
    fire('agent/created', { agent });
    return agent;
  };
  const services = {
    loader: { await: async () => {} },
    agents: { get: id => agents.get(id), list: () => [...agents.values()] },
    sessionPersistence: { persistenceId: 'jsonl:home' },
    sessionQuery: { listSessions: async (_signal, ids) => [...saved.keys()].filter(id => ids.has(id)).map(id => ({ header: { id } })) },
    sessionController: {
      create: () => { saved.set('new', []); open('new'); return { sessionId: 'new' }; },
      resolveAgent: async id => { resolved.push(id); return saved.has(id) ? { agent: open(id) } : { error: Object.assign(new Error('gone'), { code: 'session/not-found' }) }; },
      prompt: async () => {}, cancel() {},
    },
  };
  apply({
    get: key => services[key], emit() {}, logger: { warn() {} },
    on: (name, fn) => { callbacks.set(name, [...callbacks.get(name) ?? [], fn]); return () => {}; },
    inject: (_, fn) => fn({ effect: setup => { dispose = setup(); } }),
  }, { dataRoot, desktop });
  return { open, agents, resolved, fire, close: async () => { dispose(); } };
}

async function stage(t) {
  const dataRoot = await mkdtemp(join(tmpdir(), 'hive-rejoin-')), saved = disk(), all = [], warnings = [];
  const s = {
    dataRoot, saved, warnings, file: join(dataRoot, 'hive', 'joined.jsonl'),
    async host() {
      const hive = createWebHive(dataRoot, { logger: { warn: text => warnings.push(text) } });
      const hub = new AgentHub({ dataRoot, peers: [hive.driver], load: async () => ({ ACP_PRESETS: [], createAcpBackend: spec => ({ id: `acp:${spec.key}`, descriptor: {}, detect: async () => ({ installed: false }) }),
        claudeBackend: { id: 'claude', descriptor: {}, detect: async () => ({ installed: false }) }, codexBackend: { id: 'codex', descriptor: {}, detect: async () => ({ installed: false }) } }) });
      await hive.start(hub);
      const host = { hive, hub, driver: hive.driver, close: async () => { if (!host.closed) { host.closed = true; await hive.close(); await hub.dispose(); } } };
      all.push(host);
      return host;
    },
    async dsh(host, options) {
      const app = dsh(dataRoot, saved, options);
      all.unshift(app);
      const id = options?.desktop ? 'dsh-desktop' : 'dsh';
      if (host) await until(async () => (await host.driver.agents()).some(agent => agent.id === id), 'DSH');
      return app;
    },
  };
  t.after(async () => { for (const each of all) await each.close(); await rm(dataRoot, { recursive: true, force: true }); });
  return s;
}
const gone = host => until(async () => (await host.driver.agents()).length === 0, 'DSH gone');
const inHive = (host, key = 'dsh/one') => until(() => host.driver.describe(key), 'the conversation in the hive');
const said = async host => (await host.driver.read('dsh/one')).map(({ text }) => text);

/** One joined conversation, in which the person said `shared` afterwards. */
async function joined(t) {
  const s = await stage(t), host = await s.host(), app = await s.dsh(host);
  await host.hub.peers.join('dsh/one');
  app.open('one').say('shared');
  assert.deepEqual(await said(host), ['shared']);
  return { s, host, app };
}

test('only WebDSH starts again: once opened the conversation has its tools, and what was private stays so', async t => {
  const { s, host, app } = await joined(t);
  await app.close();
  await gone(host);
  const again = await s.dsh(host);
  await delay(100);
  assert.deepEqual(again.resolved, [], 'nothing is opened for it');
  assert.equal(host.driver.describe('dsh/one'), undefined);
  const agent = again.open('one'), other = again.open('other');
  await inHive(host);
  assert.match(await agent.call('peers'), /You are dsh\/one/);
  assert.deepEqual(await said(host), ['shared']);
  assert.equal(other.tools.size, 0);
  assert.equal(host.driver.describe('dsh/other'), undefined);
});

test('only this host starts again: a conversation that stayed open is back by itself', async t => {
  const { s, host, app } = await joined(t);
  app.open('other');
  await host.close();
  const next = await s.host();
  await inHive(next);
  assert.match(await app.open('one').call('peers'), /You are dsh\/one/);
  assert.deepEqual(await said(next), ['shared']);
  assert.equal(next.driver.describe('dsh/other'), undefined);
  assert.equal(app.open('other').tools.size, 0);
});

test('both start again', async t => {
  const { s, host, app } = await joined(t);
  await app.close(); await host.close();
  const next = await s.host(), again = await s.dsh(next);
  again.open('one'); again.open('other');
  await inHive(next);
  assert.deepEqual(await said(next), ['shared']);
  assert.equal(next.driver.describe('dsh/other'), undefined);
});

test('WebDSH and Desktop have the same conversation: only the one that let it in has it again', async t => {
  const { s, host, app } = await joined(t);
  await app.close(); await gone(host);
  const desktop = await s.dsh(host, { desktop: true });
  desktop.open('one');
  await delay(150);
  assert.equal(desktop.open('one').tools.size, 0);
  assert.equal(host.driver.describe('dsh-desktop/one'), undefined);
});

test('a damaged list is left out line by line: what is whole counts, and nobody else gets in', async t => {
  const { s, host, app } = await joined(t);
  await app.close(); await host.close();
  await writeFile(s.file, `{"k":"dsh/other"\n${await readFile(s.file, 'utf8')}not json\n{"k":"dsh/ot`);
  const next = await s.host(), again = await s.dsh(next);
  again.open('one'); again.open('other');
  await inHive(next);
  assert.equal(next.driver.describe('dsh/other'), undefined);
  assert.ok(s.warnings.length > 0);
  await again.close(); await next.close();
  await writeFile(s.file, '\0\0\0');
  const third = await s.host(), last = await s.dsh(third);
  last.open('one');
  await delay(150);
  assert.equal(third.driver.describe('dsh/one'), undefined, 'nothing is guessed');
});

test('the list is private, and says no more than who and since when', async t => {
  const { s } = await joined(t);
  assert.equal((await stat(s.file)).mode & 0o777, 0o600);
  const text = await readFile(s.file, 'utf8');
  assert.doesNotMatch(text, /private|shared/);
  assert.equal(JSON.parse(text.trim().split('\n').at(-1)).v.since, 1);
});

test('who leaves is out at once and for good; what was on its way is told to who sent it', async t => {
  const { s, host, app } = await joined(t);
  const agent = app.open('one'), answers = [];
  // One it has not read, and one that waits for its turn to end.
  agent.status = 'running';
  app.fire('session/event', agent.session, { seq: 9, type: 'turn/start', data: {} });
  await delay(50);
  for (const text of ['first', 'second']) {
    await host.hub.peers.ask({ from: 'codex/x', label: 'Codex', to: 'dsh/one', text, root: { spent: 0, limit: 9 }, commit() {}, settled: (state, words) => answers.push([state, words]) });
  }
  await delay(50);
  await host.driver.leave('dsh/one');
  await until(() => answers.length === 2, 'the senders told');
  assert.deepEqual(answers.map(([state]) => state), ['failed', 'failed']);
  assert.equal(agent.tools.size, 0);
  assert.equal(host.driver.describe('dsh/one'), undefined);
  await assert.rejects(host.driver.read('dsh/one'), /not in the hive/);
  assert.equal(await host.driver.resume('dsh/one'), undefined, 'no agent can bring it back');
  await app.close(); await gone(host);
  const again = await s.dsh(host);
  again.open('one');
  await delay(150);
  assert.equal(host.driver.describe('dsh/one'), undefined);
  await host.close();
  const next = await s.host();
  await delay(1700);
  assert.equal(next.driver.describe('dsh/one'), undefined);
});

test('one that was deleted is told of, and is off the list', async t => {
  const { s, host, app } = await joined(t);
  await app.close(); await gone(host);
  s.saved.delete('one');
  await s.dsh(host);
  const [row] = await until(() => { const rows = host.driver.lapsed(); return rows.length && rows; }, 'the reason');
  assert.equal(row.key, 'dsh/one');
  assert.match(row.why, /deleted/);
  await host.close();
  const next = await s.host();
  assert.equal(await next.driver.resume('dsh/one'), undefined);
});

test('a plugin too old to take conversations back: others see why, and the list stays', async t => {
  const { s, host, app } = await joined(t);
  await app.close(); await gone(host);
  const { port, client } = JSON.parse(await readFile(join(s.dataRoot, 'dsh', 'hive.json'), 'utf8'));
  const old = new WebSocket(`ws://127.0.0.1:${port}/`);
  old.onopen = () => old.send(JSON.stringify({ v: 1, auth: client }));
  old.onmessage = () => old.send(JSON.stringify({ op: 'ready', args: [{ agentId: 'dsh', pid: 1, menus: true }, []] }));
  const [row] = await until(() => { const rows = host.driver.lapsed(); return rows.length && rows; }, 'the reason');
  assert.match(row.why, /plugin.*older/);
  old.close(); await gone(host);
  const again = await s.dsh(host);
  again.open('one');
  await inHive(host);
  assert.deepEqual(host.driver.lapsed(), []);
});

test('one that cannot be given its tools again is told so, and others see why, without any path', async t => {
  const { s, host, app } = await joined(t);
  await app.close(); await gone(host);
  const again = await s.dsh(host, { broken: '/secret/place is missing' });
  const agent = again.open('one');
  const [row] = await until(() => { const rows = host.driver.lapsed(); return rows.length && rows; }, 'the reason');
  assert.equal(row.key, 'dsh/one');
  assert.doesNotMatch(row.why, /secret/);
  assert.match(s.warnings.join(), /secret/, 'the log has the detail');
  assert.match(agent.notes.join(), /could not be taken back/);
});

test('who left while DSH was away is out when it comes back; the person can let it in again', async t => {
  const { s, host, app } = await joined(t);
  await app.close(); await gone(host);
  await host.driver.leave('dsh/one');
  const again = await s.dsh(host);
  again.open('one');
  await delay(150);
  assert.equal(host.driver.describe('dsh/one'), undefined);
  await host.hub.peers.join('dsh/one');
  await inHive(host);
  assert.deepEqual(await said(host), [], 'from now on only');
});

test('the list has an end: the oldest make room, and what was not open for 90 days is off it', async t => {
  const dataRoot = await mkdtemp(join(tmpdir(), 'hive-joined-'));
  t.after(() => rm(dataRoot, { recursive: true, force: true }));
  t.mock.timers.enable({ apis: ['Date'], now: 1_800_000_000_000 });
  const list = new Joined(dataRoot);
  for (let n = 0; n < 205; n++) { list.add(`dsh/${n}`, n); t.mock.timers.tick(1000); }
  assert.equal(list.of('dsh').length, 200);
  assert.deepEqual([list.has('dsh/4'), list.has('dsh/5')], [false, true]);
  list.add('dsh/7', 3);
  assert.equal(list.of('dsh').find(([key]) => key === 'dsh/7')[1], 7, 'never readable from further back');
  t.mock.timers.tick(60 * 86_400_000);
  list.seen('dsh/10');
  t.mock.timers.tick(40 * 86_400_000);
  assert.deepEqual(new Joined(dataRoot).of('dsh').map(([key]) => key), ['dsh/10']);
});

test('only the CLI of this host can take a Desktop conversation out, as it alone can let one in', async t => {
  const dataRoot = await mkdtemp(join(tmpdir(), 'hive-leave-'));
  const service = await startAgentHost({ port: 0, dataRoot, hub: { load: async () => { throw new Error('no agents here'); } } });
  t.after(async () => { await service.close(); await rm(dataRoot, { recursive: true, force: true }); });
  const url = new URL(service.url), token = url.searchParams.get('token');
  const page = await fetch(url, { redirect: 'manual' }), cookie = page.headers.get('set-cookie')?.split(';')[0];
  const ask = (action, headers) => fetch(new URL('/dsh-go/v1/dsh', url), { method: 'POST', headers: { 'content-type': 'application/json', ...headers }, body: JSON.stringify({ action, session: 'one' }) });
  for (const action of ['join-desktop', 'leave-desktop']) {
    assert.equal((await ask(action, {})).status, 401, action);
    assert.equal((await ask(action, { cookie })).status, 403, `${action} from a page`);
    assert.equal((await ask(action, { authorization: `Bearer ${token}` })).status, 409, `${action}: nothing of that name`);
  }
});

test('an agent that writes to it opens it again: it is still readable from where it was', async t => {
  const { s, host, app } = await joined(t);
  await app.close(); await gone(host);
  await s.dsh(host);
  assert.equal(await host.driver.resume('dsh/one'), 'dsh/one');
  assert.deepEqual(await said(host), ['shared']);
  assert.equal(JSON.parse((await readFile(s.file, 'utf8')).trim().split('\n').at(-1)).v.since, 1);
});
