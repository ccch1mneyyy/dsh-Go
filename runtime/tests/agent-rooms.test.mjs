// Agents on one host doing a job together in a room: by hand, across a restart, then at random.
import assert from 'node:assert/strict';
import { appendFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { test } from 'node:test';
import { KINDS } from '../agent-host/lib/agents/room-names.js';
import { idOf, offered, stage, tick } from './fixtures/room-stage.mjs';

test('a person opens a room: one splits the job, the others are woken for the rest, the first sums up', async t => {
  const order = [];
  const s = await stage(t, ['claude', 'codex', 'dsh'], async ({ agent, text, call }) => {
    if (/opened a room/.test(text)) {
      assert.match(text, /fix the login/); assert.match(text, /codex and dsh will be woken/);
      const view = await call('work', { add: [{ title: 'find it', steps: ['read', 'try'] }, { title: 'lock it', needs: ['find it'] }, { title: 'timeouts' }] });
      await call('work', { take: idOf(view, 'find it') });
      assert.match(await call('work', { step: 1 }), /"find it": yours, 1 of 2 steps \(next: try\)/);
      await tick(); await tick();
      await call('work', { done: 'two requests on a double tap\nand more about it' });
      return 'Split in three; the first part is done.';
    }
    if (/Every task in/.test(text)) { order.push(`sum ${agent}`); return 'Login fixed: one request, however often it is tapped.'; }
    const id = offered(text); order.push(`${agent} ${/"([^"]+)"\. Take it/.exec(text)[1]}`);
    if (/lock it/.test(order.at(-1))) assert.match(text, /"find it": done by claude: two requests on a double tap\n/);
    assert.match(await call('work', { take: id }), new RegExp(`${id} is yours`));
    await assert.rejects(call('work', { take: id }), /finish or drop/);
    return (await call('work', { done: `${agent} did it` })) && 'ok';
  });
  const id = await s.rooms.open({ title: '', agents: ['claude', 'codex', 'dsh'], cwd: '/work', text: 'fix the login\nso that it sends once' });
  await s.settle();
  assert.equal(s.room(id).about.title, 'fix the login');
  assert.deepEqual(s.tasks(id).map(line => line.split('\n')[0]), ['find it done claude two requests on a double tap', `lock it done ${order.find(o => o.endsWith('lock it')).split(' ')[0]} ${order.find(o => o.endsWith('lock it')).split(' ')[0]} did it`, `timeouts done ${order.find(o => o.endsWith('timeouts')).split(' ')[0]} ${order.find(o => o.endsWith('timeouts')).split(' ')[0]} did it`]);
  assert.deepEqual(order.filter(o => o.startsWith('sum')), ['sum claude']);
  assert.deepEqual(s.said(id), ['you: fix the login\nso that it sends once', 'claude: Split in three; the first part is done.', 'claude: Login fixed: one request, however often it is tapped.']);
});

test('who walks away is reminded once, then another gets it; a question waits for the person', async t => {
  const s = await stage(t, ['a', 'b'], async ({ agent, text, call }) => {
    if (/opened a room/.test(text)) { await call('work', { add: { title: 'the job', steps: ['x'] } }); await call('work', { take: idOf(await call('work', {}), 'the job') }); return 'on it'; }
    if (/You still have/.test(text)) return 'forgot again';
    if (offered(text)) { assert.equal(agent, 'b'); await call('work', { take: offered(text) }); return (await call('work', { ask: 'which key?', options: ['old', 'new'] })) && 'asked'; }
    if (/The answer: new/.test(text)) { assert.match(text, /"the job": yours, 0 of 1 steps \(next: x\)\. The person answered: new/); await call('work', { done: 'with the new key' }); return 'PASS'; }
    return 'PASS';
  });
  const id = await s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'do it' });
  await s.settle();
  assert.equal(s.sessions.get('a/1').turns, 2, 'once to split, once reminded');
  assert(s.sessions.get('a/1').heard[1].startsWith('You still have'));
  const [task] = s.room(id).board().values();
  assert.deepEqual([task.state, task.who, task.question, task.options], ['need', 'b', 'which key?', ['old', 'new']]);
  await s.rooms.answer({ room: id, task: task.id, text: 'new' }); await s.settle();
  assert.deepEqual(s.tasks(id), ['the job done b with the new key']);
  assert.deepEqual(s.said(id), ['you: do it', 'a: on it', 'you: new'], 'PASS is not repeated to people');
  await assert.rejects(s.rooms.answer({ room: id, task: task.id, text: 'old' }), /already decided/);
});

