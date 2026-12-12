// Real 0.3 Loader, package.json files and contributions HTTP; only public clocks
// are controlled. Cache age is elapsed time, independent of wall corrections.
import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtemp, writeFile, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { performance } from 'node:perf_hooks';
import { pathToFileURL } from 'node:url';
import { NativeCore } from '../bridge/dsh-go-bridge/lib/native/core.js';
import { effectiveLimits } from '../bridge/dsh-go-bridge/lib/native/limits.js';
import { createNativeRoutes } from '../bridge/dsh-go-bridge/lib/native/routes.js';

const prefix = process.env.DSH_PREFIX;
const PKG = 'catalog-clock-fixture';
const WALL = 1700000000000;

async function fixture(t) {
  const moduleFile = name => pathToFileURL(join(resolve(prefix), 'node_modules/@deepseek-ai', name, 'lib/index.js'));
  const { boot } = await import(moduleFile('dsh-app-boot'));
  const clock = { wall: WALL, mono: 0 }, observations = [];
  t.mock.method(Date, 'now', () => clock.wall);
  t.mock.method(performance, 'now', () => clock.mono);
  const dir = await mkdtemp(join(tmpdir(), 'native-catalog-clock-'));
  let ctx, core, routes, server;
  t.after(async () => {
    console.log(JSON.stringify({ case: t.name, observations }));
    routes?.dispose(); core?.dispose(); await ctx?.fiber.dispose();
    server?.closeAllConnections(); if (server) await new Promise(resolve => server.close(resolve));
    await rm(dir, { recursive: true, force: true });
  });
  const manifest = async declared => writeFile(join(dir, 'package.json'), JSON.stringify({
    name: PKG, version: declared ? '1.0.0' : '1.0.10', type: 'module',
    dshGo: { v: 1, contributes: { panels: declared ? [{ id: 'info', title: 'Info', view: 'view.json' }] : [] } },
  }));
  await manifest(true);
  await writeFile(join(dir, 'view.json'), JSON.stringify({ type: 'text', text: 'Fixture' }));
  await writeFile(join(dir, 'plugin.mjs'), 'export function apply() {}');
  const config = join(dir, 'main.json');
  await writeFile(config, JSON.stringify([{ id: 'plugin', name: pathToFileURL(join(dir, 'plugin.mjs')).href }]));
  ctx = await boot('dsh', config, [], context => { core = new NativeCore(context, effectiveLimits({}), 'test'); });
  await ctx.loader.await();
  const entry = ctx.loader.resolve('include:plugin'), fiber = entry?.fiber;
  assert(fiber, 'real Loader mounted the fixture');
  routes = createNativeRoutes(core);
  server = createServer((request, response) => {
    const url = new URL(request.url, 'http://local');
    void routes.handle(request, response, url.pathname, url);
  });
  server.listen(0, '127.0.0.1'); await once(server, 'listening');
  const url = `http://127.0.0.1:${server.address().port}/dsh-go/v1/contributions?v=1&app=1.0.0&surfaces=panels`;
  const get = async etag => {
    const response = await fetch(url, etag ? { headers: { 'if-none-match': etag } } : {});
    const body = response.status === 200 ? await response.json() : undefined;
    if (body) assert.equal(body.plugins.length, 1);
    assert.equal(ctx.loader.resolve('include:plugin'), entry);
    assert.equal(entry.fiber, fiber, 'manifest-only edits must not be confused with a plugin restart');
    const result = { mono: clock.mono, wallOffset: clock.wall - WALL, status: response.status,
      etag: response.headers.get('etag'), version: body?.plugins[0].version,
      panels: body?.plugins[0].contributes.panels.length };
    observations.push(result);
    return result;
  };
  const first = await get();
  assert.equal(first.status, 200); assert.equal(first.version, '1.0.0'); assert.equal(first.panels, 1);
  return { first, get, manifest, core, advance(mono, wallOffset = mono) { clock.mono = mono; clock.wall = WALL + wallOffset; } };
}

test('catalog keeps the normal two-second cache boundary', { skip: !prefix, timeout: 8000 }, async t => {
  const f = await fixture(t);
  await f.manifest(false);
  f.advance(1999);
  assert.equal((await f.get(f.first.etag)).status, 304, 'the normal cache window is retained');
  f.advance(2000);
  const current = await f.get(f.first.etag);
  assert.equal(current.status, 200); assert.equal(current.version, '1.0.10'); assert.equal(current.panels, 0);
  assert.notEqual(current.etag, f.first.etag);
});

test('catalog expires after elapsed time despite a wall-clock rollback', { skip: !prefix, timeout: 8000 }, async t => {
  const f = await fixture(t);
  await f.manifest(false);
  f.advance(1999, 1999 - 60000);
  assert.equal((await f.get(f.first.etag)).status, 304);
  f.advance(2000, 2000 - 60000);
  const atBoundary = await f.get(f.first.etag);
  f.advance(61000, 1000);
  const afterMinute = await f.get(f.first.etag);
  assert.deepEqual([atBoundary.status, afterMinute.status], [200, 200],
    'a withdrawn contribution must not remain cached while the wall clock catches up');
  assert.equal(atBoundary.panels, 0); assert.equal(afterMinute.panels, 0);
});

test('a forward wall-clock correction does not shorten the elapsed cache window', { skip: !prefix, timeout: 8000 }, async t => {
  const f = await fixture(t);
  await f.manifest(false);
  f.advance(100, 60100);
  const early = await f.get(f.first.etag);
  f.advance(2000, 62000);
  const current = await f.get(f.first.etag);
  assert.equal(early.status, 304, 'wall corrections do not force an early rescan');
  assert.equal(current.status, 200); assert.equal(current.panels, 0);
});

test('explicit invalidation still refreshes inside the elapsed cache window', { skip: !prefix, timeout: 8000 }, async t => {
  const f = await fixture(t);
  await f.manifest(false);
  f.advance(100, -59900);
  assert.equal((await f.get(f.first.etag)).status, 304);
  f.core.markDirty();
  const current = await f.get(f.first.etag);
  assert.equal(current.status, 200); assert.equal(current.version, '1.0.10'); assert.equal(current.panels, 0);
});
