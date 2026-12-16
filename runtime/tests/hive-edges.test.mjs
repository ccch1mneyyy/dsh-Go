// What the recorded runs (hive-conformance) and the random ones (hive-network) let through
// when the kernel was broken on purpose, one line at a time: the order and the measure of
// what goes on a link, who may read through another node, and which record a room takes
// when two say the same thing.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Feed, sizeOf } from '../agent-host/lib/hive/feed.js';
import { Node } from '../agent-host/lib/hive/node.js';
import { RoomLog } from '../agent-host/lib/hive/room.js';

const copy = value => JSON.parse(JSON.stringify(value));
const tick = () => new Promise(resolve => setImmediate(resolve));
const settle = async () => { for (let i = 0; i < 12; i++) await tick(); };
/** One node and what it puts on its link to B. */
const probe = options => {
  const node = new Node('A', options), frames = [], link = node.link('B', frame => frames.push(copy(frame)));
  return { node, link, data: () => frames.filter(([kind]) => kind === 'data') };
};
const bytes = frames => frames.reduce((sum, frame) => sum + (frame[2] ?? []).reduce((each, entry) => each + sizeOf(entry), 0), 0);
function wire(x, y) {
  const w = { up: true };
  w.x = x.link(y.id, frame => w.up && queueMicrotask(() => w.up && w.y.receive(copy(frame))));
  w.y = y.link(x.id, frame => w.up && queueMicrotask(() => w.up && w.x.receive(copy(frame))));
  w.cut = () => { w.up = false; w.x.down(); w.y.down(); };
  return w;
}

test('a position is what was first stored there; a measure of bytes stops at the entry that fills it', () => {
  const feed = new Feed();
  feed.accept([[1, 'a'], [2, 'b']]); feed.accept([[2, 'another']]);
  assert.equal(feed.entries.get(2)[1], 'b');
  const first = [1, 'x'.repeat(20)], other = new Feed();
  other.accept([first, [2, 'y'], [3, 'z']]);
  assert.deepEqual(other.after(0, sizeOf(first)).map(([pos]) => pos), [1]);
});

test('what is for somebody goes first, then what is live, then files', async () => {
  const { node, link, data } = probe();
  node.feed('s').append(1); node.feed('b/f').append(1); node.send('B', 'm');
  link.receive(['open', 1, 'A/b/f', {}]); link.receive(['open', 2, 'A/s', {}]); link.receive(['open', 3, 'A/to/B', {}]);
  await tick();
  assert.deepEqual(data().map(([, channel]) => channel), [3, 2, 1]);
});

test('who may not read a feed does not get it through another node either', async () => {
  const a = new Node('A'), b = new Node('B', { may: peer => peer !== 'C' }), c = new Node('C');
  a.feed('s').append('not for C');
  wire(a, b); wire(b, c); await settle();
  const got = []; let gone = false;
  c.subscribe('A/s', {}, entries => got.push(...entries), { onGone: () => { gone = true; } });
  await settle();
  assert.deepEqual(got, []);
  assert(gone, 'to C there is no such feed');
});

test('a link carries a measure at a time: no more under way, freed when it lands, less when it is slow', async () => {
  const big = 'x'.repeat(1000);
  const files = probe();
  for (let i = 0; i < 200; i++) files.node.feed('b/f').append(big);
  files.link.receive(['open', 1, 'A/b/f', {}]); await tick();
  assert(bytes(files.data()) < 40_000);

  const messages = probe();
  for (let i = 0; i < 300; i++) messages.node.send('B', big);
  messages.link.receive(['open', 1, 'A/to/B', {}]); await tick();
  assert(bytes(messages.data()) < 70_000);

  const landing = probe(), live = landing.node.feed('s');
  landing.link.receive(['open', 1, 'A/s', {}]); await tick();
  for (let i = 0; i < 40; i++) {
    const sent = landing.data().length;
    live.append('y'.repeat(1000)); await tick();
    assert.equal(landing.data().length, sent + 1);
    landing.link.receive(['ack', 1, live.epoch, live.head]);
  }
  assert.equal(landing.link.flight, 0);

  let clock = 0;
  const slow = probe({ now: () => clock }), feed = slow.node.feed('s');
  slow.link.receive(['open', 1, 'A/s', {}]); await tick();
  for (let i = 0; i < 14; i++) {
    feed.append('z'.repeat(1000)); await tick();
    if (i) clock += 1000;
    slow.link.receive(['ack', 1, feed.epoch, feed.head]);
  }
  const before = bytes(slow.data());
  for (let i = 0; i < 20; i++) feed.append('z'.repeat(1000));
  await tick();
  assert(bytes(slow.data()) - before < 5_000);
});

test('a room is what it was first opened as, a seat whose it first was, in whatever order they arrive', () => {
  const record = (at, id, more) => ({ id, at, time: 0, by: 'x', ...more }), log = new RoomLog('a');
  log.know(record([2, 'b'], '2.b', { open: { title: 'second' } }));
  log.know(record([1, 'a'], '1.a', { open: { title: 'first' } }));
  log.know(record([4, 'b'], '4.b', { seat: { id: 's', agent: 'two' } }));
  log.know(record([3, 'a'], '3.a', { seat: { id: 's', agent: 'one' } }));
  assert.equal(log.about.title, 'first');
  assert.equal(log.seats().get('s').agent, 'one');
});

test('a writer back from an older copy of its disk starts its feed anew', async () => {
  const journal = [], a = new Node('A', { journal }), b = new Node('B', { onMessage: () => {} });
  a.send('B', 'one');
  const old = structuredClone(journal);
  a.send('B', 'two');
  const epoch = a.feed('to/B').epoch, w = wire(a, b);
  b.listen('A'); await settle(); w.cut();

  const back = new Node('A', { journal: old });
  back.send('B', 'three');
  assert.equal(back.feed('to/B').epoch, epoch);
  wire(back, b); await settle();
  assert.notEqual(back.feed('to/B').epoch, epoch);
});