test('an agent opens a room itself; what they ask each other there is heard there, the rest in talk', async t => {
  const s = await stage(t, ['dsh', 'codex'], async ({ agent, text, call }) => {
    if (/together/.test(text)) {
      const view = await call('work', { title: 'both', with: ['codex'] }), room = /(room\/\w+) "both"/.exec(view)[1];
      assert.match(view, /You are dsh "(\w+)"\. Also here: codex "(?!\1)\w+", the person\. The names in quotes/);
      await call('send', { to: room, message: 'hello all' });
      await call('send', { to: `${room}/codex`, message: 'which branch?' });
      assert.match(await call('wait'), /answered a\d+:\n\nmain/);
      await assert.rejects(call('send', { to: `${room}/nobody`, message: 'x' }), /has no nobody; there are dsh, codex/);
      return 'done';
    }
    if (/alone/.test(text)) { await call('send', { to: 'codex', message: 'a word', expect_reply: false }); return 'told'; }
    assert.equal(agent, 'codex');
    return 'main';
  });
  await s.person('dsh', 'together'); await s.settle();
  const [id] = nodeRooms(s);
  assert.deepEqual(s.said(id), ['dsh: hello all', 'dsh: which branch?', 'codex: main']);
  assert.deepEqual(s.room(id).all().filter(r => r.kind).map(({ kind, to }) => [kind, ...to]), [['ask', 'codex'], ['answer', 'dsh']]);
  await s.person('dsh', 'alone'); await s.settle();
  assert.equal(nodeRooms(s).length, 1);
});
const nodeRooms = s => [...s.rooms.feedOf('hive').entries.values()].flatMap(([, body]) => (body.room ? [body.room] : []));

test('stopping holds everybody until the person speaks; a restart keeps the room and its sessions', async t => {
  let stop;
  const play = async ({ text, call }) => {
    if (/opened a room/.test(text)) { await call('work', { add: [{ title: 'one' }, { title: 'two' }] }); await call('work', { take: idOf(await call('work', {}), 'one') }); await stop(); await call('work', {}); return 'never said'; }
    if (/go on/.test(text)) { const held = /- (t\w+) "one": yours/.exec(text); if (held) await call('work', { done: 'one is done' }); return 'PASS'; }
    if (offered(text)) { await call('work', { take: offered(text) }); await call('work', { done: 'taken' }); return ''; }
    return 'all good';
  };
  const s = await stage(undefined, ['a', 'b'], play); let id;
  stop = async () => { await s.rooms.stop({ room: id }); };
  const opening = s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'two things' }); id = await opening;
  await s.settle();
  assert(s.room(id).paused);
  const before = s.tasks(id);
  assert.deepEqual(before, ['one doing a', 'two open']);
  await s.rooms.dispose();

  const again = await stage(t, ['a', 'b'], play, s.dataRoot);
  await again.settle();
  assert.deepEqual(again.tasks(id), before);
  assert.equal(again.sessions.size, 0, 'nothing runs before somebody speaks');
  await again.rooms.say({ room: id, text: 'go on' }); await again.settle();
  assert(again.sessions.get('a/1').resumed, 'it goes on in the session it had');
  assert.deepEqual(again.tasks(id).map(line => line.replace(/ [ab] taken/, '')), ['one done a one is done', 'two done']);
  assert(!again.room(id).paused);
});

test('what an agent told the room reaches a member with the next thing that does, and a member can read back', async t => {
  const s = await stage(t, ['a', 'b', 'c'], async ({ agent, text, call }) => {
    if (agent === 'b' && /tell them/.test(text)) {
      const [room] = /room\/\w+/.exec(text);
      assert.match(await call('send', { to: room, message: 'the plan is blue' }), /It wakes nobody/);
      await call('send', { to: `${room}/a`, message: 'did you see it?' });
      return `a says: ${/answered a\d+:\n\n(.*)/.exec(await call('wait'))[1]}`;
    }
    return /did you see it/.test(text) ? 'yes' : 'PASS';
  });
  const id = await s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'go' }); await s.settle();
  await s.rooms.say({ room: id, to: 'b', text: 'tell them' }); await s.settle();
  const asked = s.sessions.get('a/1').heard.find(text => /did you see it/.test(text));
  assert.match(asked, new RegExp(`Said in room/${id} since you last looked:\\n[^]*- b: the plan is blue`), 'an ask alone would come before what it is about');
  assert.deepEqual(s.said(id).slice(-3), ['b: the plan is blue', 'b: did you see it?', 'a: yes']);

  assert.match(await s.peers.call('a/1', 'read', { from: `room/${id}`, count: 10 }), /the person: go\n\n#\S+ the person to b: tell them\n\n#\S+ b: the plan is blue/);
  await assert.rejects(s.peers.call(await s.open('c'), 'read', { from: `room/${id}` }), /you are not in/);
});

