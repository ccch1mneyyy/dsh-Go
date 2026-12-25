// Issue #4392: a person re-opens the exact native DSH conversation after its
// engine restarts, without @-mentioning the seat or creating another session.
// Real DSH peer adapter, Peers, Rooms and persistence; a synthetic agent registry
// and no model, credentials, real workspace or network connection.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

for (const variant of ['agent-host', 'bridge/dsh-go-bridge']) {
  const base = `../${variant}/lib`;
  const [{Node}, {Peers}, {Rooms}, {Neighbours}, {mountDshPeer}] = await Promise.all([
    import(`${base}/hive/node.js`), import(`${base}/agents/peers.js`), import(`${base}/agents/rooms.js`),
    import(`${base}/agents/neighbours.js`), import(`${base}/agents/dsh-peer.js`),
  ]);
  async function boot(root, agentId = 'dsh') {
    const agents = new Map(), callbacks = new Map(), operations = [];
    const ctx = {
      on(name, fn) { const list = callbacks.get(name) ?? []; list.push(fn); callbacks.set(name, list); },
      get(name) {
        if (name === 'agents') return { get: id => agents.get(id), list: () => [...agents.values()] };
        if (name === 'sessionController') return {
          resolveAgent: async id => { operations.push(`resolve:${id}`); return agents.has(id) ? {agent: agents.get(id)} : {}; },
          create: async () => { operations.push('create'); throw Error('must not open another session'); },
          prompt: async () => { operations.push('prompt'); throw Error('must not send a turn'); },
          cancel: async () => { operations.push('cancel'); },
        };
      },
    };
    let peers;
    const dsh = mountDshPeer(ctx, { getPeers: () => peers, wanted: () => true, agentId });
    peers = new Peers([dsh.driver]); dsh.use(peers);
    const node = new Node(`room-test-${randomUUID()}`), rooms = peers.rooms = new Rooms({ node, peers, dataRoot: root });
    const others = new Neighbours({ node, peers, rooms });
    await rooms.ready;
    function add(id, origin = 'user') {
      const tools = new Map();
      const agent = { status: 'idle', session: {id, header: {origin, cwd: root}, snapshotEvents: () => []},
        ctx: { plugin: plugin => plugin.apply({tools: {register: tool => tools.set(tool.name, tool)}}) } };
      agents.set(id, agent);
      for (const fn of callbacks.get('agent/created') ?? []) fn({agent});
      return { key: `${agentId}/${id}`, tools, call: (name, args = {}) => tools.get(name).execute(args, {agent}) };
    }
    const drop = id => { const agent = agents.get(id); agents.delete(id); for (const fn of callbacks.get('agent/disposed') ?? []) fn({agent}); };
    return { peers, rooms, node, add, drop, operations, close: async () => { others.dispose(); await rooms.dispose(); } };
  }

  test(`${variant}: live exact native session regains persisted room before the first tool, with no wake or new session`, async t => {
    const root = await mkdtemp(join(tmpdir(), 'dsh-room-reattach-'));
    let host;
    t.after(async () => { await host?.close(); await rm(root, {recursive: true, force: true}); });
    host = await boot(root);
    const original = host.add('session-4392');
    const room = await host.rooms.open({ title: 'persisted room', members: [{agent: 'dsh', session: original.key}], cwd: root });
    assert.match(await original.call('peers_work'), /persisted room/);
    assert.deepEqual(host.operations, []);
    await host.close(); host = await boot(root, 'dsh-desktop');
    const otherAgent = host.add('session-4392');
    assert.match(await otherAgent.call('peers_work'), /You are in no room/, 'same native id under another actual backend is not the stored handle/agent');
    await host.close(); host = await boot(root);
    // An old handle alone is not a live session, and another conversation is not the member.
    assert.match(await host.rooms.work(original.key, {}), /You are in no room/);
    const stranger = host.add('different-session');
    assert.match(await stranger.call('peers_work'), /You are in no room/);
    const excluded = host.add('session-4392', 'subagent');
    assert.equal(excluded.tools.size, 0);
    assert.match(await host.rooms.work(excluded.key, {}), /You are in no room/);
    host.drop('session-4392');
    const restored = host.add('session-4392');
    assert.match(await restored.call('peers_work'), /persisted room/, 'first native tool after manually reopening the same conversation does not need @');
    assert.match(await restored.call('peers'), /persisted room/);
    assert.doesNotMatch(await restored.call('peers_work', {room}), /not in room|in no room/);
    assert.match(await host.rooms.work(`${restored.key}@another-host`, {}), /You are in no room/);
    host.drop('session-4392');
    assert.match(await host.rooms.work(restored.key, {}), /You are in no room/, 'closed session is no longer live');
    const reopened = host.add('session-4392');
    assert.match(await reopened.call('peers_work'), /persisted room/);
    assert.deepEqual(host.operations, [], 'lookup is attachment only, no resolve/create/prompt/cancel');
    // Rebind to a distinct live conversation, then the old one must stay revoked
    // even after another restart. Delete the entire room as a second negative.
    await host.rooms.rebindSeat({room, seat: 'dsh', session: stranger.key});
    assert.match(await reopened.call('peers_work'), /You are in no room/);
    assert.match(await stranger.call('peers_work'), /persisted room/);
    await host.close(); host = await boot(root);
    const old = host.add('session-4392'), current = host.add('different-session');
    assert.match(await old.call('peers_work'), /You are in no room/);
    assert.match(await current.call('peers_work'), /persisted room/);
    assert.equal(await host.rooms.forgetSession(current.key), 1);
    assert.match(await current.call('peers_work'), /You are in no room/);
    await host.close(); host = await boot(root);
    const forgotten = host.add('different-session');
    assert.match(await forgotten.call('peers_work'), /You are in no room/);
    await host.rooms.rebindSeat({room, seat:'dsh', session:forgotten.key});
    await host.rooms.delete({room});
    assert.match(await forgotten.call('peers_work'), /You are in no room/);
    await host.close(); host=await boot(root);
    assert.match(await host.add('different-session').call('peers_work'), /You are in no room/);
    assert.deepEqual(host.operations, []);
  });

  test(`${variant}: same native session id on another real Hive node does not claim a remote or unbound seat`, async t => {
    const aRoot = await mkdtemp(join(tmpdir(), 'dsh-room-local-'));
    const bRoot = await mkdtemp(join(tmpdir(), 'dsh-room-remote-'));
    const a = await boot(aRoot), b = await boot(bRoot);
    let up = true;
    const x = a.node.link(b.node.id, frame => queueMicrotask(() => up && y.receive(structuredClone(frame))));
    const y = b.node.link(a.node.id, frame => queueMicrotask(() => up && x.receive(structuredClone(frame))));
    t.after(async () => {
      up=false; x.down(); y.down(); await a.close(); await b.close();
      await rm(aRoot,{recursive:true,force:true}); await rm(bRoot,{recursive:true,force:true});
    });
    const local = a.add('same-id'), remote = b.add('same-id');
    async function until(check) {
      for (let i=0; i<100; i++) { if (check()) return; await new Promise(r=>setTimeout(r,20)); }
      assert.fail('bounded synthetic topology did not settle');
    }
    a.rooms.look({discover:true}); b.rooms.look({discover:true});
    await until(()=>a.peers.others?.agents().some(s=>s.id===`dsh@${b.rooms.self}`));
    const room = await a.rooms.open({title:'cross host room', members:[{agent:'dsh',session:local.key},{agent:`dsh@${b.rooms.self}`}],cwd:aRoot});
    await until(()=>[...b.node.feed(`t/${room}`).entries.values()].some(([,record])=>record?.seat?.node===b.rooms.self));
    assert.match(await local.call('peers_work'), /cross host room/);
    assert.match(await remote.call('peers_work'), /You are in no room/, 'same key spelling on the other host cannot claim A or its unbound B seat');
    assert.deepEqual(a.operations, []); assert.deepEqual(b.operations, []);
  });
}
