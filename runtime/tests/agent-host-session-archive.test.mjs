// External-agent archive: a catalog's own archive (catalog.archive, or a delete
// that declares itself an archive) is used when the backend has one; otherwise
// the host hides the id itself. A permanent delete must never stand in for it.
import assert from 'node:assert/strict';
import { homedir, tmpdir } from 'node:os';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';

const ok = reply => { assert.equal(reply.ok, true, JSON.stringify(reply.error)); return reply.result; };
const failed = (reply, code) => { assert.equal(reply.ok, false); assert.equal(reply.error.code, code, reply.error.message); };

for (const [name, path] of [['host', '../agent-host/'], ['bridge', '../bridge/dsh-go-bridge/']]) {
  const [{ AgentHub }, { createAgentCommands, runAgentCommand }] = await Promise.all([
    import(new URL(`${path}lib/agents/hub.js`, import.meta.url)),
    import(new URL(`${path}lib/agents/commands.js`, import.meta.url)),
  ]);

  test(`${name}: archive uses a backend archive before hiding ids on the host`, async t => {
    const root = mkdtempSync(join(tmpdir(), 'agent-archive-'));
    const lists = [], deletes = [], ownArchives = [], dangerousDeletes = [];
    let rows = [
      { id: 'one', cwd: '/work/one' },
      { id: 'two', cwd: '/work/two' },
    ];
    const backend = (id, catalog) => ({ id, descriptor: { label: id }, detect: async () => ({ installed: true }), catalog });
    const codex = backend('codex', {
      deleteAction: 'archive',
      list: async scope => { lists.push(scope); return [...rows]; },
      delete: async (id, cwd) => {
        deletes.push([id, cwd]);
        rows = rows.filter(row => row.id !== id);
      },
    });
    let claudeRows = [{ id: 'c-one', cwd: '/work/c' }];
    const claude = backend('claude', {
      list: async () => [...claudeRows],
      archive: async (id, cwd) => {
        ownArchives.push([id, cwd]);
        claudeRows = claudeRows.filter(row => row.id !== id);
      },
      delete: async (...args) => { dangerousDeletes.push(args); },
    });
    const acpRows = [{ id: 'p-one', cwd: '/work/p' }, { id: 'p-two', cwd: '/work/p' }];
    const acp = backend('acp:pi', {
      list: async () => [...acpRows],
      delete: async (...args) => { dangerousDeletes.push(args); },
    });
    const bare = backend('bare', {});
    const oldsdk = backend('acp:oldsdk', {
      list: async () => [{ id: 'o-one', cwd: '/work/o' }],
      archive: async () => { throw Object.assign(new Error('this Claude Agent SDK cannot archive sessions'), { code: 'unsupported' }); },
    });
    const load = async () => ({
      claudeBackend: claude,
      codexBackend: codex,
      ACP_PRESETS: [
        { key: 'pi', label: 'Pi', command: 'pi-acp', args: [] },
        { key: 'bare', label: 'Bare', command: 'bare-acp', args: [] },
        { key: 'oldsdk', label: 'Old SDK', command: 'old-sdk-acp', args: [] },
      ],
      createAcpBackend: spec => (spec.key === 'bare' ? bare : spec.key === 'oldsdk' ? oldsdk : acp),
    });
    const hub = new AgentHub({ dataRoot: root, maxLive: 8, load });
    const ops = createAgentCommands(hub, {});
    const call = message => runAgentCommand(ops, message);
    t.after(async () => { await hub.dispose(); rmSync(root, { recursive: true, force: true }); });

    // Codex: a delete that declares itself an archive.
    const before = await hub.sessions('codex', { cached: true });
    assert.deepEqual(before.map(row => row.id).sort(), ['one', 'two']);
    assert.deepEqual(ok(await call({ op: 'archive', backend: 'codex', sessionId: 'one' })), {
      archived: true, backend: 'codex', sessionId: 'one',
    });
    assert.deepEqual(deletes, [['one', '/work/one']]);
    const after = ok(await call({ op: 'sessions', backend: 'codex' }));
    assert.deepEqual(after.sessions.map(row => row.id), ['two']);
    const cachedAfter = await hub.sessions('codex', { cached: true });
    assert.deepEqual(cachedAfter.map(row => row.id), ['two'], 'archive must invalidate the cached catalog page');
    assert.equal(lists.length, 4);

    assert.deepEqual(ok(await call({ op: 'archive', key: 'codex/two', cwd: '~/project' })), {
      archived: true, backend: 'codex', sessionId: 'two',
    });
    assert.deepEqual(lists.at(-1), { cwd: join(homedir(), 'project') });
    assert.deepEqual(deletes.at(-1), ['two', join(homedir(), 'project')]);

    // Claude: the catalog's own archive method wins over its permanent delete.
    assert.deepEqual(ok(await call({ op: 'archive', backend: 'claude', sessionId: 'c-one' })), {
      archived: true, backend: 'claude', sessionId: 'c-one',
    });
    assert.deepEqual(ownArchives, [['c-one', '/work/c']]);
    assert.deepEqual(ok(await call({ op: 'sessions', backend: 'claude' })).sessions, []);

    // ACP: no archive of its own — the host hides the id and leaves the backend's rows alone.
    const acpBefore = await hub.sessions('acp:pi', { cached: true });
    assert.deepEqual(acpBefore.map(row => row.id).sort(), ['p-one', 'p-two']);
    assert.deepEqual(ok(await call({ op: 'archive', key: 'acp:pi/p-one', cwd: '/work/p' })), {
      archived: true, backend: 'acp:pi', sessionId: 'p-one',
    });
    assert.deepEqual(ok(await call({ op: 'sessions', backend: 'acp:pi' })).sessions.map(row => row.id), ['p-two']);
    assert.deepEqual(
      (await hub.sessions('acp:pi', { cached: true })).map(row => row.id),
      ['p-two'],
      'a host-side archive stays out of cached pages too',
    );
    assert.deepEqual(
      ok(await call({ op: 'sessions', backend: 'acp:pi', cwd: '/work/p' })).sessions.map(row => row.id),
      ['p-two'],
    );
    assert.deepEqual(acpRows.map(row => row.id), ['p-one', 'p-two'], 'archiving must not touch the backend rows');
    const saved = JSON.parse(readFileSync(join(root, 'archived-sessions.json'), 'utf8'));
    assert.deepEqual(saved, { 'acp:pi': ['p-one'] });

    // The record survives a new hub on the same data root.
    const reopened = new AgentHub({ dataRoot: root, maxLive: 8, load });
    t.after(async () => { await reopened.dispose(); });
    assert.deepEqual((await reopened.sessions('acp:pi')).map(row => row.id), ['p-two']);

    assert.deepEqual(dangerousDeletes, [], 'a catalog delete without archive semantics must not run');
    failed(await call({ op: 'archive', backend: 'bare', sessionId: 'x' }), 'unsupported');
    failed(await call({ op: 'archive', backend: 'acp:oldsdk', sessionId: 'o-one' }), 'unsupported');
    assert.deepEqual((await hub.sessions('acp:oldsdk')).map(row => row.id), ['o-one'], 'a refused archive must not hide the session');
    failed(await call({ op: 'archive', backend: 'codex', sessionId: 'gone' }), 'not-found');
    failed(await call({ op: 'archive', backend: 'missing', sessionId: 'one' }), 'unknown-backend');
    failed(await call({ op: 'archive', backend: 'codex' }), 'bad-request');
    failed(await call({ op: 'archive' }), 'bad-request');
  });

  test(`${name}: Claude catalog archive needs archiveSession and passes dir`, async t => {
    const sdkDir = mkdtempSync(join(tmpdir(), 'claude-sdk-'));
    const vendor = await import(new URL(`${path}lib/vendor/agent-backends/agent-backends.mjs`, import.meta.url));
    t.after(() => {
      vendor.useClaudeSdkModule(undefined, undefined);
      rmSync(sdkDir, { recursive: true, force: true });
    });

    const oldSdk = join(sdkDir, 'old-sdk.mjs');
    writeFileSync(oldSdk, 'export const listSessions = async () => [];\n');
    vendor.useClaudeSdkModule(pathToFileURL(oldSdk).href, '0.0.0');
    await assert.rejects(
      vendor.claudeBackend.catalog.archive('s-one', '/work/s'),
      error => error.code === 'unsupported',
    );

    const newSdk = join(sdkDir, 'new-sdk.mjs');
    writeFileSync(newSdk, 'export const calls = [];\nexport async function archiveSession(id, options) { calls.push([id, options]); }\n');
    vendor.useClaudeSdkModule(pathToFileURL(newSdk).href, '1.0.0');
    await vendor.claudeBackend.catalog.archive('s-one', '/work/s');
    assert.deepEqual((await import(pathToFileURL(newSdk).href)).calls, [['s-one', { dir: '/work/s' }]]);
  });
}
