// The catalog outcome and cleanup of its short-lived process are independent.
// Use loopback HTTP and a self-expiring, synthetic ACP process tree only.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { access, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import { test } from 'node:test';

const peer = `
const { createInterface } = require('node:readline');
const { spawn } = require('node:child_process');
const { writeFileSync } = require('node:fs');
const [mode, started, done] = process.argv.slice(2);
const child = spawn(process.execPath, ['-e',
  "setTimeout(() => require('node:fs').writeFileSync(process.argv[1], 'done'), 6500)", done],
  {stdio: ['ignore', 'inherit', 'ignore']});
child.once('spawn', () => writeFileSync(started, 'started'));
child.unref();
createInterface({ input: process.stdin }).on('line', line => {
  const { method, id, params } = JSON.parse(line);
  if (id == null) return;
  const reply = { jsonrpc: '2.0', id };
  if (method === 'initialize') reply.result = { protocolVersion: 1, agentCapabilities: { sessionCapabilities: { list: {} } } };
  else if (mode === 'failure') reply.error = { code: -32000, message: 'synthetic list failure' };
  else reply.result = { sessions: [{ sessionId: 'cleanup-session', cwd: params.cwd || process.cwd() }] };
  process.stdout.write(JSON.stringify(reply) + '\\n');
});
`;
const exists = async path => access(path).then(() => true, () => false);

for (const [name, base] of [['host', '../agent-host/'], ['bridge', '../bridge/dsh-go-bridge/']]) {
  for (const mode of ['success', 'failure']) {
    test(`${name}: catalog ${mode} is not overwritten by temporary child stdio cleanup`, {
      skip: process.platform === 'win32' ? 'POSIX inherited-pipe fixture' : false,
      timeout: 18_000,
    }, async t => {
      const [{ AgentHub }, { createAgentRoutes }, vendor] = await Promise.all(
        ['lib/agents/hub.js', 'lib/agents/routes.js', 'lib/vendor/agent-backends/agent-backends.mjs']
          .map(p => import(new URL(base + p, import.meta.url))),
      );
      const root = await mkdtemp(join(tmpdir(), 'dsh-acp-cleanup-'));
      const started = join(root, 'started'), done = join(root, 'done'), file = join(root, 'peer.cjs');
      const previous = Object.fromEntries(['HOME', 'USERPROFILE', 'DSH_HOME'].map(k => [k, process.env[k]]));
      Object.assign(process.env, { HOME: root, USERPROFILE: root, DSH_HOME: join(root, 'dsh') });
      let hub, routes, server;
      t.after(async () => {
        try {
          // The fixture descendant exits by itself: do not kill an arbitrary
          // process or leave a pipe-holder behind after a failed assertion.
          if (await exists(started)) {
            const deadline = Date.now() + 10_000;
            while (!(await exists(done)) && Date.now() < deadline) await delay(30);
            assert.equal(await exists(done), true, 'synthetic descendant must exit on its own');
          }
        } finally {
          try {
            routes?.dispose();
            if (server?.listening) await new Promise(resolve => server.close(resolve));
            await hub?.dispose();
          } finally {
            for (const [key, value] of Object.entries(previous)) {
              if (value == null) delete process.env[key]; else process.env[key] = value;
            }
            await rm(root, { recursive: true, force: true });
          }
        }
      });
      await writeFile(file, peer);
      const diagnostics = [];
      const stub = id => ({ id, descriptor: { label: id }, detect: async () => ({ installed: false }) });
      hub = new AgentHub({
        dataRoot: join(root, 'state'),
        logger: { debug: message => diagnostics.push(message) },
        load: async () => ({
          ...vendor, codexBackend: stub('codex'), claudeBackend: stub('claude'),
          ACP_PRESETS: [{ key: 'cleanup-fixture', label: 'Offline fixture', command: process.execPath, args: [file, mode, started, done] }],
        }),
      });
      assert.equal((await hub.list()).find(row => row.id === 'acp:cleanup-fixture')?.resumable, true);
      routes = createAgentRoutes({ getHub: () => hub, send: (res, status, value) => {
        res.writeHead(status, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify(value));
      } });
      server = createServer((req, res) => {
        const url = new URL(req.url, 'http://localhost');
        void routes.handle(req, res, url.pathname, url);
      });
      server.listen(0, '127.0.0.1'); await once(server, 'listening');
      const url = new URL('/dsh-go/v1/agent-backends/sessions', 'http://127.0.0.1:' + server.address().port);
      url.searchParams.set('backend', 'acp:cleanup-fixture');
      if (name === 'bridge') url.searchParams.set('cwd', root);
      const start = Date.now(), res = await fetch(url), result = await res.json();
      t.diagnostic(`HTTP ${res.status} in ${Date.now() - start}ms`);
      assert.equal(await exists(started), true);
      assert.equal(await exists(done), false, 'cleanup deadline occurred while the fixture still held stdout');
      if (mode === 'success') {
        assert.equal(res.status, 200, result.error?.message);
        assert.deepEqual(result.sessions.map(row => row.id), ['cleanup-session']);
      } else {
        assert.equal(res.status, 500);
        assert.match(result.error?.message, /synthetic list failure/);
      }
      assert.ok(diagnostics.some(line => /catalog cleanup failed.*agent process did not close/.test(line)),
        'cleanup failure remains observable even though the original operation outcome is preserved');
    });
  }
}
