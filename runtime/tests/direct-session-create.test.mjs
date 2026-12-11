import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, rm, stat, symlink } from 'node:fs/promises';
import { basename, join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { pathToFileURL } from 'node:url';
import { createPaths } from '../direct/paths.mjs';

assert.ok(process.env.DSH_PREFIX, 'DSH_PREFIX must name the complete runtime prefix');
const prefix = resolve(process.env.DSH_PREFIX);
const load = (name) => import(pathToFileURL(join(prefix, 'node_modules/@deepseek-ai', name, 'lib/index.js')));
const { Context, Service } = await load('cordis');
const key = Symbol.for('dsh.go.direct');

async function harness(t, { direct = true } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'direct-session-create-'));
  const rootfs = join(root, 'rootfs');
  const guest = join(tmpdir(), `guest-${basename(root)}`);
  const paths = createPaths(rootfs);
  await mkdir(rootfs);
  const previous = globalThis[key];
  if (direct) globalThis[key] = paths;
  else delete globalThis[key];
  const ctx = new Context();
  t.after(async () => {
    try { await ctx.fiber.dispose(); }
    finally {
      if (previous === undefined) delete globalThis[key];
      else globalThis[key] = previous;
      await rm(root, { recursive: true, force: true });
      await rm(guest, { recursive: true, force: true });
    }
  });
  async function mount(name, config = {}) {
    const module = await load(name);
    await ctx.plugin(module.default ?? module, config);
  }
  await mount('dsh-fs-local', { cwd: rootfs, diffBasisMaxBytes: 1048576 });
  await mount('dsh-llm');
  for (const name of ['dsh-session-store', 'dsh-session-data-persisted', 'dsh-session-projection',
    'dsh-system-prompt', 'dsh-tools', 'dsh-tool-registry-native', 'dsh-agent', 'dsh-agent-loop']) await mount(name);
  await mount('dsh-agent-default-model', { provider: 'local-fixture', model: 'fixture-model' });
  await mount('dsh-session-persistence-jsonl', { root: join(rootfs, 'sessions'), compression: 'none' });
  await mount('dsh-session-query');
  await mount('dsh-storage');
  await mount('dsh-storage-json', { root: join(rootfs, 'storage') });
  await mount('dsh-storage-domain', { backend: 'json' });
  await mount('dsh-workspace');
  await mount('dsh-typert-registry');
  await mount('dsh-attachment-local', { dshHome: rootfs });
  const { RemoteAccessService } = await load('dsh-api-remote-access');
  new RemoteAccessService(ctx);
  // There is no upload request; only this unused registration boundary is a peer.
  ctx.provide('fileUploads', { registerAgentResolver: () => () => {} });
  const { SessionController } = await load('dsh-api-session-controller');
  const controller = new SessionController(ctx, {});
  // Exercise the public controller methods without installing an HTTP carrier.
  await controller[Service.init]();
  return { root, rootfs, guest, paths, ctx, controller };
}

test('Session creation makes the Direct directory and persists its canonical header', async (t) => {
  const { guest, paths, ctx, controller } = await harness(t);
  const cwd = `${guest}/nested/project`;
  const created = await controller.create({ cwd });
  const agent = ctx.agents.get(created.sessionId);
  assert.ok(agent);
  assert.equal(agent.session.header.cwd, paths.toHost(cwd));
  assert.ok((await stat(paths.toHost(cwd))).isDirectory());
  await assert.rejects(stat(guest), { code: 'ENOENT' });
  await ctx.sessions.flush(agent.session);
  const stored = await ctx.sessionPersistence.open(created.sessionId, 'read');
  try { assert.equal(stored.header.cwd, paths.toHost(cwd)); }
  finally { await stored.close(); }
  const reused = await controller.create({ cwd, sessionId: created.sessionId });
  assert.equal(reused.sessionId, created.sessionId);
});

test('Session creation follows the physical parent of an existing directory symlink', async (t) => {
  const { guest, paths, ctx, controller } = await harness(t);
  const physical = paths.toHost(guest);
  await mkdir(join(physical, 'actual/sub'), { recursive: true });
  await symlink('actual/sub', join(physical, 'link'));
  const created = await controller.create({ cwd: `${guest}/link/../new` });
  assert.equal(ctx.agents.get(created.sessionId).session.header.cwd, join(physical, 'actual/new'));
  assert.ok((await stat(join(physical, 'actual/new'))).isDirectory());
  await assert.rejects(stat(guest), { code: 'ENOENT' });
});

test('Session creation rejects an outside physical symlink before mkdir', async (t) => {
  const { root, rootfs, controller } = await harness(t);
  const outside = join(root, 'outside');
  await mkdir(outside);
  await symlink(outside, join(rootfs, 'escape'));
  await assert.rejects(controller.create({ cwd: join(rootfs, 'escape/new') }), /compatible launch/);
  await assert.rejects(stat(join(outside, 'new')), { code: 'ENOENT' });
});

test('Session creation rejects an L2S alias before creating a project', async (t) => {
  const { rootfs, guest, paths, controller } = await harness(t);
  const l2s = join(rootfs, 'root/.l2s');
  await mkdir(l2s, { recursive: true });
  await mkdir(paths.toHost(guest), { recursive: true });
  await symlink(l2s, join(paths.toHost(guest), 'l2s'));
  await assert.rejects(controller.create({ cwd: `${guest}/l2s/new` }), /compatible launch/);
  await assert.rejects(stat(join(l2s, 'new')), { code: 'ENOENT' });
  await assert.rejects(stat(guest), { code: 'ENOENT' });
});

test('Session creation without Direct retains the native physical directory', async (t) => {
  const { rootfs, ctx, controller } = await harness(t, { direct: false });
  const cwd = join(rootfs, 'native-project');
  const created = await controller.create({ cwd });
  assert.equal(ctx.agents.get(created.sessionId).session.header.cwd, cwd);
  assert.ok((await stat(cwd)).isDirectory());
});