test('those the person has start are woken at once: the first works out the parts, the rest read up', async t => {
  const heard = {};
  const s = await stage(t, ['a', 'b', 'c'], async ({ agent, text }) => { (heard[agent] ??= []).push(text); return 'PASS'; });
  await s.rooms.open({ agents: ['a', 'b', 'c'], first: ['c', 'a'], cwd: '/work', text: 'three things' }); await s.settle();
  assert.equal(heard.a.length, 1);
  assert.match(heard.a[0], /three things\n\nStart on it\..* b and c will be woken for the rest\. c starts on it with you /);
  assert.equal(heard.c.length, 1);
  assert.match(heard.c[0], /three things\n\na works out its parts and puts them on the list\. You start on it at the same time/);
  assert.equal(heard.b, undefined, 'who was not picked waits for a part');

  const alone = await stage(t, ['a', 'b'], async ({ agent, text }) => { (heard[`${agent}'`] ??= []).push(text); return 'PASS'; });
  await alone.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'one thing' }); await alone.settle();
  assert.match(heard["a'"][0], /Start on it\./);
  assert.equal(heard["b'"], undefined, 'with nobody named it is the first member alone');
});

test('each member has a name of its own, of one kind in a room, in the language the room is opened in', async t => {
  const s = await stage(t, ['a', 'b', 'c'], async () => 'PASS');
  const names = async text => [...s.room(await s.rooms.open({ agents: ['a', 'b', 'c'], cwd: '/work', text })).seats().values()].map(({ name }) => name);
  const first = await names('把登录重做一下'), second = await names('再查一遍超时'), third = await names('fix the login');
  const kindOf = (names, lang) => KINDS.findIndex(kind => names.every(name => kind[lang].includes(name)));
  for (const name of [...first, ...second]) assert.match(name, /^[\u3400-\u9fff]{2}$/);
  for (const name of third) assert.match(name, /^[A-Z][a-z]+$/);
  assert.equal(new Set([...first, ...second, ...third]).size, 9);
  assert(kindOf(first, 'zh') >= 0 && kindOf(second, 'zh') >= 0 && kindOf(third, 'en') >= 0, 'the names of a room are of one kind');
  assert.notEqual(kindOf(first, 'zh'), kindOf(second, 'zh'), 'and another room is of another kind');
  for (const lang of ['zh', 'en']) {
    const all = KINDS.flatMap(kind => kind[lang]);
    assert.equal(new Set(all).size, all.length, 'a name tells its kind');
  }
  await s.settle();
});

test('a seat keeps its session while that one sleeps, and says so when it is lost', async t => {
  const play = async ({ text, agent }) => (/says to you/.test(text) ? `${agent} here` : 'PASS');
  const s = await stage(undefined, ['a', 'b'], play);
  const id = await s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'wait for me' }); await s.settle();
  await s.rooms.say({ room: id, to: 'b', text: 'remember the blue door' }); await s.settle();
  await s.rooms.dispose();

  const again = await stage(t, ['a', 'b'], play, s.dataRoot);
  const here = async sessions => {
    let last;
    for (let n = 0; n < 100; n++) {
      last = [...again.node.feed('hive').entries.values()].map(([, body]) => body.here).findLast(Boolean)?.sessions.map(({ key, busy, room, seat }) => `${key} ${busy ? 'busy' : 'idle'} ${room === id ? seat : '-'}`);
      if (String(last) === String(sessions)) return;
      await new Promise(resolve => setTimeout(resolve, 20));
    }
    assert.deepEqual(last, sessions);
  };
  await here(['a/1 idle a', 'b/2 idle b']);
  assert.equal(again.sessions.size, 0, 'none of them was opened for it');

  again.forgotten.add('b/2');
  await again.rooms.say({ room: id, to: 'b', text: 'which door?' }); await again.settle();
  const [heard] = again.sessions.get('b/1').heard;
  assert.match(heard, /^The session you worked in here could not be opened again/);
  assert.match(heard, /New:\n- the person: wait for me\n- the person: remember the blue door$/, 'what the room knows is told again, and what it is woken with once');
  assert.deepEqual(again.room(id).all().filter(record => record.afresh).map(({ by }) => by), ['b']);
  assert.equal(again.said(id).at(-1), 'b: b here');
  await here(['b/1 idle b', 'a/1 idle a']);
});

