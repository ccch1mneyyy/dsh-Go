// Agents on two hosts that only know each other through a phone linked to both.
import assert from 'node:assert/strict';
import { rm } from 'node:fs/promises';
import { test } from 'node:test';
import { Node } from '../agent-host/lib/hive/node.js';
import { idOf, offered, stage, tick } from './fixtures/room-stage.mjs';

/** Two nodes with a line between them; the returned function cuts it. */
function join(a, b) {
  let up = true;
  const over = other => frame => { const text = JSON.stringify(frame); setImmediate(() => up && other().receive(JSON.parse(text))); };
  const here = a.link(b.id, over(() => there)), there = b.link(a.id, over(() => here));
  return () => { up = false; here.down(); there.down(); };
}

/** `play` gets `host` too. */
async function two(t, play, agents = [['claude', 'dsh'], ['codex']]) {
  const phone = new Node('phone');
  const [home, desk] = await Promise.all(agents.map((list, n) => stage(t, list, turn => play({ ...turn, host: ['home', 'desk'][n] }), undefined, ['n-home', 'n-desk'][n])));
  const cut = [join(phone, home.node), join(phone, desk.node)];
  const settle = async () => { for (let quiet = 0; quiet < 80;) { await tick(); quiet = home.running() || desk.running() ? 0 : quiet + 1; } };
  const known = async () => { for (let n = 0; n < 400 && !(home.rooms.others.agents().length && desk.rooms.others.agents().length); n++) await new Promise(r => setTimeout(r, 5)); };
  await known();
  return { phone, home, desk, cut, settle, known, again: n => { cut[n] = join(phone, [home, desk][n].node); } };
}

test('an agent asks one on another host, which asks back; the budget goes along and the rest comes back', async t => {
  const heard = [];
  const s = await two(t, async ({ host, agent, text, call }) => {
    if (host === 'desk') {
      heard.push(text);
      const [, id, back] = /^(a\d+) from CLAUDE on \S+ \((claude\/1@\w+)\)/.exec(text);
      await call('send', { to: back, message: 'which file?' });
      assert.match(await call('wait'), /CLAUDE on \S+ \(claude\/1@\w+\) answered a\d+:\n\nlogin\.js/);
      return `looked at login.js for ${id}`;
    }
    if (/which file/.test(text)) return 'login.js';
    const who = /- (codex@\w+): CODEX, on \S+: it has its own files/.exec(await call('peers'))[1];
    assert.match(await call('send', { to: who, message: 'look at the login' }), /a1 is with CODEX on \S+ \(codex@\w+\)/);
    let got = await call('wait');
    if (/which file/.test(got)) { const id = /\n(a\d+) from/.exec(got)[1]; await call('send', { reply_to: id, message: 'login.js' }); got = await call('wait'); }
    assert.match(got, /CODEX on \S+ \(codex\/1@\w+\) answered a1:\n\nlooked at login\.js/);
    await assert.rejects(call('read', { from: who }), /on another device; ask it/);
    return `told: ${got.split('\n').at(-1)}`;
  });
  const claude = s.home.open('claude');
  await s.home.talk(await claude, 'go'); await s.settle();
  assert.equal(heard.length, 1, s.home.sessions.get('claude/1').said.join());
  assert.match(s.home.sessions.get('claude/1').said.at(-1), /looked at login/);
  // Each host tells what was said on it, once, under the same name.
  const talk = host => [...host.node.feed('talk').entries.values()].map(([, { from, kind, ask }]) => [from.split('@')[0], kind, ask.split('@')[0]]);
  assert.deepEqual(talk(s.home).map(([, kind]) => kind).sort(), ['answer', 'ask']);
  assert.deepEqual(talk(s.desk).map(([, kind]) => kind).sort(), ['answer', 'ask']);
});

