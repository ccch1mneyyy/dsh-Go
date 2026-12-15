// Rooms on this host (hive/room.js says what a room is), and what people see of the hive.
//
// Nobody runs a room. Whoever opens it, or is there first, says how the job splits; the
// tasks are then anybody's to take. This host only does what costs no model to do:
//  - a task that is free is offered to one idle member at a time, once each, and kept for
//    it until it has had its turn;
//  - who rests with a task in hand is reminded once, and then the task is free again;
//  - what the person says wakes those it is for; what agents say to everybody wakes nobody
//    and is told at the next thing they do;
//  - who cannot go on says why in the room, and what it had goes to another;
//  - when everything is done, the first member is asked to look at the whole.
// So every task ends up done, waiting for the person, or offered to all and free.
//
// Feeds people follow (hive/node.js): `hive`, who is here and which rooms there are;
// `talk`, what agents say to each other outside rooms; `t/<room>`, a room's records.
import { randomBytes } from 'node:crypto';
import { appendFile, mkdir, readFile, writeFile } from 'node:fs/promises';
import { hostname } from 'node:os';
import { join } from 'node:path';
import { RoomLog } from '../hive/room.js';
import { PeerError } from './peers.js';

const BUDGET = 60; // wakes and asks a room may lead to before the person speaks again
const TALK_KEPT = 500, TEXT_KEPT = 4_000;
const KEEP_ROOMS = 30 * 24 * 3600_000;
const YOU = 'you';

const shortId = () => [...randomBytes(5)].map(byte => (byte % 36).toString(36)).join('');
const headline = text => {
  const line = String(text ?? '').split('\n').find(each => each.trim())?.trim() ?? '';
  return line.length > 160 ? `${line.slice(0, 160)}…` : line;
};
const kept = text => (text.length > TEXT_KEPT ? `${text.slice(0, TEXT_KEPT)}…` : text);
const str = value => (typeof value === 'string' ? value.trim() : '');
const rows = text => text.split('\n').flatMap(line => { try { return line ? [JSON.parse(line)] : []; } catch { return []; } });

export class Rooms {
  #node;
  #peers;
  #dir;
  #logger;
  #rooms = new Map(); // id -> { id, log, seats: Map(id -> seat), ctx, tried, nudged, told }
  #writing = Promise.resolve();
  #self;
  #here = '';
  #looking;

  constructor({ node, peers, dataRoot, logger }) {
    this.#node = node;
    this.#peers = peers;
    this.#dir = join(dataRoot, 'hive');
    this.#logger = logger;
    node.feed('talk', { maxEntries: TALK_KEPT });
    node.feed('hive');
    /** What was kept is back. */
    this.ready = this.#load().catch(error => logger?.warn?.(`rooms: what was kept cannot be read (${error.message})`));
  }

  // ── what is kept ───────────────────────────────────────────────────────────

