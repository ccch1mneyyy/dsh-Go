import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mkdtemp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const prefix = resolve(process.env.DSH_PREFIX);
const { PluginManager } = await import(pathToFileURL(join(prefix, 'node_modules/@deepseek-ai/dsh-plugin-manager/lib/index.js')));

// The update, approval, version check and profile lock are real. Inventory,
// registry discovery and the later replacement are explicit peers. A record
// naming this live test process exercises the actual OS liveness check.
async function fixture(t, { hmr, active }) {
  const dir = await mkdtemp(join(tmpdir(), 'plugin-update-approval-'));
  const name = 'fixture-approval-bundle';
  const workspace = join(dir, 'pnpm-workspace.yaml');
  const record = join(dir, '.plugin-manager', 'run.json');
  const before = 'allowBuilds:\n  fixture-build: set this to true or false\n';
  const pkg = join(dir, 'node_modules', name);
  await mkdir(pkg, { recursive: true });
  await writeFile(join(dir, 'package.json'), JSON.stringify({
    name: 'fixture-profile', private: true, dependencies: { [name]: '1.0.0' },
    dsh: { profile: { bundles: [name] } },
  }));
  await writeFile(join(pkg, 'package.json'), JSON.stringify({
    name, version: '1.0.0', dsh: { bundle: { patch: './cordis.patch.yml' } },
  }));
  await writeFile(join(pkg, 'cordis.patch.yml'), '[]\n');
  await writeFile(workspace, before);
  const recorded = JSON.stringify({ pid: process.pid, grouped: false }) + '\n';
  if (active) {
    process.kill(process.pid, 0);
    await mkdir(join(dir, '.plugin-manager'), { recursive: true });
    await writeFile(record, recorded);
  }
  const facts = { installs: 0, removals: 0 };
  const failure = stage => ({
    changed: false, application: 'failed', stage, target: name,
    error: { code: 'operation-error', diagnostic: 'fixture: replacement failed after approval' },
  });
  const manager = Object.assign(Object.create(PluginManager.prototype), {
    profile: { dir, installAnchor: join(prefix, 'node_modules/@deepseek-ai/dsh/package.json') },
    abort: new AbortController(),
    lockWaitMs: 1000,
    installedFrom: new Map(),
    ownerContext: { get: key => key === 'hmr' && hmr ? {} : undefined, emit() {} },
    listing() {
      return [{
        name, version: '1.0.0', source: name + '@1.0.0',
        installed: true, availability: 'profile', official: false, enabled: true,
      }];
    },
    async checkRegistryUpdate() { return { spec: name + '@2.0.0', saveExact: true }; },
    async installBundleWithPrecondition() { facts.installs++; return failure('install'); },
    async removeBundleWithSelection() { facts.removals++; return failure('remove'); },
  });
  t.after(async () => {
    manager.abort.abort();
    await rm(dir, { recursive: true, force: true });
  });
  return { manager, name, workspace, record, before, recorded, facts };
}

for (const hmr of [false, true]) {
  test('update approval refuses an active recorded writer with HMR ' + hmr, { timeout: 10000 }, async t => {
    const f = await fixture(t, { hmr, active: true });
    const result = await f.manager.updateBundle(f.name, '2.0.0', { approvedBuilds: ['fixture-build'] });
    assert.equal(result.step, 'check');
    assert.equal(result.result.application, 'failed');
    assert.equal(result.result.changed, false);
    assert.match(result.result.error.diagnostic, /earlier package operation/);
    assert.equal(await readFile(f.workspace, 'utf8'), f.before);
    assert.equal(await readFile(f.record, 'utf8'), f.recorded);
    assert.deepEqual(f.facts, { installs: 0, removals: 0 });
  });

  test('approved builds survive a later replacement failure with HMR ' + hmr, { timeout: 10000 }, async t => {
    const f = await fixture(t, { hmr, active: false });
    const result = await f.manager.updateBundle(f.name, '2.0.0', { approvedBuilds: ['fixture-build'] });
    assert.equal(result.step, hmr ? 'remove' : 'install');
    assert.equal(result.result.application, 'failed');
    assert.match(await readFile(f.workspace, 'utf8'), /fixture-build: true/);
    assert.deepEqual(f.facts, { installs: hmr ? 0 : 1, removals: hmr ? 1 : 0 });
  });
}