test('a room over two hosts: who is free gets the next task wherever it is, and everybody sees the same room', async t => {
  const did = [];
  const s = await two(t, async ({ host, agent, text, call }) => {
    if (/opened a room/.test(text)) {
      assert.match(text, /codex and dsh will be woken/);
      const view = await call('work', { add: [{ title: 'one', details: 'only a.js' }, { title: 'two', details: 'only b.js' }, { title: 'three', details: 'only c.js' }] });
      await call('work', { take: idOf(view, 'one') }); await tick(); await tick();
      await call('work', { done: 'one is in' });
      return 'split in three';
    }
    if (/Every task in/.test(text)) return 'all three are in';
    const id = offered(text); if (!id) return 'PASS';
    if (host === 'desk') assert.match(text, /on \S+\).*has its own files/);
    if (/"(two|three)"\. Take/.test(text)) assert.match(text, /\n  only [bc]\.js/);
    await call('work', { take: id }); did.push(host);
    return (await call('work', { done: `${agent} did it` })) && 'ok';
  });
  const codex = s.home.rooms.others.agents()[0].id;
  const id = await s.home.rooms.open({ agents: ['claude', codex, 'dsh'], cwd: '/work', text: 'three things' }); await s.settle();
  assert.deepEqual(did.sort(), ['desk', 'home']);
  assert.deepEqual(s.home.tasks(id), s.desk.tasks(id));
  assert(s.home.tasks(id).every(line => /done/.test(line)), s.home.tasks(id).join());
  assert.deepEqual(s.home.said(id), s.desk.said(id));
  assert.equal(s.home.said(id).filter(line => /all three/.test(line)).length, 1);

  // What the person says on one host reaches a member on the other.
  await s.home.rooms.say({ room: id, to: 'codex', text: 'thanks' }); await s.settle();
  assert.match([...s.desk.sessions.values()][0].heard.at(-1), /The person says to you[^]*thanks/);
  await s.desk.rooms.add({ room: id, title: 'four', to: 'claude' }); await s.settle();
  assert.match(s.home.tasks(id).at(-1), /four done claude/);
});

test('a host that goes away is followed by the next; what both did meanwhile comes together', async t => {
  const s = await two(t, async ({ text, call, agent }) => {
    if (/opened a room/.test(text)) { await call('work', { add: [{ title: 'one' }, { title: 'two' }] }); return 'two things'; }
    const id = offered(text);
    if (id) { await call('work', { take: id }); await call('work', { done: agent }); }
    return 'PASS';
  }, [['claude'], ['codex']]);
  const codex = s.home.rooms.others.agents()[0].id;
  const id = await s.home.rooms.open({ agents: ['claude', codex], cwd: '/work', text: 'go' }); await s.settle();
  s.cut[0]();
  await s.settle();
  await s.desk.rooms.add({ room: id, title: 'while away' }); await s.settle();
  assert.match(s.desk.tasks(id).at(-1), /while away done codex/, 'the desk gives out what is free by itself');
  await s.home.rooms.add({ room: id, title: 'at home' }); await s.settle();
  assert.match(s.home.tasks(id).at(-1), /at home done claude/);
  s.again(0); await new Promise(r => setTimeout(r, 50)); await s.settle();
  assert.deepEqual(s.home.tasks(id).sort(), s.desk.tasks(id).sort());
  assert.equal(s.home.tasks(id).length, 4);
});

test('two take the same task out of reach of each other: one keeps it, the other is told to leave it', async t => {
  const told = []; let hold;
  const gate = new Promise(resolve => { hold = resolve; });
  const s = await two(t, async ({ text, call, agent }) => {
    if (/opened a room/.test(text)) { await call('work', { add: [{ title: 'one' }] }); return 'one thing'; }
    if (/Leave it as it is/.test(text)) { told.push(`${agent} ${/is (now with|done, by) (\w+)/.exec(text)[2]}`); return 'PASS'; }
    if (/take it now/.test(text)) { await call('work', { take: idOf(await call('work', {}), 'one') }); await gate; return 'PASS'; }
    return 'PASS';
  }, [['claude'], ['codex']]);
  const codex = s.home.rooms.others.agents()[0].id;
  const id = await s.home.rooms.open({ agents: ['claude', codex], cwd: '/work', text: 'go' });
  for (let n = 0; n < 60; n++) await tick();
  s.cut[0](); await tick();
  await s.home.rooms.say({ room: id, to: 'claude', text: 'take it now' }); await s.desk.rooms.say({ room: id, to: 'codex', text: 'take it now' });
  for (let n = 0; n < 60; n++) await tick();
  s.again(0); await new Promise(r => setTimeout(r, 60)); hold(); await s.settle();
  assert.equal(told.length, 1, told.join());
  const [a] = s.home.room(id).board().values(), [b] = s.desk.room(id).board().values();
  assert.equal(a.rev, b.rev);
});