test('a record the host was cut off in costs only itself', async t => {
  const play = async ({ text, agent }) => (/says to you/.test(text) ? `${agent} here` : 'PASS');
  const s = await stage(undefined, ['a', 'b'], play);
  const id = await s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'wait for me' }); await s.settle();
  await s.rooms.dispose();
  await appendFile(join(s.dataRoot, 'hive', 'rooms.jsonl'), `{"room":"${id}","record":{"id":"9`);

  const again = await stage(undefined, ['a', 'b'], play, s.dataRoot);
  await again.settle();
  await again.rooms.say({ room: id, to: 'b', text: 'you there?' }); await again.settle();
  const said = again.said(id);
  assert.deepEqual(said.slice(-2), ['you: you there?', 'b: b here']);
  await again.rooms.dispose();

  const third = await stage(t, ['a', 'b'], play, s.dataRoot);
  await third.settle();
  assert.deepEqual(third.said(id), said, 'what was said after it is all there');
});

test('its own to-do list is how far a task is; particulars go to whoever does it', async t => {
  const s = await stage(t, ['a', 'b'], async ({ key, agent, text, call }) => {
    if (/opened a room/.test(text)) { const view = await call('work', { add: [{ title: '购物车', details: 'src/cart.js\nonly that file' }, { title: '优惠券', details: 'src/coupon.js' }] }); assert.doesNotMatch(view, /src\//); return 'PASS'; }
    if (!offered(text)) return 'PASS';
    assert.match(text, /"购物车": free[^\n]*\n  src\/cart\.js\n  only that file|"优惠券": free[^\n]*\n  src\/coupon\.js/);
    assert.equal(/src\/cart/.test(text) && /src\/coupon/.test(text), false, agent);
    await call('work', { take: offered(text) });
    s.peers.planned(key, [{ content: '写代码', status: 'completed' }, { content: '写测试', status: 'in_progress' }]);
    s.peers.planned(key, [{ content: 'alone', status: 'completed' }]);
    const [task] = [...s.room(id).board().values()].filter(each => each.who === agent);
    assert.deepEqual([task.steps, task.step], [['写代码', '写测试'], 1]);
    await call('work', { drop: task.id });
    return 'PASS';
  });
  const id = await s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'two things' }); await s.settle();
  assert([...s.room(id).board().values()].every(task => task.state === 'open' && task.why === ''));
});

test('who waits for the others is told what to do instead', async t => {
  let told;
  const s = await stage(t, ['a', 'b'], async ({ agent, text, call }) => {
    if (/opened a room/.test(text)) {
      const view = await call('work', { add: [{ title: 'one' }, { title: 'two', for: 'a' }] });
      await call('work', { take: idOf(view, 'one') });
      told = await call('wait', {});
      assert.match(await call('work', { done: 'ok' }), /one is done|is done\. Take what is free, or end your turn/);
      await call('work', { take: idOf(view, 'two') }); await call('work', { done: 'ok' });
      told += await call('wait', {});
    }
    return agent === 'b' ? 'PASS' : 'done';
  });
  await s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'two things' }); await s.settle();
  assert.match(told, /"one" is still yours: if your part is finished, say so.*"two" is free to take after that.*Do not wait for the others.*still open\. Do not wait for the others/);
});

test('what everybody lets go by is given to one of them, once; after that it waits for the person', async t => {
  const given = [];
  const s = await stage(t, ['a', 'b'], async ({ agent, text, call }) => {
    if (/opened a room/.test(text)) await call('work', { add: [{ title: 'dull' }] });
    const task = /Nobody took (t\w+)/.exec(text)?.[1];
    if (task) { given.push(agent); await call('work', { drop: 'cannot' }); }
    return 'PASS';
  });
  const id = await s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'a dull thing' }); await s.settle();
  assert.deepEqual(given, ['a']);
  assert.deepEqual(s.tasks(id), ['dull open']);
  assert.equal([...s.room(id).board().values()][0].why, 'cannot');
});

