// SPDX-License-Identifier: MIT
import assert from 'node:assert/strict';
import test from 'node:test';
import { stage } from './fixtures/room-stage.mjs';

// Real Rooms/Peers/RoomLog with a synthetic agent and no external actions.
test('stopping an in-flight reply does not resubmit it; a new message starts a distinct turn', { timeout: 8000 }, async t => {
  let phase = 'opening';
  let first = 0, replay = 0, fresh = 0;
  const entered = Promise.withResolvers();
  const release = Promise.withResolvers();
  const s = await stage(t, ['a', 'b'], async ({ agent, text, call }) => {
    if (agent !== 'a') return '';
    if (phase === 'waiting' && text.includes('FIRST-FIXTURE')) {
      first++;
      entered.resolve();
      await release.promise;
      await call('work', {}); // The fixture driver rejects this after a real Rooms.stop().
      return 'UNEXPECTED-FINISHED-FIRST';
    }
    if (phase === 'stopped') { replay++; return 'UNEXPECTED-REPLAY'; }
    if (phase === 'new' && text.includes('SECOND-FIXTURE')) { fresh++; return 'SECOND-ANSWER'; }
    return '';
  });
  const room = await s.rooms.open({ agents: ['a', 'b'], cwd: '/fixture', text: 'start fixture room' });
  await s.settle();
  phase = 'waiting';
  await s.rooms.say({ room, to: 'a', text: 'FIRST-FIXTURE' });
  try {
    await entered.promise;
    await s.rooms.stop({ room });
    phase = 'stopped';
  } finally {
    release.resolve();
  }
  await s.settle();
  assert.equal(first, 1);
  assert.equal(replay, 0);
  assert.equal(s.room(room).paused, true);
  assert.ok(s.said(room).some(text => text.includes('FIRST-FIXTURE')), 'stop keeps the original message');
  assert.ok(!s.said(room).some(text => text.includes('UNEXPECTED')));
  const seat = [...s.sessions.values()].find(each => each.agent === 'a');
  const turns = seat.turns;
  await s.settle();
  assert.equal(seat.turns, turns);
  phase = 'new';
  await s.rooms.say({ room, to: 'a', text: 'SECOND-FIXTURE' });
  await s.settle();
  assert.equal(s.room(room).paused, false);
  assert.equal(fresh, 1);
  assert.equal(seat.turns, turns + 1);
  assert.ok(s.said(room).some(text => text.includes('SECOND-ANSWER')));
  assert.ok(!s.said(room).some(text => text.includes('UNEXPECTED')));
});

test('stopping while a seat is opening does not redeliver the pending wake', { timeout: 8000 }, async t => {
  const entered = Promise.withResolvers();
  const release = Promise.withResolvers();
  const played = [];
  const s = await stage(t, ['a', 'b'], async ({ agent, text }) => {
    played.push({ agent, text });
    return '';
  });
  // Open the room without sending an opening prompt. Delay only session setup at
  // the public driver boundary, not the room's wake, stop, or delivery logic.
  const room = await s.rooms.open({ agents: ['a', 'b'], cwd: '/fixture', title: 'fixture', text: '' });
  await s.settle();
  const open = s.peers.open.bind(s.peers);
  s.peers.open = async (...args) => {
    entered.resolve();
    await release.promise;
    return open(...args);
  };
  try {
    await s.rooms.say({ room, text: 'PENDING-FIXTURE' });
    await entered.promise;
    await s.rooms.stop({ room });
  } finally {
    release.resolve();
  }
  await s.settle();
  assert.equal(s.room(room).paused, true);
  assert.ok(s.said(room).some(text => text.includes('PENDING-FIXTURE')));
  assert.equal(played.length, 0, 'no synthetic seat received the interrupted wake');
  await s.rooms.say({ room, to: 'a', text: 'FRESH-FIXTURE' });
  await s.settle();
  assert.equal(played.length, 1);
  assert.equal(played[0].agent, 'a');
  assert.match(played[0].text, /FRESH-FIXTURE/);
});
