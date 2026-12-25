// #4188: the built-in DSH ACP backend returns only ids and cwd, and resumes without replay.
import assert from 'node:assert/strict';
import { appendFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { pipeline } from 'node:stream/promises';
import { constants, createZstdDecompress, zstdCompressSync } from 'node:zlib';
import { frameAlignedZstd } from '../agent-host/lib/agents/zstd-frames.js';
import { AgentHub } from '../agent-host/lib/agents/hub.js';

function fixture(t) {
  const home = mkdtempSync(join(tmpdir(), 'dsh-history-'));
  const env = { DSH_HOME: home };
  const backend = {
    id: 'acp:dsh', descriptor: { label: 'DSH' },
    catalog: { list: async () => [{ id: 'saved', cwd: home, title: { text: 'folder', source: 'fallback' }, createdAt: 0, updatedAt: 0 }] },
    open: async ({ sessionId }) => ({
      ref: { sessionId }, cwd: home, status: 'idle', capabilities: {},
      history: async () => [{ type: 'session.ready', sessionId, cwd: home }, ...backend.replay],
      subscribe: () => () => {}, dispose: async () => {},
    }),
    replay: [],
  };
  const hub = new AgentHub({
    dataRoot: home,
    cliEnv: { resolve: async () => ({ env }), cachedDelta: () => env },
    load: async () => ({
      claudeBackend: { id: 'claude' }, codexBackend: { id: 'codex' },
      ACP_PRESETS: [backend], createAcpBackend: spec => spec,
    }),
  });
  t.after(async () => {
    await hub.dispose();
    rmSync(home, { recursive: true, force: true });
  });
  const save = (rows, header = {}) => {
    const dir = join(home, 'sessions', '--work--', 'saved');
    mkdirSync(dir, { recursive: true });
    const file = join(dir, 'session.v4.jsonl.zstd');
    const line = record => JSON.stringify(record) + '\n';
    const body = Buffer.from(rows.map(([type, data], seq) => line({ type, data, seq, time: 1234 + seq })).join(''));
    const split = body.indexOf('你') + 1;
    const frames = [line({ id: 'saved', createdAt: 1234, cwd: home, ...header }), body.subarray(0, split), body.subarray(split)];
    writeFileSync(file, Buffer.concat(frames.map(frame => zstdCompressSync(frame))));
    return file;
  };
  const resume = async () => hub.attach(await hub.start({
    backendId: 'acp:dsh', target: { kind: 'resume', sessionId: 'saved', cwd: home },
  }), () => {});
  return { hub, save, resume, backend };
}

const content = text => [{ type: 'text', text }];
const turns = [
  ['session/title', { title: 'draft' }],
  ['turn/start', { turn: 1 }],
  ['user/message', { source: { kind: 'user' }, content: content('你好') }],
  ['assistant/message', { message: { id: 'a', content: content('Hello') } }],
  ['turn/end', { turn: 1 }],
  ['turn/start', { turn: 2 }],
  ['user/message', { source: { kind: 'context' }, content: content('internal') }],
  ['user/message', { id: 'u', content: content('Run') }],
  ['tool/call', { callId: 'c', name: 'test', arguments: { x: 1 } }],
  ['tool/result', { message: { toolCallId: 'c', content: content('Done') } }],
  ['turn/end', { turn: 2 }],
  ['session/title', { title: 'Latest' }],
];

test('DSH fills uncached metadata, previews whole turns and resumes without importing disk sequence numbers', async t => {
  const { hub, save, resume } = fixture(t);
  save(turns);
  const [row] = await hub.sessions('acp:dsh');
  assert.equal(row.title, 'Latest');
  assert.equal(row.createdAt, 1234);
  assert.ok(row.updatedAt > 1234);
  const page = await hub.preview('acp:dsh', 'saved', { limit: 2 });
  assert.equal(page.hasEarlier, true);
  assert.deepEqual(page.events.map(e => e.type), ['session.title', 'turn.start', 'user.message', 'tool.call', 'tool.result', 'turn.end']);
  assert.equal(page.events[4].text, 'Done');
  const view = await resume();
  assert.equal(view.activeTurn, null);
  assert.deepEqual(view.events.filter(e => e.type === 'user.message').map(e => e.text), ['你好', 'Run']);
  assert.equal(view.events.find(e => e.type === 'assistant.message').blocks[0].text, 'Hello');
  assert.equal(view.events.at(-1).type, 'session.ready');
  save(turns.slice(1, 4));
  assert.equal((await hub.sessions('acp:dsh'))[0].title, '你好');
  assert.equal((await hub.preview('acp:dsh', 'saved')).events.at(-1).reason.kind, 'interrupted');
});

test('DSH prefers an actual ACP replay and does not expose unrelated, subagent or corrupt logs', async t => {
  const { hub, save, resume, backend } = fixture(t);
  save(turns);
  backend.replay.push({ type: 'user.message', text: 'replayed', id: 'u' });
  const view = await resume();
  assert.deepEqual(view.events.map(e => e.type), ['session.ready', 'user.message']);
  for (const header of [{ id: 'other' }, { origin: 'subagent' }]) {
    save(turns, header);
    // Many times: stopping at the header used to throw once more, uncaught, about every other time.
    for (let i = 0; i < 20; i += 1) assert.equal(await hub.preview('acp:dsh', 'saved'), null);
  }
  writeFileSync(save(turns), 'corrupt');
  assert.equal(await hub.preview('acp:dsh', 'saved'), null);
  assert.equal(await hub.preview('acp:dsh', '../saved'), null);
  await assert.rejects(hub.preview('claude', 'saved'), { code: 'unsupported' });
});

test('a later unfinished frame is not presented as an older complete conversation', async t => {
  const { hub, save } = fixture(t);
  for (const tail of [
    zstdCompressSync('unused', { params: { [constants.ZSTD_c_checksumFlag]: 1 } }).subarray(0, -1),
    Buffer.from([0x50, 0x2a, 0x4d, 0x18, 2, 0, 0, 0, 0xaa]), // skippable frame missing one byte
    Buffer.from('not a frame'),
  ]) {
    appendFileSync(save(turns), tail);
    assert.equal(await hub.preview('acp:dsh', 'saved'), null);
  }
});

test('the compatibility writer preserves all input bytes and never crosses a frame in one write', async () => {
  const repeated = Buffer.alloc(380000, 97); // multi-block; also exercises RLE blocks
  const skippable = Buffer.from([0x5f, 0x2a, 0x4d, 0x18, 4, 0, 0, 0, 0x28, 0xb5, 0x2f, 0xfd]);
  const frames = [zstdCompressSync(''), skippable,
    zstdCompressSync(repeated, { params: { [constants.ZSTD_c_checksumFlag]: 1 } }), zstdCompressSync('tail')];
  const all = Buffer.concat(frames);
  for (const size of [1, 7, 31, all.length]) {
    const input = (async function* () {
      for (let i = 0; i < all.length; i += size) yield all.subarray(i, i + size);
    })();
    let frame = 0, offset = 0;
    for await (const bytes of frameAlignedZstd(input)) {
      assert.ok(bytes.length > 0 && offset + bytes.length <= frames[frame].length);
      assert.deepEqual(bytes, frames[frame].subarray(offset, offset + bytes.length));
      offset += bytes.length;
      if (offset === frames[frame].length) { frame++; offset = 0; }
    }
    assert.equal(frame, frames.length);
  }
});

// Force the compatibility path even on Node versions with native multiframe support.
test('frame-aligned writes are consumed by the strict streaming Zstandard decoder', async () => {
  const first = Buffer.alloc(380000);
  for (let i = 0; i < first.length; i++) first[i] = (i * 37 + (i >>> 8)) & 255;
  const last = Buffer.from('最后一帧');
  const skippable = Buffer.from([0x5f, 0x2a, 0x4d, 0x18, 4, 0, 0, 0, 0x28, 0xb5, 0x2f, 0xfd]);
  const frames = [zstdCompressSync(''), skippable,
    zstdCompressSync(first, { params: { [constants.ZSTD_c_checksumFlag]: 1 } }),
    zstdCompressSync(last)];
  const decode = async (input, size) => {
    const source = (async function* () {
      for (let i = 0; i < input.length; i += size) yield input.subarray(i, i + size);
    })();
    const chunks = [];
    await pipeline(source, frameAlignedZstd, createZstdDecompress({ rejectGarbageAfterEnd: true }),
      async output => { for await (const bytes of output) chunks.push(bytes); });
    return Buffer.concat(chunks);
  };
  const all = Buffer.concat(frames);
  for (const size of [7, 31, all.length]) {
    assert.deepEqual(await decode(all, size), Buffer.concat([first, last]));
  }
  const corrupt = Buffer.from(frames[2]);
  corrupt[corrupt.length - 1] ^= 1; // invalidate checksum, not the frame boundary
  await assert.rejects(decode(Buffer.concat([frames[0], skippable, corrupt, frames[3]]), 7));
});