test('all answer the same on their own, then the first puts it together; who cannot is no hindrance', async t => {
  let sum;
  const s = await stage(t, ['a', 'b', 'c'], async ({ agent, text, call }) => {
    if (/has an answer of their own/.test(text)) { sum = text; return 'We agree.'; }
    if (agent === 'c') throw new Error('out of credit');
    assert.match(text, /each on their own/); assert.match(text, /\n  is this safe\?/);
    await tick(); await tick();
    const view = await call('work', { done: `${agent} says yes\nbecause` });
    assert.doesNotMatch(view, new RegExp(`${agent === 'a' ? 'b' : 'a'} says yes`));
    return 'PASS';
  });
  const id = await s.rooms.open({ agents: ['a', 'b', 'c'], cwd: '/work', each: true, text: 'is this safe?' }); await s.settle();
  assert.match(sum, /## A\na says yes\nbecause\n\n## B\nb says yes\nbecause\n\n## C\nout of credit/);
  assert.deepEqual(s.said(id), ['you: is this safe?', 'a: We agree.']);
  assert.deepEqual([...s.sessions.values()].map(each => each.turns), [2, 1, 1]);
});

test('a member asked by its plain name is the one in the room', async t => {
  const s = await stage(t, ['a', 'b'], async ({ key, text, call }) => {
    if (/opened a room/.test(text)) {
      assert.match(await call('send', { to: 'b', message: 'fine?' }), /is with B \(b\/2\)/);
      return `b says ${(await call('wait')).split('\n').at(-1)}`;
    }
    return `yes, from ${key}`;
  });
  const id = await s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'ask b' }); await s.settle();
  assert.deepEqual([...s.sessions.keys()], ['a/1', 'b/2']);
  assert.match(s.said(id).at(-1), /a: b says yes, from b\/2/);
});

test('a refused permission stops nobody: it is told, and goes on', async t => {
  const s = await stage(t, ['a'], async ({ text, call }) => {
    if (/opened a room/.test(text)) { await call('work', { add: { title: 'job' } }); await call('work', { take: idOf(await call('work', {}), 'job') }); throw Object.assign(new Error('not allowed'), { outcome: 'refused' }); }
    assert.match(text, /^The person did not allow what you wanted to do\. .*You still have/);
    await call('work', { done: 'another way' }); return 'PASS';
  });
  const id = await s.rooms.open({ agents: ['a'], cwd: '/work', text: 'do it' }); await s.settle();
  assert(!s.room(id).paused);
  assert.deepEqual(s.tasks(id), ['job done a another way']);
});

test('who cannot go on says why, and the next one takes over', async t => {
  const s = await stage(t, ['mute', 'sick', 'b'], async ({ agent, text, call }) => {
    if (agent === 'sick') throw new Error('out of credit\nand a long trace');
    if (/opened a room/.test(text)) { assert.doesNotMatch(text, /will be woken/); await call('work', { add: { title: 'all of it' } }); await call('work', { take: idOf(await call('work', {}), 'all of it') }); await call('work', { done: 'b did it' }); }
    return 'done';
  });
  const id = await s.rooms.open({ agents: ['mute', 'sick', 'b'], cwd: '/work', text: 'do it' }); await s.settle();
  assert.deepEqual(s.room(id).all().filter(record => record.trouble).map(({ by, trouble }) => [by, trouble]), [['mute', 'no model is chosen'], ['sick', 'out of credit']]);
  assert.deepEqual(s.tasks(id), ['all of it done b b did it']);
});

test('a room that only makes work for itself stops and asks', async t => {
  const s = await stage(t, ['a', 'b'], async ({ text, call }) => {
    if (/opened a room/.test(text)) { await call('work', { add: { title: 'round' } }); return 'PASS'; }
    if (offered(text)) { await call('work', { take: offered(text) }); await call('work', { done: 'and another', add: { title: 'round' } }); }
    return 'PASS';
  });
  const id = await s.rooms.open({ agents: ['a', 'b'], cwd: '/work', text: 'never ending' }); await s.settle();
  assert(s.room(id).paused);
  assert.match(s.said(id).at(-1), /back and forth 60 times/);
  assert.equal([...s.sessions.values()].reduce((n, each) => n + each.turns, 0), 60);
});

