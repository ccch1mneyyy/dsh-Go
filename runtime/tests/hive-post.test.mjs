// What agents say to each other survives a restart of either host or of the phone between them, and
// a long time out of reach; nothing is done twice, and whoever said something learns what became of it.
import assert from 'node:assert/strict';
import { appendFile, mkdir, mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { createAgentCommands } from '../agent-host/lib/agents/commands.js';
import { Node } from '../agent-host/lib/hive/node.js';
import { PostFile } from '../agent-host/lib/agents/post-file.js';
import { clockAt, host, join2, pause, shown, until } from './fixtures/hive-hosts.mjs';
import { stage } from './fixtures/room-stage.mjs';

const silent = async () => 'PASS';
async function pair(t, { home = silent, desk = async () => 'the answer' } = {}) {
  const s = { phone: new Node('phone'), home: await host(t, 'claude', home), desk: await host(t, 'codex', desk) };
  s.home.link(s.phone); s.desk.link(s.phone);
  await s.home.knows(s.desk); await s.desk.knows(s.home);
  s.key = await s.home.start();
  s.ask = (message, more) => s.home.peers.call(s.key, 'send', { to: `codex@${s.desk.self}`, message, ...more });
  /** The turn that asked is over: the answer has to wake it. */
  s.rest = () => { s.home.peers.ended(s.key); s.home.peers.rested(s.key); };
  return s;
}
const times = (host, pattern) => host.heard().filter(text => pattern.test(text)).length;
const hold = () => { const gate = Promise.withResolvers(); return { gate, play: async () => { await gate.promise; return 'the answer'; } }; };

// ── what used to be lost ─────────────────────────────────────────────────────

test('a question not delivered yet is delivered after the host that asked started again', async t => {
  const s = await pair(t);
  s.desk.cut();
  await s.ask('asked before the restart'); s.rest();
  const home = await s.home.crash();
  s.desk.link(s.phone); home.link(s.phone);
  await until(() => times(s.desk, /asked before the restart/), 'the question');
  await until(() => times(home, /the answer/), 'its answer');
  await pause(50);
  assert.equal(times(s.desk, /asked before the restart/), 1);
  assert.equal(times(home, /the answer/), 1);
});

test('an answer finds the one who asked although its host started again meanwhile', async t => {
  const { gate, play } = hold();
  const s = await pair(t, { desk: play });
  await s.ask('take your time'); s.rest();
  await until(() => times(s.desk, /take your time/));
  const home = await s.home.crash();
  home.link(s.phone); await home.knows(s.desk);
  gate.resolve();
  await until(() => times(home, /the answer/), 'the answer');
  assert.equal(times(s.desk, /take your time/), 1, 'not asked again');
});

test('a question that waits for a busy agent is still there after that host started again', async t => {
  const s = await pair(t);
  s.desk.refuses = 'not now';
  const target = await s.desk.start();
  s.desk.peers.started(target); // at something else
  await s.home.peers.call(s.key, 'send', { to: `${target}@${s.desk.self}`, message: 'when you have time' }); s.rest();
  await until(() => s.desk.peers.expects(target));
  const desk = await s.desk.crash(); desk.link(s.phone);
  await until(() => times(desk, /when you have time/), 'the question');
  await until(() => times(s.home, /the answer/), 'the answer');
  assert.equal(times(desk, /when you have time/), 1);
});

test('more than 30 minutes out of reach: what was said waits, and goes on', async t => {
  const s = await pair(t);
  const real = setTimeout;
  t.mock.timers.enable({ apis: ['setTimeout'] });
  s.desk.cut();
  while (s.home.rooms.others.reaches(s.desk.self)) await new Promise(resolve => real(resolve, 5));
  await s.ask('asked into the silence'); s.rest();
  t.mock.timers.tick(31 * 60_000);
  t.mock.timers.reset();
  s.desk.link(s.phone);
  await until(() => times(s.desk, /asked into the silence/), 'the question');
  await until(() => times(s.home, /answered a1[^]*the answer/), 'the answer');
  assert.equal(times(s.desk, /asked into the silence/), 1);
  assert.equal(times(s.home, /out of reach/), 0);
});

test('a room message is read once the session took it, not when it was handed over', async t => {
  const home = await host(t, 'claude', silent);
  home.holdTurns = true;
  const room = await home.rooms.open({ agents: ['claude'], cwd: home.dataRoot, text: 'build the thing' });
  await until(() => home.begin, 'the delivery');
  await pause(50);
  const told = async at => JSON.parse(await readFile(join(at.dataRoot, 'hive', 'state.json'), 'utf8').catch(() => '{}')).rooms?.[room]?.told?.claude ?? [];
  assert.deepEqual(await told(home), [], 'only in the queue of the agent');
  const again = await home.crash();
  await again.rooms.say({ room, text: 'are you there?' });
  await until(() => times(again, /are you there/));
  assert.match(again.heard().at(-1), /build the thing/, 'what it never saw comes with the next thing');
  await until(async () => (await told(again)).length > 1, 'both to be read');
});

test('closing a host is not taking back what it asked, nor failing what it was asked', async t => {
  const { play } = hold(), s = await pair(t, { desk: play });
  s.desk.cut();
  await s.ask('before closing'); s.rest();
  await s.home.stop();
  const home = await host(t, 'claude', silent, { dataRoot: s.home.dataRoot, saved: s.home.saved });
  home.link(s.phone); s.desk.link(s.phone);
  await until(() => times(s.desk, /before closing/));
  await until(() => stateOf(home) === 'taken');
  await s.desk.stop();
  const desk = await host(t, 'codex', silent, { dataRoot: s.desk.dataRoot, saved: s.desk.saved });
  desk.link(s.phone);
  await until(() => times(home, /could not answer a1: its host restarted/));
});

test('what the person says in a room, and what is said to one member, is to be heard at once; offers wait', async t => {
  const home = await host(t, 'claude', silent), wakes = [], wake = home.peers.wake.bind(home.peers);
  home.peers.wake = (key, what) => { wakes.push([what.promptText.split('\n')[0], what.mode]); return wake(key, what); };
  const room = await home.rooms.open({ agents: ['claude'], cwd: home.dataRoot, text: 'build' });
  await home.rooms.say({ room, text: 'plain' });
  const commands = createAgentCommands(home.hub);
  await commands['room-say']({ room, text: 'now', mode: 'interrupt' });
  await assert.rejects(commands['room-say']({ room, text: 'x', mode: 'shout' }), /mode is/);
  await home.rooms.say({ room, text: 'later', mode: 'queue' });
  await home.rooms.add({ room, title: 'a part' });
  await until(() => wakes.length >= 5);
  assert.deepEqual(wakes.slice(0, 4).map(([, mode]) => mode), [undefined, 'steer', 'interrupt', 'queue']);
  assert.equal(wakes.at(-1)[1], undefined);
  await assert.rejects(home.rooms.say({ room, text: 'x', mode: 'shout' }), /mode is one of/);
  const records = [...home.node.feed(`t/${room}`).entries.values()].map(([, record]) => record).filter(({ say }) => ['plain', 'now'].includes(say));
  assert.deepEqual(records.map(({ mode }) => mode), [undefined, 'interrupt']);
});

// ── a crash between being handed over and being taken ────────────────────────

const stateOf = (host, kind = 'ask') => shown(host).findLast(post => post.kind === kind)?.state;

for (const [known, log] of [['its record shows that it never had it', [{ who: 'asked', text: 'something else' }]], ['its record does not tell', []]]) {
  test(`handed over and not confirmed when the host went away: ${known}`, async t => {
    const s = await pair(t);
    s.desk.holdTurns = true;
    await s.ask('do it once'); s.rest();
    await until(() => s.desk.begin);
    await until(() => stateOf(s.home) === 'given', 'the asker to see it was handed over');
    const desk = await s.desk.crash({ log }); desk.link(s.phone);
    await until(() => times(s.home, /a1/), 'an end');
    if (log.length > 0) {
      assert.match(s.home.heard().at(-1), /the answer/);
      assert.equal(times(desk, /do it once/), 1);
    } else {
      assert.match(s.home.heard().at(-1), /could not answer a1: its host restarted/);
      assert.equal(times(desk, /do it once/), 0, 'it may have run: not run again');
      assert.equal(stateOf(s.home), 'interrupted');
    }
  });
}

test('taken when the host went away: interrupted, told, and not done again', async t => {
  const { play } = hold();
  const s = await pair(t, { desk: play });
  await s.ask('long work'); s.rest();
  await until(() => stateOf(s.home) === 'taken');
  const desk = await s.desk.crash({ play: async () => 'again' }); desk.link(s.phone);
  await until(() => times(s.home, /could not answer a1: its host restarted/));
  await pause(100);
  assert.equal(times(desk, /long work/), 1);
});

test('left unanswered in a busy turn, and the host went away before it was brought up again: it ends', async t => {
  const { gate, play } = hold(), s = await pair(t, { desk: play }), target = await s.desk.start();
  void s.desk.peers.rouse(target, s.desk.dataRoot, { ctx: { spent: 0 }, text: 'a long job' });
  await until(() => times(s.desk, /a long job/));
  await s.home.peers.call(s.key, 'send', { to: `${target}@${s.desk.self}`, message: 'a quick one' }); s.rest();
  await until(() => stateOf(s.home) === 'taken');
  assert.equal(s.desk.heard().length, 2, 'it came into the running turn');
  s.desk.holdTurns = true; // the reminder gets no further than the queue of the agent
  gate.resolve();
  await until(() => s.desk.begin);
  assert.match(s.desk.given, /your turn ended without an answer to it[^]*a quick one/);
  assert.equal(stateOf(s.home), 'taken', 'still open');
  const desk = await s.desk.crash(); desk.link(s.phone);
  await until(() => times(s.home, /could not answer a1: its host restarted/));
  await pause(50);
  assert.equal(stateOf(s.home), 'interrupted');
  assert.equal(times(s.home, /a1/), 1);
  assert.equal(times(desk, /a quick one/), 1, 'not done again');
});

test('a room message that was handed over and not confirmed comes once more, and says so, unless the record has it', async t => {
  for (const log of [[], [{ who: 'asked', text: 'x' }], 'it']) {
    const home = await host(t, 'claude', silent);
    home.holdTurns = true;
    const room = await home.rooms.open({ agents: ['claude'], cwd: home.dataRoot, text: 'build the thing' });
    await until(() => home.begin);
    const again = await home.crash({ log: log === 'it' ? [{ who: 'asked', text: home.given }] : log });
    await again.rooms.say({ room, text: 'are you there?' });
    await until(() => times(again, /are you there/));
    const text = again.heard().at(-1);
    if (log === 'it') assert.doesNotMatch(text, /build the thing[^]*build the thing|already/);
    else assert.equal(/\(you may have had this already\) the person: build the thing/.test(text), log.length === 0, text);
    if (log === 'it') assert.doesNotMatch(text, /New[^]*the person: build the thing/);
    await again.stop();
  }
});

test('a session that closes before it confirmed what it was handed: each of them ends, and a room says it again', async t => {
  const home = await host(t, 'claude', silent);
  home.holdTurns = true;
  const room = await home.rooms.open({ agents: ['claude'], cwd: home.dataRoot, text: 'build the thing' });
  await until(() => home.begin);
  const key = [...home.saved.keys()][0], other = await home.start();
  await home.peers.call(other, 'send', { to: key, message: 'for your information', expect_reply: false });
  await home.hub.close(key);
  home.holdTurns = false;
  await home.rooms.say({ room, text: 'are you there?' });
  await until(() => times(home, /are you there/));
  const text = home.heard().at(-1);
  assert.match(text, /\(you may have had this already\) the person: build the thing/);
  assert.match(text, /for your information/, 'what was not handed over yet waits');
});

test('handed over and given back: it waits as before, and comes once under the same id', async t => {
  const s = await pair(t);
  s.desk.refuses = 'not now';
  const target = await s.desk.start();
  await s.home.peers.call(s.key, 'send', { to: `${target}@${s.desk.self}`, message: 'look when you can', expect_reply: false });
  await s.home.peers.call(s.key, 'send', { to: `${target}@${s.desk.self}`, message: 'and this', expect_reply: false });
  await until(() => shown(s.desk).length === 2);
  const delivery = { id: 'peer-x', text: 'look when you can', items: [{ kind: 'note', id: shown(s.desk)[0].id }] }, states = () => shown(s.desk).map(({ state }) => state);
  s.desk.peers.post.given(target, delivery);
  assert.deepEqual(states(), ['arrived', 'given']);
  s.desk.peers.post.failed(delivery, false);
  assert.deepEqual(states(), ['arrived', 'arrived']);
  assert.equal(new Set(shown(s.desk).map(({ id }) => id)).size, 2);
  const desk = await s.desk.crash(); desk.link(s.phone);
  await desk.peers.rouse(target, desk.dataRoot, { ctx: { spent: 0 }, text: 'go on' });
  await until(() => times(desk, /go on/));
  const text = desk.heard().join('\n');
  assert.equal(text.split('look when you can').length, 2);
  assert.equal(text.split('and this').length, 2);
  await until(() => shown(s.home).every(({ state }) => state === 'taken'), 'the sender to see that both were read');
});

// ── files ────────────────────────────────────────────────────────────────────

test('files go along with what is kept, both ways; once their host has restarted they are said to be missing', async t => {
  const s = await pair(t, { desk: async ({ text, call }) => {
    const [, path] = /- File: .*: "(.*)"$/m.exec(text);
    const id = /(a\d+) from/.exec(text)[1], back = join(s.desk.dataRoot, '..', `back-${id}-${process.pid}.txt`);
    await writeFile(back, `checked ${await readFile(path, 'utf8')}`);
    t.after(() => rm(back, { force: true }));
    await call('send', { reply_to: id, message: 'here it is', files: [back] });
    return 'sent';
  } });
  const dir = await tmp(t), file = join(dir, 'one.txt');
  await writeFile(file, 'real bytes');
  await s.ask('look at this', { files: [file] }); s.rest();
  await until(() => times(s.home, /here it is/));
  assert.equal(await readFile(/- File: .*: "(.*)"$/m.exec(s.home.heard().at(-1))[1], 'utf8'), 'checked real bytes');

  s.desk.cut();
  await s.ask('and this', { files: [file] }); s.rest();
  const home = await s.home.crash();
  home.link(s.phone); s.desk.link(s.phone);
  await until(() => times(home, /could not answer a2: the host restarted before its files were there/));
  assert.equal(times(s.desk, /and this/), 0);
});

// ── over the line ────────────────────────────────────────────────────────────

const MINUTE = 60_000, DAY = 24 * 60 * MINUTE;
const tmp = async t => { const dir = await mkdtemp(join(tmpdir(), 'hive-post-')); t.after(() => rm(dir, { recursive: true, force: true })); return dir; };

/** Two hosts with a clock that is moved by hand. `line(from, frame)` may drop a frame. */
async function slow(t, { play = () => 'the answer', line = () => true, old = [] } = {}) {
  const clock = clockAt(), phone = new Node('phone'), s = { clock, phone, line, sent: [] };
  s.join = host => {
    const post = host.node.send.bind(host.node);
    host.node.send = (to, body) => { s.sent.push([host.name, body]); return s.line(host.name, body) ? post(to, body) : undefined; };
    host.cut = join2(phone, host.node);
    return host;
  };
  s.start = async (name, agents, dataRoot, run = 1) => Object.assign(await stage(t, agents, name === 'home' ? () => 'PASS' : play, dataRoot, `${name}-${run}`, old.includes(name) ? undefined : { clock }), { name });
  s.home = s.join(await s.start('home', ['claude'])); s.desk = s.join(await s.start('desk', ['codex']));
  s.knows = () => until(() => s.home.rooms.others.agents().length && s.desk.rooms.others.agents().length);
  await s.knows();
  s.key = await s.home.open('claude');
  s.ask = (message, more) => s.home.peers.call(s.key, 'send', { to: `codex@${s.desk.rooms.self}`, message, ...more });
  s.rest = (host = s.home) => { host.peers.ended(s.key); host.peers.rested(s.key); };
  s.heard = host => [...host.sessions.values()].flatMap(({ heard }) => heard);
  s.again = async (host, name, agents) => {
    host.cut(); host.peers.post.dispose(); host.rooms.others.dispose(); await host.rooms.dispose();
    return s.join(await s.start(name, agents, host.dataRoot, 2));
  };
  return s;
}
const count = (list, pattern) => list.filter(text => pattern.test(text)).length;

test('kept over there, its receipt lost, the sender restarted and sends again days later: done once', async t => {
  const { gate, play } = hold(), s = await slow(t, { play });
  s.line = (from, body) => !body.posted;
  s.desk.cut();
  await s.ask('only once'); s.rest();
  s.desk.cut = join2(s.phone, s.desk.node);
  await until(() => count(s.heard(s.desk), /only once/));
  await until(() => s.sent.some(([, body]) => body.posted));
  await s.clock.by(2 * DAY);
  const before = s.sent.filter(([from, body]) => from === 'home' && body.ask).length;
  assert(before > 1, 'it was sent again meanwhile');
  const home = await s.again(s.home, 'home', ['claude']);
  await until(() => s.sent.filter(([from, body]) => from === 'home' && body.ask).length > before, 'the restarted sender to send it again');
  gate.resolve();
  await until(() => count(s.heard(home), /the answer/));
  const answers = () => s.sent.filter(([from, body]) => from === 'desk' && body.answer).length, once = answers();
  await s.clock.by(5 * MINUTE);
  assert(answers() > once, 'the answer came again too');
  s.line = () => true;
  await s.clock.by(5 * MINUTE);
  await s.desk.settle(); await home.settle();
  assert.equal(count(s.heard(s.desk), /only once/), 1);
  assert.equal(count([...s.heard(s.home), ...s.heard(home)], /the answer/), 1, 'and answered once');
});

test('switched off for longer than the other side remembers: what was not confirmed is not sent again', async t => {
  const s = await slow(t);
  s.line = (from, body) => !body.posted && !body.became && !body.answer;
  await s.ask('long ago'); s.rest();
  await until(() => count(s.heard(s.desk), /long ago/));
  s.home.cut(); s.home.peers.post.dispose(); s.home.rooms.others.dispose(); await s.home.rooms.dispose();
  await s.clock.by(20 * DAY);
  s.line = () => true;
  const home = s.join(await s.start('home', ['claude'], s.home.dataRoot, 2));
  await until(() => count(s.heard(home), /could not answer a1/));
  await s.clock.by(5 * MINUTE); await s.desk.settle();
  assert.equal(count(s.heard(s.desk), /long ago/), 1);
});

test('the relay may start again too', async t => {
  const s = await slow(t);
  s.home.cut(); s.desk.cut();
  await s.ask('through another phone'); s.rest();
  const phone = new Node('phone');
  join2(phone, s.home.node); join2(phone, s.desk.node);
  await until(() => count(s.heard(s.home), /the answer/));
  assert.equal(count(s.heard(s.desk), /through another phone/), 1);
});

test('a long question and a long answer go whole, also when the one who sent it has started again', async t => {
  const long = `start${'中'.repeat(15_000)}end`, answer = `first line\n${'x'.repeat(30_000)}last`;
  const s = await slow(t, { play: ({ text }) => (text.includes(long) ? answer : 'cut') });
  s.desk.cut();
  await s.ask(long); s.rest();
  const home = await s.again(s.home, 'home', ['claude']);
  s.desk.cut = join2(s.phone, s.desk.node);
  await until(() => count(s.heard(home), /first line/));
  assert.equal(await home.peers.call(s.key, 'read', { from: 'a1' }), answer);
});

test('nobody there for three days: it expires, and the sender learns why', async t => {
  const s = await slow(t);
  s.desk.cut();
  await until(() => !s.home.rooms.others.reaches(s.desk.rooms.self));
  await s.ask('too late');
  await s.ask('a word', { expect_reply: false });
  assert.equal(stateOf(s.home), 'stored');
  s.rest();
  await s.clock.by(3 * DAY - 2 * MINUTE);
  assert.equal(count(s.heard(s.home), /could not/), 0);
  await s.clock.by(4 * MINUTE);
  await until(() => count(s.heard(s.home), /could not answer a1: .* could not be reached for 3 days/));
  await until(() => count(s.heard(s.home), /was not delivered[^]*a word/) || s.home.peers.expects(s.key) === false);
  assert.equal(stateOf(s.home), 'expired');
  s.desk.cut = join2(s.phone, s.desk.node);
  await s.desk.settle();
  assert.equal(count(s.heard(s.desk), /too late/), 0);
});

test('a question taken back while it is out of reach is not asked any more', async t => {
  const s = await slow(t);
  s.desk.cut();
  await until(() => !s.home.rooms.others.reaches(s.desk.rooms.self));
  await s.ask('never mind'); await s.ask('this one');
  await s.home.peers.call(s.key, 'send', { cancel: 'a1' });
  s.desk.cut = join2(s.phone, s.desk.node);
  await until(() => count(s.heard(s.desk), /this one/));
  await s.desk.settle();
  assert.equal(count(s.heard(s.desk), /never mind/), 0);
});

test('while it waits, the asker is told where its question is', async t => {
  const s = await slow(t);
  s.desk.cut();
  await until(() => !s.home.rooms.others.reaches(s.desk.rooms.self));
  await s.ask('hello');
  assert.match(await s.home.peers.call(s.key, 'wait', { seconds: 1 }), /a1 \(.*kept here until .* can be reached again\)/);
});

for (const old of [['home'], ['desk']]) test(`an older ${old[0] === 'home' ? 'sender' : 'receiver'} is spoken to as before`, async t => {
  const s = await slow(t, { old });
  await s.ask('old ways'); s.rest();
  await until(() => count(s.heard(s.home), /the answer/));
  assert.equal(count(s.heard(s.desk), /old ways/), 1);
  assert(!s.sent.some(([, body]) => body.post || body.posted || body.became), JSON.stringify(s.sent));
});

test('an older host that was asked before this one restarted: whoever asked learns that it is over', async t => {
  const gate = Promise.withResolvers(), s = await slow(t, { old: ['desk'], play: () => gate.promise });
  await s.ask('old and slow'); s.rest();
  await until(() => count(s.heard(s.desk), /old and slow/));
  const home = await s.again(s.home, 'home', ['claude']);
  await until(() => count(s.heard(home), /could not answer a1: this host restarted, and the other one is too old/));
  gate.resolve('late'); await s.desk.settle();
  assert.equal(count(s.heard(home), /late/), 0);
});

test('the conversation that asked is gone: that is said and kept, not dropped', async t => {
  const gate = Promise.withResolvers(), s = await slow(t, { play: () => gate.promise });
  await s.ask('for nobody'); s.rest();
  await until(() => count(s.heard(s.desk), /for nobody/));
  const home = await s.again(s.home, 'home', ['claude']);
  home.forgotten.add(s.key);
  await until(() => home.rooms.others.agents().length); gate.resolve('the answer');
  await until(() => home.peers.post && shown(home).some(({ state }) => state === 'answered'));
  await s.clock.by(MINUTE);
  const row = shown(home).findLast(({ kind }) => kind === 'ask');
  assert.equal(row.state, 'failed');
  assert.match(row.why, /ended as answered, but that could not be brought back/);
});

test('on one host: what waits for a busy session and an answer nobody had yet are there after a restart', async t => {
  const dataRoot = await tmp(t), heard = [];
  const play = ({ agent, text }) => { heard.push([agent, text]); return agent === 'codex' ? 'local answer' : 'PASS'; };
  let s = await stage(t, ['claude', 'codex'], play, dataRoot, 'one', {});
  const me = await s.open('claude'), you = await s.open('codex');
  s.peers.started(you);
  await s.peers.call(me, 'send', { to: you, message: 'asked here' });
  await s.peers.call(me, 'send', { to: you, message: 'and a note', expect_reply: false });
  s.peers.post.dispose(); s.rooms.others.dispose(); await s.rooms.dispose();
  s = await stage(t, ['claude', 'codex'], play, dataRoot, 'two', {});
  await until(() => heard.some(([agent, text]) => agent === 'claude' && /local answer/.test(text)));
  assert.equal(heard.filter(([, text]) => /asked here/.test(text)).length, 1);
  assert.equal(heard.filter(([, text]) => /and a note/.test(text)).length, 1);
  assert.match(await s.peers.call(me, 'send', { to: you, message: 'next' }), /^a2 /, 'numbers are not used twice');
});

test('another host that names a conversation does not get it opened by that', async t => {
  const s = await slow(t), gate = Promise.withResolvers();
  s.desk.peers.folder = () => gate.promise;
  await s.ask('let me in', { to: `codex/private@${s.desk.rooms.self}` });
  await until(() => stateOf(s.desk) === 'arrived');
  assert.equal(s.desk.peers.post.holds('codex/private'), false);
  gate.resolve('/work');
});

// ── the file ─────────────────────────────────────────────────────────────────

test('nothing of the words stays once it is over, and only the host can read the file', async t => {
  const s = await slow(t, { play: () => 'secret answer' });
  await s.ask('secret question'); s.rest();
  await until(() => count(s.heard(s.home), /secret answer/));
  await s.clock.by(2 * MINUTE);
  for (const host of [s.home, s.desk]) {
    const file = join(host.dataRoot, 'hive', 'post.jsonl'), text = await readFile(file, 'utf8');
    assert.doesNotMatch(text, /secret/, host.name);
    assert.match(text, /"state":"answered"/);
    if (process.platform !== 'win32') { assert.equal((await stat(file)).mode & 0o777, 0o600); assert.equal((await stat(join(host.dataRoot, 'hive'))).mode & 0o777, 0o700); }
  }
  await s.clock.by(9 * DAY);
  assert.doesNotMatch(await readFile(join(s.desk.dataRoot, 'hive', 'post.jsonl'), 'utf8'), /"state"/, 'in the end nothing is');
});

test('a last line that was cut off, or a damaged one, costs that line and no more', async t => {
  const dir = await tmp(t), file = join(dir, 'hive', 'post.jsonl'), warned = [];
  const one = new PostFile(file); one.set('a', 1); one.set('b', { text: '中文' });
  await appendFile(file, 'not json\n{"k":"c","v":{"te');
  const two = new PostFile(file, { warn: line => warned.push(line) });
  assert.deepEqual([...two.values], [['a', 1], ['b', { text: '中文' }]]);
  assert.equal(warned.length, 1);
  assert.doesNotMatch(warned[0], /not json/);
  two.set('d', 4);
  assert.deepEqual([...new PostFile(file).values.keys()], ['a', 'b', 'd'], 'the next one is not written onto the half line');
});

test('the file does not grow with what is over', async t => {
  const file = join(await tmp(t), 'post.jsonl'), kept = new PostFile(file);
  for (let n = 0; n < 2000; n++) { kept.set(`t/${n}`, 'x'.repeat(2000)); kept.set(`m/${n % 10}`, n); kept.set(`t/${n}`, undefined); }
  assert((await stat(file)).size < 1.1 * 1024 * 1024);
  assert.equal(new PostFile(file).values.size, 10);
});

test('a file that cannot be read is left alone, and the host works without it', async t => {
  const dir = await tmp(t), file = join(dir, 'post.jsonl'), warned = [];
  await mkdir(file);
  const kept = new PostFile(file, { warn: line => warned.push(line) });
  kept.set('a', 1);
  assert.equal(kept.values.get('a'), 1);
  assert.equal(warned.length, 1);
});
