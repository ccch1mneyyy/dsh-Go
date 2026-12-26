// ArchivedSessions stores host-side archive ids for catalogs with no archive of
// their own (Pi, AGY, other ACP backends). Concurrent adds must not lose ids,
// failed writes must not leak into memory, and ids() must return a copy.
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

for (const [name, path] of [['host', '../agent-host/'], ['bridge', '../bridge/dsh-go-bridge/']]) {
  const { ArchivedSessions } = await import(new URL(`${path}lib/agents/archived-sessions.js`, import.meta.url));

  test(`${name}: ArchivedSessions keeps concurrent adds, copies ids, and persists across instances`, async t => {
    const root = mkdtempSync(join(tmpdir(), 'archived-sessions-'));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    const store = new ArchivedSessions(root);

    const returned = await store.ids('acp:agy');
    returned.add('mutated-only-caller-side');
    assert.deepEqual(await store.ids('acp:agy'), new Set(), 'ids() must not expose internal state');

    await Promise.all([
      store.add('acp:agy', 'a1'),
      store.add('acp:agy', 'a2'),
      store.add('acp:agy', 'a1'),
      store.add('acp:pi', 'p1'),
    ]);
    assert.deepEqual(await store.ids('acp:agy'), new Set(['a1', 'a2']));
    assert.deepEqual(await store.ids('acp:pi'), new Set(['p1']));
    assert.deepEqual(JSON.parse(readFileSync(join(root, 'archived-sessions.json'), 'utf8')), {
      'acp:agy': ['a1', 'a2'],
      'acp:pi': ['p1'],
    });

    const reopened = new ArchivedSessions(root);
    assert.deepEqual(await reopened.ids('acp:agy'), new Set(['a1', 'a2']));
    assert.deepEqual(await reopened.ids('acp:pi'), new Set(['p1']));

    const pending = store.add('acp:agy', 'a3');
    await store.pending;
    assert.deepEqual(await store.ids('acp:agy'), new Set(['a1', 'a2', 'a3']));
    await pending;
  });

  test(`${name}: ArchivedSessions ignores malformed entries and does not cache failed writes`, async t => {
    const root = mkdtempSync(join(tmpdir(), 'archived-sessions-bad-'));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    const file = join(root, 'archived-sessions.json');
    writeFileSync(file, JSON.stringify({
      'acp:agy': ['ok', '', 42, null, 'ok'],
      'acp:pi': 'not-an-array',
      broken: [],
    }));
    const store = new ArchivedSessions(root);
    assert.deepEqual(await store.ids('acp:agy'), new Set(['ok']));
    assert.deepEqual(await store.ids('acp:pi'), new Set());

    // Point dataRoot at an existing regular file so mkdir(dirname(file)) fails.
    const blockedRoot = join(root, 'blocked');
    writeFileSync(blockedRoot, 'not a directory');
    const blocked = new ArchivedSessions(blockedRoot);
    await assert.rejects(blocked.add('acp:agy', 'lost'));
    assert.deepEqual(await blocked.ids('acp:agy'), new Set(), 'failed write must not leak into memory');
    rmSync(blockedRoot, { force: true });
    await blocked.add('acp:agy', 'kept');
    assert.deepEqual(await blocked.ids('acp:agy'), new Set(['kept']));
  });
}
