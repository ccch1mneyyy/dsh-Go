// Run in the complete locked DSH prefix, like direct-session-create.test.mjs.
import assert from 'node:assert/strict';
import { mkdir, symlink } from 'node:fs/promises';
import { join } from 'node:path';
import { test } from 'node:test';
import { directSessionHarness as harness, loadRuntimeModule } from './fixtures/direct-session-runtime.mjs';
import { mountDshPeer } from '../bridge/dsh-go-bridge/lib/agents/dsh-peer.js';

test('a Hive seat is attached by the real session controller only to its registered folder', async t => {
  const { root, ctx, controller, workspaceFiber } = await harness(t, { direct: false });
  const folder = join(root, 'project'), child = join(folder, 'sub'), other = join(root, 'different', 'project'), alias = join(root, 'alias');
  await Promise.all([mkdir(child, { recursive: true }), mkdir(other, { recursive: true })]);
  await symlink(folder, alias, process.platform === 'win32' ? 'junction' : 'dir');
  const selected = await ctx.workspaceRegistry.create(folder, 'Project');
  const { driver } = mountDshPeer({
    on: (...args) => ctx.on(...args),
    get: name => name === 'sessionController' ? controller : ctx.get(name),
  }, { wanted: () => false });
  const id = key => key.slice('dsh/'.length);
  const members = (await Promise.all([folder, alias, folder, folder].map(cwd => driver.open('dsh', cwd)))).map(id);
  assert.equal(new Set(members).size, 4);
  assert.deepEqual([...selected.sessionIds].sort(), [...members].sort());
  const outsiders = await Promise.all([child, other].map(cwd => driver.open('dsh', cwd)));
  assert.ok(outsiders.every(key => !selected.sessionIds.includes(id(key))));
  const reused = await driver.open('dsh', other, members[0]);
  assert.equal(id(reused), members[0]);
  assert.deepEqual([...selected.sessionIds].sort(), [...members].sort());
  assert.deepEqual(ctx.workspaceRegistry.list().map(w => w.id), [selected.id]);
  await workspaceFiber.dispose();
  const { workspaceDomainSpec } = await loadRuntimeModule('dsh-workspace');
  const persisted = await ctx.storageDomain.open(workspaceDomainSpec);
  try { assert.deepEqual([...persisted.table('workspaces').get(selected.id).sessionIds].sort(), [...members].sort()); }
  finally { await persisted.close(); }
});
