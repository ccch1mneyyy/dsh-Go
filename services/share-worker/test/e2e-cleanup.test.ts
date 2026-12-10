import { Buffer } from 'node:buffer';
import { createServer } from 'node:http';
import { expect, it, vi } from 'vitest';
import { run } from '../scripts/e2e.mjs';

const first = '0000000001', second = 'e000000001', unrelated = 'e000000099';
const adminKey = 'synthetic-admin-key-for-local-check';
const token = (id: string) => `synthetic-owner-token-${id}`;
type Mode = 'healthy' | 'admin-forbidden' | 'viewer-failed' | 'cleanup-failed';

// The real run() uses WebCrypto and loopback HTTP. This server only models
// ownership and the responses the existing checks require; it is not R2.
async function exercise(mode: Mode) {
  const objects = new Map([[unrelated, Buffer.from('unrelated object')]]);
  const uploads: { id: string; ttl: string }[] = [];
  const requests: { method: string; path: string; status: number; auth: string }[] = [];
  const server = createServer(async (request, response) => {
    const url = new URL(request.url!, 'http://localhost');
    const path = url.pathname, method = request.method!;
    const id = path.slice('/api/v1/c/'.length);
    const owner = request.headers.authorization === `Bearer ${token(id)}`;
    const auth = request.headers['x-admin-key'] ? 'admin' : owner ? 'owner' : request.headers.authorization ? 'other-bearer' : 'none';
    const reply = (status: number, body: string | Buffer = '', headers: Record<string, string> = {}) => {
      requests.push({ method, path, status, auth });
      response.writeHead(status, headers).end(body);
    };
    if (path === '/api/v1/c' && method === 'POST') {
      const chunks: Buffer[] = [];
      for await (const chunk of request) chunks.push(Buffer.from(chunk));
      const bytes = Buffer.concat(chunks);
      if (request.headers['content-type'] !== 'application/octet-stream') return reply(415);
      if (bytes.subarray(0, 4).toString() !== 'DSG1') return reply(400);
      const ttl = url.searchParams.get('ttl')!, id = ttl === 'forever' ? second : first;
      objects.set(id, bytes); uploads.push({ id, ttl });
      return reply(201, JSON.stringify({ id, deleteToken: token(id),
        expiresAt: ttl === 'forever' ? null : new Date(Date.now() + 7 * 86400_000).toISOString() }),
      { 'Content-Type': 'application/json' });
    }
    if (path.startsWith('/api/v1/c/')) {
      const bytes = objects.get(id);
      if (!bytes) return reply(404);
      if (method === 'DELETE') {
        const admin = request.headers['x-admin-key'] === adminKey && mode !== 'admin-forbidden';
        if (!admin && !(request.headers['x-admin-key'] === undefined && owner)) return reply(403);
        if (mode === 'cleanup-failed' && owner) return reply(503);
        objects.delete(id); return reply(204);
      }
      return reply(200, bytes, { 'Content-Type': 'application/octet-stream', 'X-Content-Type-Options': 'nosniff' });
    }
    const csp = "default-src 'none'; connect-src 'self'; frame-ancestors 'none'";
    if (path.startsWith('/c/')) {
      if (mode === 'viewer-failed' || mode === 'cleanup-failed') return reply(503);
      return reply(200, '<div id="dv-root"></div>', { 'Content-Type': 'text/html', 'Content-Security-Policy': csp });
    }
    if (path === '/share/') return reply(200, '<script src="share.js"></script>');
    if (path === '/share/share.js' || path === '/app.js') return reply(200, '', { 'Content-Type': 'application/javascript' });
    if (path === '/') return reply(200, '<title>DSH Go</title>', { 'Content-Security-Policy': csp });
    if (path === '/assets/features/01-local-engine.webp') return reply(200, Buffer.from('image'), {
      'Content-Type': 'image/webp', 'Cache-Control': 'public, max-age=3600',
    });
    return reply(404);
  });
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  const viewer = Object.getOwnPropertyDescriptor(globalThis, 'DshgoViewer');
  const printed: string[] = [];
  const stderr = vi.spyOn(console, 'error').mockImplementation((...args) => printed.push(args.join(' ')));
  let failure: unknown;
  try {
    const base = `http://127.0.0.1:${(server.address() as { port: number }).port}`;
    try { await run(base, { adminKey, log: (line: string) => printed.push(line) }); }
    catch (error) { failure = error; }
    return { failure, uploads, requests, remaining: [...objects.keys()], printed: printed.join('\n') };
  } finally {
    stderr.mockRestore();
    if (viewer) Object.defineProperty(globalThis, 'DshgoViewer', viewer);
    else Reflect.deleteProperty(globalThis, 'DshgoViewer');
    server.closeAllConnections();
    await new Promise<void>(resolve => server.close(() => resolve()));
  }
}

function noCredentials(printed: string) {
  for (const secret of [adminKey, token(first), token(second), token(unrelated)]) expect(printed).not.toContain(secret);
}

it('reclaims its confirmed permanent upload with its owner token when the admin check is forbidden', async () => {
  const result = await exercise('admin-forbidden');
  expect(result.failure).toMatchObject({ actual: 403, expected: 204 });
  expect(result.uploads).toEqual([{ id: first, ttl: '7d' }, { id: second, ttl: 'forever' }]);
  expect(result.requests).toContainEqual({ method: 'DELETE', path: `/api/v1/c/${second}`, status: 403, auth: 'admin' });
  expect(result.remaining, JSON.stringify(result.requests)).toEqual([unrelated]);
  expect(result.requests).toContainEqual({ method: 'DELETE', path: `/api/v1/c/${second}`, status: 204, auth: 'owner' });
  noCredentials(result.printed);
});

it('reclaims the confirmed seven-day upload when a later viewer check fails', async () => {
  const result = await exercise('viewer-failed');
  expect(result.failure).toMatchObject({ actual: 503, expected: 200 });
  expect(result.uploads).toEqual([{ id: first, ttl: '7d' }]);
  expect(result.remaining, JSON.stringify(result.requests)).toEqual([unrelated]);
  noCredentials(result.printed);
});

it('preserves the original check failure when owner cleanup is also rejected', async () => {
  const result = await exercise('cleanup-failed');
  expect(result.failure).toMatchObject({ actual: 503, expected: 200 });
  expect(result.requests).toContainEqual({ method: 'DELETE', path: `/api/v1/c/${first}`, status: 503, auth: 'owner' });
  expect(result.remaining).toEqual([unrelated, first]);
  expect(result.printed).toContain('cleanup');
  noCredentials(result.printed);
});

it('keeps successful deletes single and leaves unrelated objects untouched', async () => {
  const result = await exercise('healthy');
  expect(result.failure).toBeUndefined();
  expect(result.remaining).toEqual([unrelated]);
  expect(result.requests.filter(request => request.method === 'DELETE')).toEqual([
    { method: 'DELETE', path: `/api/v1/c/${first}`, status: 403, auth: 'other-bearer' },
    { method: 'DELETE', path: `/api/v1/c/${first}`, status: 204, auth: 'owner' },
    { method: 'DELETE', path: `/api/v1/c/${second}`, status: 204, auth: 'admin' },
  ]);
  noCredentials(result.printed);
});
