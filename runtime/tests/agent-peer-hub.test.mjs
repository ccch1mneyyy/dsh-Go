// What a hub adds for its agents to take part together: DSH as an agent of its own where
// DSH does not run the host, and sessions that start as the person's own new ones do.
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { AgentHub } from '../agent-host/lib/agents/hub.js';

function fakeModule() {
  const set = []; let next = 0;
  const backend = (id, label) => ({
    id, descriptor: { label }, detect: async () => ({ installed: true, auth: 'ok', version: '1.0.0' }),
    async open(target) {
      const listeners = new Set(), sessionId = target.kind === 'resume' ? target.sessionId : `s${++next}`;
      return {
        ref: { backendId: id, sessionId }, cwd: target.cwd, status: 'idle',
        capabilities: {
          native: {},
          models: { list: async () => [], current: () => ({ model: 'm0' }), set: async ({ model }) => { if (model === 'gone') throw new Error('no such model'); set.push([id, 'model', model]); return { kind: 'switched' }; } },
          modes: { list: () => [], current: () => 'default', set: async mode => { set.push([id, 'mode', mode]); } },
          effort: { levels: () => [], current: () => null, set: async effort => { set.push([id, 'effort', effort]); } },
        },
        history: async () => [], subscribe(listener) { listeners.add(listener); return () => listeners.delete(listener); },
        submit: async () => ({ accepted: true }), cancel: async () => ({ outcome: 'confirmed' }), dispose: async () => {},
      };
    },
  });
  return { set, module: { claudeBackend: backend('claude', 'Claude Code'), codexBackend: backend('codex', 'Codex'), ACP_PRESETS: [], createAcpBackend: spec => backend(`acp:${spec.key}`, spec.label), useClaudeSdkModule() {}, closeAllCodexHubs() {} } };
}

const hubs = t => {
  const dataRoot = mkdtempSync(join(tmpdir(), 'agent-peer-hub-'));
  const all = []; t.after(async () => { for (const hub of all) await hub.dispose().catch(() => {}); rmSync(dataRoot, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 }); });
  return (fake, options) => { const hub = new AgentHub({ dataRoot, load: async () => fake.module, ...options }); all.push(hub); return hub; };
};

test('DSH takes part by its own command, unless the host is DSH', async t => {
  const hub = hubs(t), ids = async options => (await hub(fakeModule(), options).list()).map(({ id }) => id);
  assert.deepEqual(await ids({ peers: [] }), ['claude', 'codex', 'acp:dsh']);
  const driver = { owns: key => key.startsWith('dsh/'), agents: async () => [], sessions: () => [] };
  assert.deepEqual(await ids({ peers: [driver] }), ['claude', 'codex']);
  assert.deepEqual(await ids({}), ['claude', 'codex'], 'nobody to take part with');
});

test("sessions agents open for each other start with the person's picks, also after a restart", async t => {
  const hub = hubs(t), fake = fakeModule(), warned = [];
  const first = hub(fake, { peers: [], logger: { warn: line => warned.push(line) } });
  await first.keepPeerDefaults({ claude: { model: 'opus', mode: 'acceptEdits', effort: '' }, codex: { model: 'gone', effort: 'high', other: 1 }, odd: null });
  await first.peers.open('claude', '/w'); await first.peers.open('codex', '/w');
  assert.deepEqual(fake.set, [['claude', 'model', 'opus'], ['claude', 'mode', 'acceptEdits'], ['codex', 'effort', 'high']]);
  assert.match(warned.join(), /codex\/s2 did not take its usual model \(no such model\)/);
  await first.keepPeerDefaults({ codex: {} });
  await first.dispose();

  fake.set.length = 0;
  const second = hub(fake, { peers: [] });
  await second.peers.open('claude', '/w', 'claude/kept'); // one it had: it keeps what it was set to
  await second.peers.open('claude', '/w'); await second.peers.open('codex', '/w');
  assert.deepEqual(fake.set, [['claude', 'model', 'opus'], ['claude', 'mode', 'acceptEdits']]);
});