test('a host that comes back as another has forgotten what it was asked', async t => {
  const s = await two(t, async ({ host, call, text }) => {
    if (host === 'desk') { await new Promise(resolve => setTimeout(resolve, 60)); return 'too late'; }
    if (/could not answer/.test(text)) return `heard: ${text}`;
    await call('send', { to: /- (codex@\w+):/.exec(await call('peers'))[1], message: 'anything' });
    return 'asked';
  }, [['claude'], ['codex']]);
  await s.home.talk(await s.home.open('claude'), 'go');
  s.cut[1]();
  // The same host in another run: another node with the same id of its own.
  const again = await stage(t, ['codex'], async () => 'PASS', s.desk.dataRoot, 'n-desk-2');
  join(s.phone, again.node);
  await new Promise(r => setTimeout(r, 400)); await s.settle();
  assert.match(s.home.sessions.get('claude/1').said.at(-1), /heard: CODEX[^]* could not answer a1: \S+ is out of reach/);
});

test('at random, over a line that comes and goes: nothing stays in idle hands, and in the end all see the same', async t => {
  const total = { rooms: 0, tasks: 0, cuts: 0, turns: 0, left: 0 };
  for (let seed = 1; seed <= Number(process.env.RUNS ?? 20); seed++) {
    let x = seed * 2654435761 % 2147483647 || 1; const r = () => (x = (x * 48271) % 2147483647) / 2147483647, int = n => Math.floor(r() * n);
    const careless = r() * .4; let up = [true, true], steady = false;
    const toggle = n => { if (up[n]) s.cut[n](); else s.again(n); up[n] = !up[n]; total.cuts++; };
    const s = await two(undefined, async ({ text, call }) => {
      const mine = view => /- (t\w+) "[^"]*": yours/.exec(view)?.[1];
      if (/opened a room/.test(text)) await call('work', { add: Array.from({ length: 2 + int(5) }, (_, i) => ({ title: `job ${i}`, needs: i && r() < .4 ? [`job ${int(i)}`] : [] })) });
      if (r() < careless / 3) throw new Error('out of credit');
      if (/Leave it as it is/.test(text)) total.left++;
      for (let i = 0; i < 3; i++) {
        let view = await call('work', {}), held = mine(view);
        const free = /- (t\w+) "[^"]*": free(?: \(|\n|$)/m.exec(view)?.[1];
        if (!held && free) { view = await call('work', { take: free }).catch(() => ''); held = mine(view); }
        if (!held) break;
        for (let n = int(6); n > 0; n--) await tick();
        if (r() < .2 && !steady) toggle(int(2));
        if (r() < careless) return 'walks away';
        if (r() < .15) await call('send', { to: `room/${id}/${r() < .5 ? 'codex' : 'claude'}`, message: 'a question' }).catch(() => {});
        await call('work', { done: 'did it' }).catch(() => {}); // it may be another's by now
      }
      return 'PASS';
    });
    let id = '';
    const codex = s.home.rooms.others.agents()[0].id;
    id = await s.home.rooms.open({ agents: ['claude', codex, 'dsh'], cwd: '/work', text: `job ${seed}` });
    for (let round = 0; ; round++) {
      await s.settle();
      steady = true;
      for (const n of [0, 1]) if (!up[n]) toggle(n);
      for (let n = 0; n < 8; n++) { await new Promise(resolve => setTimeout(resolve, 2)); await s.settle(); }
      for (const host of [s.home, s.desk]) {
        assert([...host.sessions.values()].every(session => !session.busy));
        if (!host.room(id).paused) for (const task of host.room(id).board().values()) assert.notEqual(task.state, 'doing', `seed ${seed}: ${task.id} is in idle hands (${task.who})`);
      }
      assert.deepEqual([...s.home.room(id).records.keys()].sort(), [...s.desk.room(id).records.keys()].sort(), `seed ${seed}: the two know the same`);
      if ([...s.home.room(id).board().values()].every(task => task.state === 'done')) break;
      assert(round < 60, `seed ${seed}: never done`);
      steady = false;
      await [s.home, s.desk][int(2)].rooms.say({ room: id, text: 'go on' });
    }
    total.rooms++; total.tasks += s.home.room(id).board().size;
    for (const host of [s.home, s.desk]) { total.turns += [...host.sessions.values()].reduce((n, each) => n + each.turns, 0); host.rooms.others.dispose(); await host.rooms.dispose(); await rm(host.dataRoot, { recursive: true, force: true }); }
  }
  t.diagnostic(JSON.stringify(total));
});
