// A cwd is not a workspace registration: session.create accepts one location
// arm only. Use the host registry's exact canonical match, never a folder name
// or prefix shared by two projects. Exercise both deployable DSH drivers.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { mountDshPeer as phone } from '../bridge/dsh-go-bridge/lib/agents/dsh-peer.js';
import { mountDshPeer as desktop } from '../agent-host/lib/agents/dsh-peer.js';

const folder = path => resolve(tmpdir(), 'hive-fixture', path);

for (const [name, mount] of [['bridge', phone], ['agent host', desktop]]) {
  function fixture(registry, create = async () => ({ sessionId: 'new' })) {
    const requests = [];
    const ctx = { on() {}, get: k => ({
      workspaceRegistry: registry,
      sessionController: { create: r => { requests.push(r); return create(r); } },
    })[k] };
    return { driver: mount(ctx, { wanted: () => false }).driver, requests };
  }

  test(name + ': parallel seats use the selected registered workspace, not just its cwd', async () => {
    const selected = folder('projects/one/app');
    const visited = [];
    const { driver, requests } = fixture({ resolveByPath: async cwd => {
      visited.push(cwd);
      return cwd === selected ? { id: 'ws-1' } : undefined;
    } });
    await Promise.all(Array.from({ length: 4 }, () => driver.open('dsh', selected)));
    await driver.open('dsh', folder('projects/two/app'));
    await driver.open('dsh', folder('projects/one/app/sub'));
    assert.deepEqual(requests, [...Array(4).fill({ workspaceId: 'ws-1' }),
      { cwd: folder('projects/two/app') }, { cwd: folder('projects/one/app/sub') }]);
    assert.equal(visited.length, 6);
  });

  test(name + ': reopening a seat or using the previous host does not change membership', async () => {
    const { driver, requests } = fixture({ resolveByPath: () => { throw new Error('must not be looked up'); } });
    assert.equal(await driver.open('dsh', folder('different'), 'original'), 'dsh/original');
    await driver.open('dsh', undefined);
    assert.deepEqual(requests, [{ cwd: undefined }]);
    const legacy = fixture(undefined);
    await legacy.driver.open('dsh', folder('unregistered'));
    assert.deepEqual(legacy.requests, [{ cwd: folder('unregistered') }]);
  });

  test(name + ': unqualified or nonexistent folder preserves cwd handling; operational errors do not silently orphan a seat', async () => {
    const visited = [];
    const { driver, requests } = fixture({ resolveByPath: async cwd => {
      visited.push(cwd);
      throw Object.assign(new Error('host path lookup'), { code: cwd === folder('missing') ? 'ENOENT' : 'EIO' });
    } });
    await driver.open('dsh', 'relative');
    await driver.open('dsh', folder('missing'));
    await assert.rejects(driver.open('dsh', folder('temporarily-unavailable')), { code: 'EIO' });
    assert.deepEqual(visited, [folder('missing'), folder('temporarily-unavailable')]);
    assert.deepEqual(requests, [{ cwd: 'relative' }, { cwd: folder('missing') }]);
  });

  test(name + ': a registration or attachment failure is not retried as an ungrouped seat', async () => {
    const { driver, requests } = fixture(
      { resolveByPath: async () => ({ id: 'registered' }) },
      async () => { throw new Error('confirmed host creation, failed attachment'); },
    );
    await assert.rejects(driver.open('dsh', folder('registered')), /failed attachment/);
    assert.deepEqual(requests, [{ workspaceId: 'registered' }]);
  });
}
