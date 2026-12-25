// Reproduce #4367 at the session-list HTTP entry point. The real ACP child speaks
// JSON-RPC over stdio; only its measured cold-start/listing latency is simulated.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { once } from 'node:events';
import { test } from 'node:test';

const peer = `
const { createInterface } = require('node:readline');
createInterface({ input: process.stdin }).on('line', line => {
  const { method, id, params } = JSON.parse(line);
  if (id == null) return;
  const init = method === 'initialize';
  const result = init
    ? { protocolVersion: 1, agentCapabilities: { sessionCapabilities: { list: {} } } }
    : { sessions: [{ sessionId: 'cold-session', cwd: params.cwd || process.cwd(), title: 'Cold session', updatedAt: '2026-12-22T00:00:00Z' }] };
  setTimeout(() => process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, result }) + '\\n'), init ? 6500 : 10600);
});`;

for (const [name, base] of [['host', '../agent-host/'], ['bridge', '../bridge/dsh-go-bridge/']]) {
  test(`${name}: a cold ACP catalog completes after 6.5s initialize plus 10.6s list via HTTP`, { timeout: 45_000 }, async t => {
    const [{ AgentHub }, { createAgentRoutes }, vendor] = await Promise.all(
      ['lib/agents/hub.js', 'lib/agents/routes.js', 'lib/vendor/agent-backends/agent-backends.mjs']
        .map(p => import(new URL(base + p, import.meta.url))),
    );
    const root = await mkdtemp(join(tmpdir(), 'dsh-acp-cold-catalog-'));
    const previous = Object.fromEntries(['HOME', 'USERPROFILE', 'DSH_HOME'].map(k => [k, process.env[k]]));
    Object.assign(process.env, { HOME: root, USERPROFILE: root, DSH_HOME: join(root, 'dsh') });
    let hub, routes, server;
    t.after(async () => {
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
    });
    const file = join(root, 'peer.cjs');
    await writeFile(file, peer);
    const stub = id => ({ id, descriptor: { label: id }, detect: async () => ({ installed: false }) });
    hub = new AgentHub({ dataRoot: join(root, 'state'), load: async () => ({
      ...vendor, codexBackend: stub('codex'), claudeBackend: stub('claude'),
      ACP_PRESETS: [{ key: 'cold-fixture', label: 'Offline fixture', command: process.execPath, args: [file] }],
    }) });
    assert.equal((await hub.list()).find(r => r.id === 'acp:cold-fixture')?.resumable, true);
    routes = createAgentRoutes({ getHub: () => hub, send: (res, status, value) => {
      res.writeHead(status, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(value));
    } });
    server = createServer((req, res) => {
      const url = new URL(req.url, 'http://localhost');
      void routes.handle(req, res, url.pathname, url);
    });
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    const url = new URL('/dsh-go/v1/agent-backends/sessions', 'http://127.0.0.1:' + server.address().port);
    url.searchParams.set('backend', 'acp:cold-fixture');
    if (name === 'bridge') url.searchParams.set('cwd', root);
    const start = Date.now();
    const res = await fetch(url), result = await res.json();
    t.diagnostic('HTTP ' + res.status + ' in ' + (Date.now() - start) + 'ms: ' + JSON.stringify(result.error ?? result.sessions.map(s => s.id)));
    assert.equal(res.status, 200, result.error?.message);
    assert.deepEqual(result.sessions.map(s => s.id), ['cold-session']);
  });
}