test('a person gives work out, adds some, and speaks to one; nobody else is woken', async t => {
  const s = await stage(t, ['a', 'b', 'c'], async ({ text, call, agent }) => {
    const given = /gives you (t\w+)/.exec(text);
    if (given) { assert.equal(agent, 'c'); await call('work', { done: 'c did it' }); return ''; }
    if (/says to you/.test(text)) return `${agent} here`;
    if (offered(text)) { await call('work', { drop: 'not mine' }).catch(() => {}); return ''; }
    return 'PASS';
  });
  const id = await s.rooms.open({ agents: ['a', 'b', 'c'], cwd: '/work', text: 'wait for me' }); await s.settle();
  await s.rooms.say({ room: id, to: 'b', text: 'you there?' }); await s.settle();
  assert.deepEqual([...s.sessions.keys()], ['a/1', 'b/2']);
  assert.deepEqual(s.said(id).slice(1), ['you: you there?', 'b: b here']);
  await s.rooms.add({ room: id, title: 'a chore' }); await s.settle();
  const [task] = s.room(id).board().values();
  assert.deepEqual([task.state, ...[...s.sessions.values()].map(each => each.turns)], ['open', 4, 2, 1], 'offered to each once, given to one, then left free');
  await s.rooms.assign({ room: id, task: task.id, to: 'c' }); await s.settle();
  assert.deepEqual(s.tasks(id), ['a chore done c c did it']);
});

test('at random: no task is left in idle hands, and nothing runs on for ever', async () => {
  const total = { rooms: 0, tasks: 0, done: 0, freed: 0, asked: 0, paused: 0, turns: 0 };
  for (let seed = 1; seed <= Number(process.env.RUNS ?? 150); seed++) {
    let x = seed * 2654435761 % 2147483647 || 1; const r = () => (x = (x * 48271) % 2147483647) / 2147483647, int = n => Math.floor(r() * n);
    const careless = r() * .5;
    const s = await stage(undefined, ['a', 'b', 'c'].slice(0, 1 + int(3)), async ({ key, text, call, agent }) => {
      const mine = view => /- (t\w+) "[^"]*": yours/.exec(view)?.[1];
      if (/opened a room/.test(text)) await call('work', { add: Array.from({ length: 1 + int(5) }, (_, i) => ({ title: `job ${i}`, steps: ['x', 'y'].slice(0, int(3)), needs: i && r() < .5 ? [`job ${int(i)}`] : [] })) });
      if (r() < careless / 3) throw new Error('out of credit');
      for (let i = 0; i < 4; i++) {
        let view = await call('work', {}), held = mine(view);
        const free = /- (t\w+) "[^"]*": free(?: \(|\n|$)/m.exec(view)?.[1];
        if (!held && free) { view = await call('work', { take: free }).catch(() => ''); held = mine(view); }
        if (!held) break;
        if (r() < careless) return 'walks away';
        if (r() < .1) { await call('work', { ask: 'sure?' }); total.asked++; return 'asked'; }
        if (r() < .1) { await call('work', { drop: 'too hard' }); continue; }
        if (r() < .15) { const other = ['a', 'b', 'c'].find(o => o !== agent && s.room(id()).seats().has(o)); if (other) { await call('send', { to: `room/${id()}/${other}`, message: 'a question' }); if (r() < .5) await call('wait'); } }
        await call('work', { done: `by ${key}` });
      }
      return r() < .3 ? 'PASS' : 'that is it';
    });
    let roomId; const id = () => roomId ?? nodeRooms(s)[0];
    roomId = await s.rooms.open({ agents: [...'abc'].slice(0, (await s.peers.around()).agents.length), cwd: '/work', text: `job ${seed}` });
    for (let round = 0; round < 60; round++) {
      await s.settle();
      const room = s.room(roomId), board = [...room.board().values()], seats = [...s.sessions.values()];
      assert(seats.every(session => !session.busy));
      if (!room.paused) for (const task of board) assert.notEqual(task.state, 'doing', `seed ${seed}: ${task.id} is in idle hands`);
      const question = board.find(task => task.state === 'need');
      if (question) { await s.rooms.answer({ room: roomId, task: question.id, text: 'yes' }); continue; }
      if (board.every(task => task.state === 'done')) break;
      total.paused += room.paused;
      await s.rooms.say({ room: roomId, text: 'go on' });
      assert(round < 59, `seed ${seed}: never done`);
    }
    const board = [...s.room(roomId).board().values()];
    total.rooms++; total.tasks += board.length; total.done += board.filter(task => task.state === 'done').length; total.turns += [...s.sessions.values()].reduce((n, each) => n + each.turns, 0);
    total.freed += s.room(roomId).all().filter(record => record.change?.state === 'open').length;
    await s.rooms.dispose(); await rm(s.dataRoot, { recursive: true, force: true });
  }
  assert.equal(total.done, total.tasks);
  console.log(JSON.stringify(total));
});
