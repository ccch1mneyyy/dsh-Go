// Stdio MCP shim lent to external agent sessions on Android phone hosts (phone-mcp.js).
// Reads the loopback proxy URL and Bearer token from a 0600 file passed on argv (zero env),
// forwards JSON-RPC requests, preserves text/image blocks, and emits progress heartbeats.
import { readFileSync } from 'node:fs';
import { createInterface } from 'node:readline';

const { url, token, progressIntervalMs } = JSON.parse(readFileSync(process.argv[2], 'utf8'));
const PROGRESS_INTERVAL_MS = Number.isInteger(progressIntervalMs) && progressIntervalMs > 0 ? progressIntervalMs : 30_000;
const calls = new Map();

process.stdout.on('error', error => { process.exit(error?.code === 'EPIPE' ? 0 : 1); });
const send = message => process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', ...message })}\n`);

async function forward(id, method, params, progressToken) {
  const abort = new AbortController();
  calls.set(id, abort);
  let progress = 0;
  // Keeps long native waits (e.g. handoff) from looking stalled to MCP clients.
  const timer = progressToken === undefined ? undefined : setInterval(() => {
    send({ method: 'notifications/progress', params: { progressToken, progress: ++progress } });
  }, PROGRESS_INTERVAL_MS);
  try {
    const response = await fetch(url, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify({ method, params }),
      signal: abort.signal,
    });
    const body = await response.json();
    if (body && typeof body === 'object' && 'error' in body) {
      send({ id, error: body.error });
    } else if (body && typeof body === 'object' && 'result' in body) {
      send({ id, result: body.result });
    } else if (method === 'tools/call') {
      send({ id, result: { content: [{ type: 'text', text: 'Phone bridge returned an invalid response.' }], isError: true } });
    } else {
      send({ id, error: { code: -32603, message: 'Phone bridge returned an invalid response.' } });
    }
  } catch (error) {
    // A cancelled call gets no reply.
    if (!abort.signal.aborted) {
      if (method === 'tools/call') {
        send({ id, result: { content: [{ type: 'text', text: `Phone bridge unavailable: ${error?.message ?? error}` }], isError: true } });
      } else {
        send({ id, error: { code: -32603, message: `Phone bridge unavailable: ${error?.message ?? error}` } });
      }
    }
  } finally {
    clearInterval(timer);
    calls.delete(id);
  }
}

createInterface({ input: process.stdin }).on('line', line => {
  let message;
  try { message = JSON.parse(line); } catch { return; }
  const { id, method, params } = message;
  if (method === 'notifications/cancelled') {
    calls.get(params?.requestId)?.abort();
    return;
  }
  if (id === undefined) return;
  if (method === 'ping') send({ id, result: {} });
  else if (method === 'initialize' || method === 'tools/list') void forward(id, method, params);
  else if (method === 'tools/call') void forward(id, method, params, params?._meta?.progressToken);
  else send({ id, error: { code: -32601, message: `method not found: ${method}` } });
}).on('close', () => {
  for (const abort of calls.values()) abort.abort();
});