  async #load() {
    await mkdir(this.#dir, { recursive: true, mode: 0o700 });
    const read = name => readFile(join(this.#dir, name), 'utf8').catch(() => '');
    this.#self = str(await read('id'));
    if (!this.#self) await writeFile(join(this.#dir, 'id'), this.#self = shortId(), { mode: 0o600 });
    const talk = rows(await read('talk.jsonl')).slice(-TALK_KEPT);
    for (const entry of talk) this.#node.feed('talk').append(entry);
    await writeFile(join(this.#dir, 'talk.jsonl'), talk.map(entry => `${JSON.stringify(entry)}\n`).join(''), { mode: 0o600 });
    const rooms = new Map();
    for (const row of rows(await read('rooms.jsonl'))) (rooms.get(row.room) ?? rooms.set(row.room, []).get(row.room)).push(row);
    const live = [...rooms].filter(([, list]) => list.some(({ record }) => record?.time > Date.now() - KEEP_ROOMS));
    for (const [id, list] of live) {
      const room = this.#room(id);
      for (const { record, seat, handle } of list) {
        if (record) this.#take(room, record); else if (room.seats.has(seat)) room.seats.get(seat).handle = handle;
      }
      // What ran when the host went away does not run now: it starts again when somebody speaks.
      room.resting = true;
      const tasks = [...room.log.board().values()];
      if (tasks.every(task => task.state === 'done')) room.finished = tasks.length;
      this.#index(room);
    }
    if (live.length < rooms.size) await writeFile(join(this.#dir, 'rooms.jsonl'), live.flatMap(([, list]) => list).map(row => `${JSON.stringify(row)}\n`).join(''), { mode: 0o600 });
    this.look();
  }

  #store(name, row) {
    this.#writing = this.#writing.then(() => appendFile(join(this.#dir, name), `${JSON.stringify(row)}\n`, { mode: 0o600 }))
      .catch(error => this.#logger?.warn?.(`rooms: not kept (${error.message})`));
  }

  feedOf(name) {
    return this.#node.feed(name);
  }

  async dispose() {
    clearTimeout(this.#looking);
    await this.ready;
    await this.#writing;
  }

  // ── records ────────────────────────────────────────────────────────────────

  #room(id) {
    const room = { id, log: new RoomLog(this.#self), seats: new Map(), ctx: { spent: 0, limit: BUDGET, room: id }, tried: new Set(), passed: new Set(), offers: new Map(), nudged: new Set(), told: new Map() };
    this.#rooms.set(id, room);
    return room;
  }

  #take(room, record) {
    if (!room.log.know(record)) return;
    const { seat } = record;
    if (seat && !room.seats.has(seat.id)) room.seats.set(seat.id, { ...seat, key: undefined, handle: undefined });
    this.#node.feed(`t/${room.id}`).append(record);
  }

  #put(room, by, body) {
    const record = room.log.draft({ by, ...body });
    this.#take(room, record);
    this.#store('rooms.jsonl', { room: room.id, record });
    return record;
  }

  #index(room) {
    const { title, cwd } = room.log.about ?? {};
    this.#node.feed('hive').append({ room: room.id, title, cwd }, { k: `r/${room.id}`, x: `r/${room.id}` });
  }

  #change(room, by, task, change) {
    return this.#put(room, by, { task: task.id, on: task.rev, change });
  }

  /** `told`: the members who get these words some other way than as news. */
  #say(room, by, text, to = [], told = []) {
    if (!str(text)) return;
    const { id } = this.#put(room, by, { say: kept(text.trim()), to });
    for (const seat of told) (room.told.get(seat.id) ?? room.told.set(seat.id, new Set()).get(seat.id)).add(id);
  }

  // ── who is here ────────────────────────────────────────────────────────────

  /** Somebody came, went, started or stopped: tell whoever follows `hive`, once it settles. */
  look() {
    this.#looking ??= setTimeout(() => {
      this.#looking = undefined;
      void this.#tellHere().catch(error => this.#logger?.debug?.(`rooms: ${error.message}`));
    }, 120);
    this.#looking.unref?.();
  }

  async #tellHere() {
    await this.ready;
    const { agents, sessions } = await this.#peers.around();
    const seatOf = key => {
      for (const room of this.#rooms.values()) for (const seat of room.seats.values()) if (seat.key === key) return { room: room.id, seat: seat.id };
      return {};
    };
    const here = { id: this.#self, name: hostname(), agents, sessions: sessions.map(session => ({ ...session, ...seatOf(session.key) })) }, text = JSON.stringify(here);
    if (text === this.#here) return;
    this.#here = text;
    this.#node.feed('hive').append({ here }, { k: 'here', x: 'here' });
  }

  // ── what peers.js tells ────────────────────────────────────────────────────

  /** Something one agent said to another: in their room when both work there, else in `talk`. */
  heard({ from, to, kind, ask, text }) {
    this.look();
    const body = kept(String(text ?? '').trim());
    for (const room of this.#rooms.values()) {
      const a = this.#seatOf(room, from), b = this.#seatOf(room, to);
      if (a && b) return void this.#put(room, a.id, { say: body, to: [b.id], kind, ...(ask ? { ask } : {}) });
    }
    const entry = { time: Date.now(), from, to, kind, text: body, ...(ask ? { ask } : {}) };
    this.#node.feed('talk').append(entry);
    this.#store('talk.jsonl', entry);
  }

  /** A turn is over. What an agent says last to a person who spoke in the room belongs there. */
  ended(key, { outcome, text, wakes, why }) {
    this.look();
    for (const [room, seat] of this.#seatsOf(key)) {
      if (outcome === 'completed' && wakes.some(wake => wake.room === room.id && wake.reply) && !seat.spoke && !/^\W*pass\W*$/i.test(str(text))) this.#say(room, seat.id, text, [YOU]);
      seat.spoke = false;
      seat.refused = outcome === 'refused';
      if (outcome === 'completed') room.opening = undefined;
      this.#passed(room, seat);
      if (outcome === 'failed' && (wakes.some(wake => wake.room === room.id) || this.#held(room, seat))) this.#trouble(room, seat, why);
      // Who stops one of them wants a say in what happens next.
      if (outcome === 'stopped' && (wakes.some(wake => wake.room === room.id) || this.#held(room, seat))) this.#pause(room, YOU);
    }
  }

  /** Its session would not take what it was woken with. */
  refused(key, wake, why) {
    const room = this.#rooms.get(wake.room), seat = room && this.#seatOf(room, key);
    if (seat) this.#trouble(room, seat, why);
  }

  /** An agent has nothing to do and nothing coming. */
  rested(key) {
    this.look();
    for (const [room, seat] of this.#seatsOf(key)) {
      if (seat.waking) continue; // its next words are on their way
      const held = this.#held(room, seat);
      if (!held || held.state !== 'doing' || room.resting || room.log.paused) { this.#offer(room); continue; }
      if (room.nudged.has(held.rev)) this.#letGo(room, seat, 'it stopped without finishing');
      else {
        room.nudged.add(held.rev);
        this.#wake(room, seat, `${seat.refused ? 'The person did not allow what you wanted to do. Find another way, or ask them (work with ask). ' : ''}You still have ${held.id} "${held.title}" in ${this.#address(room)}. Go on with it and finish it (work with done), or give it back (work with drop).`);
      }
    }
  }

  /** What a member ought to do instead of waiting, when nobody owes it an answer. */
  waiting(key) {
    const ought = this.#seatsOf(key).flatMap(([room, seat]) => {
      const held = this.#held(room, seat), free = room.log.ready().find(task => !room.offers.has(task.id) && (!task.for || task.for === seat.id));
      return [
        ...held?.state === 'doing' ? [`${held.id} "${held.title}" is still yours: if your part is finished, say so (work with done).`] : [],
        ...free ? [`${free.id} "${free.title}" is free${held ? ' to take after that' : ': take it'} (work with take).`] : [],
        'Do not wait for the others: end your turn, and you are woken when there is something for you.',
      ];
    });
    return [...new Set(ought)].join(' ');
  }

  /** Its to-do list while it has a task is how far that task is. */
  planned(key, items) {
    const steps = (Array.isArray(items) ? items : []).map(({ content }) => str(content).slice(0, 80)).filter(Boolean).slice(0, 12);
    if (steps.length < 2) return;
    const step = items.filter(({ status }) => status === 'completed').length;
    for (const [room, seat] of this.#seatsOf(key)) {
      const task = this.#held(room, seat);
      if (task?.state === 'doing' && (task.step !== step || String(task.steps) !== String(steps))) this.#change(room, seat.id, task, { steps, step: Math.min(step, steps.length) });
    }
  }

  gone(key) {
    this.look();
    for (const [room, seat] of this.#seatsOf(key)) {
      seat.key = undefined;
      this.#passed(room, seat);
    }
  }

  // ── seats ──────────────────────────────────────────────────────────────────

  #address = (room, seat) => `room/${room.id}${seat ? `/${seat.id}` : ''}`;

  #seatOf(room, key) {
    return key === undefined ? undefined : [...room.seats.values()].find(seat => seat.key === key);
  }

  #seatsOf(key) {
    return [...this.#rooms.values()].map(room => [room, this.#seatOf(room, key)]).filter(([, seat]) => seat);
  }

  #held(room, seat) {
    return [...room.log.board().values()].find(task => task.who === seat.id && (task.state === 'doing' || task.state === 'need'));
  }

  #sit(room, by, { agent, label, key }) {
    let id = agent.replace(/^acp:/, '').replace(/[^\w-]/g, '-');
    for (let n = 2; room.seats.has(id) || id === YOU; n++) id = `${id.replace(/-\d+$/, '')}-${n}`;
    this.#put(room, by, { seat: { id, agent, node: this.#self, label } });
    const seat = room.seats.get(id);
    if (key) this.#bind(room, seat, key);
    return seat;
  }

  #bind(room, seat, key) {
    Object.assign(seat, { key, handle: key });
    this.#store('rooms.jsonl', { room: room.id, seat: seat.id, handle: key });
    this.look();
  }

  /** The session behind a seat, opened or opened again when there is none. */
  async #session(room, seat) {
    if (seat.key) return seat.key;
    if (seat.node !== this.#self) throw new PeerError(`${seat.id} is on another device`);
    seat.opening ??= this.#peers.open(seat.agent, room.log.about?.cwd, seat.handle)
      .then(key => { this.#bind(room, seat, key); return key; })
      .finally(() => { seat.opening = undefined; });
    return seat.opening;
  }

  // ── keeping it going ───────────────────────────────────────────────────────

  #wake(room, seat, text, { reply = false } = {}) {
    if (room.ctx.spent >= BUDGET) {
      if (!room.log.paused) {
        this.#pause(room, seat.id);
        this.#say(room, seat.id, `This has gone back and forth ${BUDGET} times since you last spoke. Shall we go on?`, [YOU]);
      }
      return;
    }
    room.ctx.spent += 1;
    seat.waking = (seat.waking ?? 0) + 1;
    this.#session(room, seat)
      .then(key => this.#peers.wake(key, { text: `${text}\n\n${this.#view(room, seat)}`, ctx: room.ctx, room: room.id, reply }))
      .catch(error => {
        this.#logger?.warn?.(`rooms: ${seat.id} cannot be reached (${error.message})`);
        this.#trouble(room, seat, error.message);
      })
      .finally(() => { seat.waking -= 1; this.#offer(room); });
  }

  /** Every free task to one member with nothing to do, who has not had it offered. */
  #offer(room) {
    if (room.resting || room.log.paused) return;
    const able = [...room.seats.values()].filter(seat => seat.node === this.#self && !seat.out);
    const idle = able.filter(seat => !seat.waking && !seat.opening && !this.#held(room, seat) && (!seat.key || this.#peers.free(seat.key)));
    for (const task of room.log.ready()) {
      if (room.offers.has(task.id)) continue;
      const can = seat => (!task.for || task.for === seat.id) && !room.tried.has(`${task.id} ${seat.id}`);
      const at = idle.findIndex(seat => can(seat) && !room.passed.has(`${task.id} ${seat.id}`));
      if (at < 0) {
        // Everybody let it go by and nobody is at anything: one of them has to try. If it
        // cannot either, it is the person's turn.
        const seat = idle.length === able.length && room.offers.size === 0 && !room.passed.has(task.id) ? idle.find(can) : undefined;
        if (!seat) continue;
        room.passed.add(task.id);
        this.#change(room, seat.id, task, { state: 'doing', who: seat.id });
        this.#wake(room, seat, `Nobody took ${task.id} "${task.title}" in ${this.#address(room)}, so it is yours: do it and finish it (work with done). If it cannot be done, give it back and say why (work with drop).`);
        return;
      }
      const [seat] = idle.splice(at, 1);
      room.passed.add(`${task.id} ${seat.id}`);
      room.offers.set(task.id, seat.id);
      this.#wake(room, seat, `${this.#address(room)} has work nobody is doing: ${task.id} "${task.title}". Take it (work with take: "${task.id}") and do it, or end your turn and it goes to another.`);
    }
    this.#finish(room);
  }

  /** Everything is done: the first member looks at the whole and says what came of it. */
  #finish(room) {
    const tasks = [...room.log.board().values()];
    if (tasks.length === 0 || tasks.some(task => task.state !== 'done') || room.finished === tasks.length) return;
    const first = [...room.seats.values()].find(seat => seat.node === this.#self && !seat.out);
    room.finished = tasks.length;
    if (first) this.#wake(room, first, `Every task in ${this.#address(room)} is done. Check that the whole holds together, put right what does not, and say last what came of it: the point in one short sentence on a line of its own, then what the person has to know.`, { reply: true });
  }

  /** It cannot go on until the person speaks again: what it had is another's. */
  #trouble(room, seat, why) {
    const reason = headline(why) || 'it could not go on';
    seat.out = true;
    this.#passed(room, seat);
    this.#put(room, seat.id, { trouble: reason });
    this.#letGo(room, seat, reason);
    if (room.opening) this.#start(room);
  }

  /** What the person opened the room for, to the first member that can take it. */
  #start(room) {
    if (room.log.board().size > 0 || room.log.paused) return;
    const able = [...room.seats.values()].filter(seat => seat.node === this.#self && !seat.out), [first] = able;
    if (!first) return;
    const others = able.slice(1).map(({ id }) => id);
    const split = others.length > 0 ? ` If it splits into parts that touch different files, put them on the list (work with add) and take one; ${others.join(' and ')} will be woken for the rest. If it does not, do it yourself, and before you finish have one of them look over what you did (send to ${this.#address(room)}/${others[0]}): fresh eyes see more.` : '';
    this.#wake(room, first, `The person opened a room and wants this:\n\n${room.opening}\n\nStart on it.${split} Say last how you go about it or what came of it: the point in one short sentence on a line of its own, then what the person has to know.`, { reply: true });
  }

  /** The turn it had for what it was offered is over. */
  #passed(room, seat) {
    for (const [task, to] of room.offers) if (to === seat.id) room.offers.delete(task);
  }

  #letGo(room, seat, why) {
    const task = this.#held(room, seat);
    if (!task) return;
    this.#change(room, seat.id, task, { state: 'open', who: null, why });
    room.tried.add(`${task.id} ${seat.id}`);
    this.#offer(room);
  }

  #pause(room, by) {
    if (!room.log.paused) this.#put(room, by, { paused: true });
  }

  /** The person spoke: whatever stood still goes on. */
  #resume(room) {
    room.ctx.spent = 0;
    room.resting = false;
    room.tried.clear();
    room.passed.clear();
    for (const seat of room.seats.values()) seat.out = false;
    if (room.log.paused) this.#put(room, YOU, { paused: false });
  }

  // ── for agents: the tool `work`, and `send` to a room ──────────────────────

  /** What `to` names in a room: undefined for the room itself, else that member's session. */
  async reach(to, from) {
    const [, id, seatId] = to.split('/'), room = this.#known(id, from);
    if (!seatId) return undefined;
    const seat = room.seats.get(seatId);
    if (!seat) throw new PeerError(`${this.#address(room)} has no ${seatId}; there are ${[...room.seats.keys()].join(', ')}`);
    return this.#session(room, seat);
  }

  post(key, to, text) {
    const room = this.#known(to.split('/')[1], key), seat = this.#seatOf(room, key);
    if (!seat) throw new PeerError(`you are not in ${this.#address(room)}`);
    seat.spoke = true;
    this.#say(room, seat.id, text);
    return 'Said. It wakes nobody; they see it with the next thing they do. To ask one of them, send to its address.';
  }

  #known(id, key) {
    const room = this.#rooms.get(id);
    if (!room) throw new PeerError(`there is no room/${id}${key ? '; call work to see yours' : ''}`);
    return room;
  }

  async work(key, args) {
    await this.ready;
    let room;
    if (str(args.room)) room = this.#known(str(args.room).replace(/^room\//, '').split('/')[0], key);
    else if (str(args.title)) room = await this.#begin(key, args);
    else {
      const mine = this.#seatsOf(key).map(([each]) => each);
      if (mine.length === 0) return 'You are in no room. Open one with `title` and `with`.';
      if (mine.length > 1) return `You are in ${mine.map(each => `${this.#address(each)} "${each.log.about?.title}"`).join(', ')}. Say which with \`room\`.`;
      [room] = mine;
    }
    const seat = this.#seatOf(room, key);
    if (!seat) throw new PeerError(`you are not in ${this.#address(room)}`);
    const said = this.#act(room, seat, args);
    if (room.resting) this.#resume(room);
    // Its own turn goes on: the others get what is free once this call is over.
    setImmediate(() => this.#offer(room));
    return `${said ? `${said}\n\n` : ''}${this.#view(room, seat)}`;
  }

  async #begin(key, { title, with: others = [] }) {
    const { cwd, agent, label } = this.#peers.describe(key), { agents } = await this.#peers.around();
    const names = (Array.isArray(others) ? others : [others]).map(str).filter(Boolean);
    for (const name of names) if (!agents.some(({ id }) => id === name) && !this.#peers.describe(name)) throw new PeerError(`there is no ${name}; call peers to see who is here`);
    const room = this.#open(str(title), cwd, agent);
    this.#sit(room, agent, { agent, label, key });
    for (const name of names) {
      const open = this.#peers.describe(name);
      this.#sit(room, agent, open ? { agent: open.agent, label: open.label, key: name } : { agent: name, label: agents.find(({ id }) => id === name).label });
    }
    return room;
  }

  #open(title, cwd, by) {
    const room = this.#room(shortId());
    this.#put(room, by, { open: { title: title.slice(0, 120), cwd } });
    this.#index(room);
    return room;
  }

  #act(room, seat, { add = [], take, step, done, drop, ask, options }) {
    const said = [], board = () => room.log.board();
    const mine = what => {
      const task = this.#held(room, seat);
      if (!task) throw new PeerError(`you have no task here to ${what}; take one first`);
      return task;
    };
    for (const { title, details, steps = [], needs = [], for: whom } of Array.isArray(add) ? add : [add]) {
      if (!str(title)) throw new PeerError('a task needs a title');
      const named = [].concat(needs).map(need => [...board().values()].find(task => task.id === need || task.title === need)?.id ?? need);
      for (const need of named) if (!board().has(need)) throw new PeerError(`there is no task ${need} to wait for`);
      if (whom !== undefined && !room.seats.has(whom)) throw new PeerError(`${this.#address(room)} has no ${whom}`);
      const id = `t${shortId().slice(0, 3)}`;
      this.#put(room, seat.id, { add: { id, title: str(title).slice(0, 200), ...(str(details) ? { details: kept(str(details)) } : {}), steps: [].concat(steps).map(each => str(each).slice(0, 80)).filter(Boolean).slice(0, 12), needs: named, ...(whom ? { for: whom } : {}) } });
      said.push(`${id} is on the list.`);
    }
    if (take !== undefined) {
      const task = board().get(take), held = this.#held(room, seat);
      if (!task) throw new PeerError(`there is no task ${take}`);
      if (held) throw new PeerError(`finish or drop ${held.id} first`);
      if (task.state !== 'open') throw new PeerError(`${take} is ${task.state === 'done' ? 'done' : `with ${task.who}`}`);
      const waits = task.needs.filter(id => board().get(id)?.state !== 'done');
      if (waits.length > 0) throw new PeerError(`${take} waits for ${waits.join(', ')}`);
      const offer = room.offers.get(take);
      if (offer && offer !== seat.id) throw new PeerError(`${take} is being given to ${offer}; take another, or end your turn`);
      room.offers.delete(take);
      this.#change(room, seat.id, task, { state: 'doing', who: seat.id });
      said.push(`${take} is yours.`);
    }
    if (step !== undefined) {
      const task = mine('report on');
      this.#change(room, seat.id, task, { step: Math.max(0, Math.min(task.steps.length, Math.trunc(Number(step)) || 0)) });
    }
    if (str(ask)) {
      const task = mine('ask about');
      this.#change(room, seat.id, task, { state: 'need', question: kept(str(ask)), options: [].concat(options ?? []).map(str).filter(Boolean).slice(0, 4) });
      said.push('The person is asked. End your turn; you are woken with the answer.');
    }
    if (done !== undefined) {
      const task = mine('finish');
      this.#change(room, seat.id, task, { state: 'done', step: task.steps.length, result: kept(str(done)) });
      // Who let something go by while this was going on may think better of it.
      room.passed.clear();
      said.push(`${task.id} is done. Take what is free, or end your turn: you are woken when there is more for you.`);
    }
    if (drop !== undefined) {
      const task = mine('drop');
      this.#change(room, seat.id, task, { state: 'open', who: null, why: str(drop) === task.id ? '' : headline(str(drop)) });
      room.tried.add(`${task.id} ${seat.id}`);
      said.push(`${task.id} is free again.`);
    }
    return said.join(' ');
  }

  /** The room as one member needs it: the list, and what was said since it last looked. */
  #view(room, seat) {
    const { log } = room, board = log.board(), about = log.about ?? {}, ready = new Set(log.ready().map(({ id }) => id));
    const place = task => {
      const waits = task.needs.filter(id => board.get(id)?.state !== 'done'), step = task.steps.length > 0 ? `, ${task.step} of ${task.steps.length} steps` : '';
      if (task.state === 'done') return `done by ${task.who}: ${headline(task.result) || 'nothing said'}`;
      if (task.state === 'need') return `${task.who} waits for the person: ${headline(task.question)}`;
      if (task.state === 'doing') return task.who === seat.id ? `yours${step}${task.steps[task.step] ? ` (next: ${task.steps[task.step]})` : ''}${task.answer ? `. The person answered: ${task.answer}` : ''}` : `${task.who} is at it${step}`;
      const offer = room.offers.get(task.id);
      if (offer && offer !== seat.id) return `being given to ${offer}`;
      return ready.has(task.id) ? `free${task.why ? ` (${task.why})` : ''}` : `free after ${waits.join(', ')}`;
    };
    const news = log.all().filter(record => record.say && record.by !== seat.id && (record.to.length === 0 || record.to.includes(seat.id) || record.by === YOU) && !(record.kind && record.to.includes(seat.id)));
    const seen = room.told.get(seat.id) ?? new Set(), fresh = news.filter(({ id }) => !seen.has(id));
    room.told.set(seat.id, new Set(news.map(({ id }) => id)));
    return [
      `${this.#address(room)} "${about.title}"${about.cwd ? `, in ${about.cwd}` : ''}. You are ${seat.id}. Also here: ${[...room.seats.keys()].filter(id => id !== seat.id).concat('the person').join(', ')}.`,
      ...board.size > 0 ? ['Tasks:', ...[...board.values()].flatMap(task => {
        // Only who has it, or may take it now, needs the particulars.
        const mine = (task.who === seat.id && task.state !== 'done') || room.offers.get(task.id) === seat.id;
        return [`- ${task.id} "${task.title}": ${place(task)}`, ...mine && task.details ? [`  ${task.details.replaceAll('\n', '\n  ')}`] : []];
      })] : ['No tasks yet.'],
      ...fresh.length > 0 ? ['New:', ...fresh.slice(-12).map(({ by, say, to }) => `- ${by === YOU ? 'the person' : by}${to.length > 0 && !to.includes(seat.id) ? ` to ${to.join(', ')}` : ''}: ${headline(say)}`)] : [],
    ].join('\n');
  }

  // ── for people ─────────────────────────────────────────────────────────────

  async open({ title, agents, cwd, text }) {
    await this.ready;
    const here = (await this.#peers.around()).agents, chosen = agents.map(id => here.find(agent => agent.id === id));
    if (chosen.length === 0 || chosen.includes(undefined)) throw new PeerError('pick agents that are on this host');
    const room = this.#open(title || headline(text), cwd, YOU);
    const seats = chosen.map(({ id, label }) => this.#sit(room, YOU, { agent: id, label }));
    this.#say(room, YOU, text, [], seats.slice(0, 1));
    room.opening = text;
    this.#start(room);
    return room.id;
  }

  async say({ room: id, to, text }) {
    await this.ready;
    const room = this.#known(id), seat = to ? room.seats.get(to) : undefined;
    if (to && !seat) throw new PeerError(`there is no ${to} in this room`);
    this.#resume(room);
    const told = seat ? [seat] : [...room.seats.values()];
    this.#say(room, YOU, text, seat ? [seat.id] : [], told);
    if (seat) this.#wake(room, seat, `The person says to you in ${this.#address(room)}:\n\n${text}\n\nWhat you say last goes back to the person.`, { reply: true });
    else for (const each of told) if (each.node === this.#self) this.#wake(room, each, `The person says to everybody in ${this.#address(room)}:\n\n${text}\n\nIf it is for you, act on it, and what you say last goes back to the person. If it is not, say only PASS.`, { reply: true });
  }

  async add({ room: id, title, to }) {
    await this.ready;
    const room = this.#known(id);
    this.#resume(room);
    this.#put(room, YOU, { add: { id: `t${shortId().slice(0, 3)}`, title: title.slice(0, 200), steps: [], needs: [], ...(room.seats.has(to) ? { for: to } : {}) } });
    this.#offer(room);
  }

  /** Give a task to one member, also one somebody else has. */
  async assign({ room: id, task: taskId, to }) {
    await this.ready;
    const room = this.#known(id), task = room.log.board().get(taskId), seat = room.seats.get(to);
    if (!task || !seat || task.state === 'done') throw new PeerError('this task cannot be given to it');
    const held = this.#held(room, seat);
    if (held && held.id !== taskId) throw new PeerError(`${seat.id} is still at "${held.title}"`);
    this.#resume(room);
    room.offers.delete(taskId);
    this.#change(room, YOU, task, { state: 'doing', who: seat.id });
    this.#wake(room, seat, `The person gives you ${task.id} "${task.title}" in ${this.#address(room)}. It is yours: do it, and finish it (work with done).`);
  }

  async answer({ room: id, task: taskId, text }) {
    await this.ready;
    const room = this.#known(id), task = room.log.board().get(taskId);
    if (task?.state !== 'need') throw new PeerError('this is already decided');
    this.#resume(room);
    this.#change(room, YOU, task, { state: 'doing', answer: kept(text) });
    const seat = room.seats.get(task.who);
    this.#say(room, YOU, text, [task.who], seat ? [seat] : []);
    if (seat) this.#wake(room, seat, `You asked the person about ${task.id} "${task.title}": ${headline(task.question)}\nThe answer: ${text}\n\nGo on with it.`);
  }

  /** Everybody stops what they do for this room, until the person speaks again. */
  async stop({ room: id }) {
    await this.ready;
    const room = this.#known(id);
    this.#pause(room, YOU);
    for (const seat of room.seats.values()) if (seat.key) this.#peers.halt(seat.key, room.ctx);
  }
}
