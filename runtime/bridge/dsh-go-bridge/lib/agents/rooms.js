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
// Members may be on several hosts (neighbours.js). Each host keeps the whole room, reads what
// the others have of it, and wakes only its own members. What is free is given out by the
// host of the first member that can be reached, so whoever goes away is simply followed by
// the next. Hosts tell each other two things beside the records:
//   {id, after, wake: {seat, text, reply, offer}}   wake a member of yours
//   {id, after, passed: seat}                       it had its turn for what it was offered
// `after` is the last record the sender had: what is told is not acted on before it.
//
// Feeds people follow (hive/node.js): `hive`, who is here and which rooms there are;
// `talk`, what agents say to each other outside rooms; `t/<room>`, a room's records.
import { randomBytes } from 'node:crypto';
import { appendFile, mkdir, readFile, rename, stat, writeFile } from 'node:fs/promises';
import { hostname } from 'node:os';
import { isAbsolute, join, relative, resolve } from 'node:path';
import { before, RoomLog } from '../hive/room.js';
import { AgentError } from './errors.js';
import { PeerError, STILL } from './peers.js';
import { decodeAttachments, FILE_LIMITS, madeType, RoomFiles } from './room-files.js';
import { seatName } from './room-names.js';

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
/** The file is what it was or what it is to be, never some of each. */
const replace = async (file, text) => { await writeFile(`${file}.new`, text, { mode: 0o600 }); await rename(`${file}.new`, file); };
const lines = list => list.map(row => `${JSON.stringify(row)}\n`).join('');
const rows = text => text.split('\n').flatMap(line => { try { return line ? [JSON.parse(line)] : []; } catch { return []; } });

export class Rooms {
  #node;
  #peers;
  #dir;
  #files;
  #logger;
  #rooms = new Map(); // id -> { id, log, seats: Map(id -> seat), ctx, tried, nudged, told }
  #writing = Promise.resolve();
  /** The other hosts (neighbours.js), when there can be any. */
  others;
  #self;
  #here = '';
  #looking;
  #again;

  constructor({ node, peers, dataRoot, logger }) {
    this.#node = node;
    this.#peers = peers;
    this.#dir = join(dataRoot, 'hive');
    this.#files = new RoomFiles(join(dataRoot, 'rooms'));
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
    if (!this.#self) await replace(join(this.#dir, 'id'), this.#self = shortId());
    const talk = rows(await read('talk.jsonl')).slice(-TALK_KEPT);
    for (const entry of talk) this.#node.feed('talk').append(entry);
    await replace(join(this.#dir, 'talk.jsonl'), lines(talk));
    const rooms = new Map(), stored = await read('rooms.jsonl');
    for (const row of rows(stored)) (rooms.get(row.room) ?? rooms.set(row.room, []).get(row.room)).push(row);
    const live = [...rooms].filter(([, list]) => list.some(({ record }) => record?.time > Date.now() - KEEP_ROOMS));
    for (const [id, list] of live) {
      const room = this.#room(id);
      for (const { record, seat, handle, cwd } of list) {
        if (record) this.#take(room, record); else if (room.seats.has(seat)) Object.assign(room.seats.get(seat), { handle, at: cwd });
      }
      // What ran when the host went away does not run now: it starts again when somebody speaks.
      room.resting = true;
      this.#index(room);
    }
    await this.#files.keepOnly(new Set(live.map(([id]) => id)));
    // A line the host was cut off in would take the next one written with it.
    if (live.length < rooms.size || (stored && !stored.endsWith('\n'))) await replace(join(this.#dir, 'rooms.jsonl'), lines(live.flatMap(([, list]) => list)));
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
    clearTimeout(this.#again);
    await this.ready;
    await this.#writing;
  }

  // ── records ────────────────────────────────────────────────────────────────

  #room(id) {
    const room = { id, log: new RoomLog(this.#self), seats: new Map(), ctx: { spent: 0, limit: BUDGET, room: id }, tried: new Set(), passed: new Set(), started: new Set(), offers: new Map(), nudged: new Set(), told: new Map(), finished: 0, read: new Map(), later: [] };
    this.#rooms.set(id, room);
    return room;
  }

  /** False when it was known. */
  #take(room, record) {
    if (!room.log.know(record)) return false;
    const { seat, seatMode } = record;
    if (seat && !room.seats.has(seat.id)) {
      const mode = room.log.seats().get(seat.id)?.mode;
      room.seats.set(seat.id, { ...seat, ...(mode !== undefined ? { mode } : {}), key: undefined, handle: undefined });
      if (seat.node === this.#self) room.since ??= record;
    }
    if (seatMode && room.seats.has(seatMode.seat)) {
      const mode = room.log.seats().get(seatMode.seat)?.mode;
      if (mode !== undefined) room.seats.get(seatMode.seat).mode = mode;
    }
    if (record.finished) room.finished = record.finished;
    this.#node.feed(`t/${room.id}`).append(record);
    return true;
  }

  #put(room, by, body, options) {
    const record = room.log.draft({ by, ...body });
    this.#write(room, record, options);
    return record;
  }

  /** A new record, ours or another host's: kept, passed on and acted on. */
  #write(room, record, { applyMode = true } = {}) {
    const here = [...room.seats.values()].filter(seat => seat.node === this.#self).map(seat => [seat, this.#held(room, seat)]);
    const prevMode = record.seatMode ? room.seats.get(record.seatMode.seat)?.mode : undefined;
    if (!this.#take(room, record)) return;
    this.#store('rooms.jsonl', { room: room.id, record });
    if (record.seat || record.open) this.#index(room);
    if (record.seatMode) {
      const seat = room.seats.get(record.seatMode.seat);
      if (seat && seat.mode !== prevMode) {
        this.look();
        if (applyMode && seat.node === this.#self && seat.key && seat.mode) {
          void Promise.resolve(this.#peers.setMode(seat.key, seat.mode))
            .then(() => this.look(), error => this.#logger?.warn?.(`rooms: ${seat.id} did not take mode ${seat.mode} (${error?.message ?? error})`));
        }
      }
    }
    // What a room was before one of ours was in it is only read.
    if (room.since && before(record, room.since) >= 0) this.#heed(room, record, here);
  }

  /** What a record means for the members here, whichever host it was written on. */
  #heed(room, { id, by, say, to, start, about, files, change, task: taskId, add, paused, trouble }, here) {
    const mine = [...room.seats.values()].filter(seat => seat.node === this.#self);
    if (trouble && room.seats.has(by)) { room.seats.get(by).out = true; this.#passed(room, room.seats.get(by)); }
    if (change?.state === 'doing') room.offers.delete(taskId);
    if (paused) for (const seat of mine) if (seat.key) this.#peers.halt(seat.key, room.ctx);
    if (by === YOU && !start && (say || change || add || paused === false)) this.#afresh(room);
    if (by === YOU && say && !start && !about) {
      for (const seat of mine) {
        if (to.length > 0 && !to.includes(seat.id)) continue;
        this.#tell(room, seat, id);
        this.#wake(room, seat, to.length > 0
          ? `The person says to you in ${this.#address(room)}:\n\n${say}${this.#filesNote(room, files)}\n\nWhat you say last goes back to the person.`
          : `The person says to everybody in ${this.#address(room)}:\n\n${say}${this.#filesNote(room, files)}\n\nIf it is for you, act on it, and what you say last goes back to the person. If it is not, say only PASS.`, { reply: true, files });
      }
    }
    if (taskId) {
      const task = room.log.board().get(taskId), seat = mine.find(each => each.id === task?.who);
      if (by === YOU && seat && task.state === 'doing') {
        this.#wake(room, seat, change.answer === undefined && room.log.about.each
          ? `The person asks everybody in ${this.#address(room)} the same, each on their own. Work it out by yourself: do not ask the others, and change no files unless you are asked to. What they come to is kept from you until all are done. Finish with work (done): your conclusion in one sentence, then what it rests on.`
          : change.answer === undefined
          ? `The person gives you ${task.id} "${task.title}" in ${this.#address(room)}. It is yours: do it, and finish it (work with done).`
          : `You asked the person about ${task.id} "${task.title}": ${headline(task.question)}\nThe answer: ${change.answer}\n\nGo on with it.`);
      }
      for (const [other, held] of here) {
        if (held?.id !== taskId || other.id === by || this.#held(room, other)?.id === taskId) continue;
        this.#wake(room, other, `${held.id} "${held.title}" in ${this.#address(room)} is ${task.state === 'done' ? 'done, by' : 'now with'} ${task.who}. Leave it as it is.`);
      }
    }
    this.#offerSoon(room);
  }

  #index(room) {
    const { title, cwd } = room.log.about ?? {}, nodes = [...new Set([...room.seats.values()].map(seat => seat.node))];
    this.#node.feed('hive').append({ room: room.id, title, cwd, nodes }, { k: `r/${room.id}`, x: `r/${room.id}` });
  }

  #change(room, by, task, change) {
    return this.#put(room, by, { task: task.id, on: task.rev, change });
  }

  #say(room, by, text, to = [], more = {}) {
    if (str(text)) return this.#put(room, by, { say: kept(text.trim()), to, ...more });
  }

  /** These words reach this member some other way than as news. */
  #tell(room, seat, id) {
    (room.told.get(seat.id) ?? room.told.set(seat.id, new Set()).get(seat.id)).add(id);
    seat.direct = id;
  }

  // ── other hosts ────────────────────────────────────────────────────────────

  get self() {
    return this.#self;
  }

  /** The host at `node` keeps a room one of ours is in: read what it has of it. */
  join(id, node) {
    const room = this.#rooms.get(id) ?? this.#room(id);
    if (room.read.has(node)) return;
    room.read.set(node, this.#node.subscribe(`${node}/t/${id}`, {}, entries => {
      for (const [, record] of entries) this.#write(room, record);
      room.later = room.later.filter(told => !this.#follow(room, told));
    }, { onGone: () => room.read.delete(node) }));
  }

  #toHost(room, host, body) {
    this.others.tell(host, { room: { id: room.id, after: room.log.all().at(-1).id, ...body } });
  }

  /** Another host about a room both keep. */
  told(host, body) {
    const room = this.#rooms.get(body.id) ?? this.#room(body.id), told = { host, ...body };
    if (!this.#follow(room, told)) room.later.push(told);
  }

  /** False while a record it is about has yet to arrive. */
  #follow(room, { host, after, wake, passed }) {
    if (!room.log.records.has(after)) return false;
    const seat = room.seats.get(wake?.seat ?? passed);
    if (passed) { this.#passed(room, seat); this.#offer(room); return true; }
    if (wake.offer) { room.offers.set(wake.offer, seat.id); seat.offeredBy = host; }
    this.#wake(room, seat, wake.text, wake);
    return true;
  }

  reachChanged(host, reached) {
    for (const room of this.#rooms.values()) {
      const there = [...room.seats.values()].filter(seat => seat.node === host);
      if (there.length === 0) continue;
      if (!reached) for (const seat of there) this.#passed(room, seat);
      this.#offerSoon(room);
    }
    this.look();
  }

  /** The host that gives out what is free: that of the first member that can be reached. */
  #leads(room) {
    return [...room.seats.values()].find(seat => this.#reached(seat))?.node === this.#self;
  }

  #reached(seat) {
    return seat.node === this.#self || Boolean(this.others?.reaches(seat.node));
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
    // A seat's session is its own while it sleeps too: closed to make room, or not opened since the host came back.
    const seats = [...this.#rooms.values()].flatMap(room => [...room.seats.values()].filter(seat => seat.node === this.#self && (seat.key ?? seat.handle)).map(seat => ({ key: seat.key ?? seat.handle, room, seat })));
    const seatOf = key => seats.filter(each => each.key === key).map(({ room, seat }) => ({ room: room.id, seat: seat.id }))[0] ?? {};
    const asleep = seats.filter(({ key }) => !sessions.some(session => session.key === key))
      .map(({ key, room, seat }) => ({ key, agent: seat.agent, label: seat.label, cwd: seat.at ?? seat.cwd ?? room.log.about?.cwd, busy: false, ...(seat.mode ? { mode: seat.mode } : {}), room: room.id, seat: seat.id }));
    const here = { id: this.#self, name: hostname(), files: FILE_LIMITS, agents, sessions: [...sessions.map(session => ({ ...session, ...seatOf(session.key) })), ...asleep] }, text = JSON.stringify(here);
    // Who falls silent says nothing that would make anybody look.
    clearTimeout(this.#again);
    if (sessions.some(({ busy }) => busy)) (this.#again = setTimeout(() => this.look(), STILL / 3)).unref?.();
    if (text === this.#here) return;
    this.#here = text;
    this.#node.feed('hive').append({ here }, { k: 'here', x: 'here' });
  }

  // ── what peers.js tells ────────────────────────────────────────────────────

  /** Something one agent said to another: in their room when both work there, else in `talk`. */
  heard({ from, to, kind, ask, text }) {
    this.look();
    const body = kept(String(text ?? '').trim());
    // Each host counts its own asks.
    if (ask) ask = ask.host ? `${ask.id}@${ask.host}` : this.others?.owns(to) ? `${ask}@${this.#self}` : ask;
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
      const mine = this.#holds(room, seat).filter(task => task.state === 'doing');
      if (mine.length === 0 || room.resting || room.log.paused) { this.#offer(room); continue; }
      const held = mine.find(task => !room.nudged.has(task.rev));
      if (!held) this.#letGo(room, seat, 'it stopped without finishing');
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
    if (key?.startsWith(`room/${room.id}/`)) return room.seats.get(key.slice(room.id.length + 6).split('@')[0]);
    return key === undefined ? undefined : [...room.seats.values()].find(seat => seat.key === key);
  }

  #seatsOf(key) {
    return [...this.#rooms.values()].map(room => [room, this.#seatOf(room, key)]).filter(([, seat]) => seat);
  }

  /** One task as a rule; two when two hosts gave it one at the same moment. */
  #holds(room, seat) {
    return [...room.log.board().values()].filter(task => task.who === seat.id && (task.state === 'doing' || task.state === 'need'));
  }

  #held(room, seat) {
    return this.#holds(room, seat)[0];
  }

  #sit(room, by, { agent, label, key, host = this.#self, cwd, mode }) {
    let id = agent.replace(/^acp:/, '').replace(/[^\w-]/g, '-');
    for (let n = 2; room.seats.has(id) || id === YOU; n++) id = `${id.replace(/-\d+$/, '')}-${n}`;
    const named = each => new Set([...each.seats.values()].map(seat => seat.name));
    const name = seatName(room.log.about?.title, named(room), new Set([...this.#rooms.values()].flatMap(each => [...named(each)])));
    this.#put(room, by, { seat: { id, agent, node: host, label, ...(name ? { name } : {}), ...(cwd ? { cwd } : {}), ...(mode ? { mode } : {}) } });
    const seat = room.seats.get(id);
    if (key) this.#bind(room, seat, key);
    return seat;
  }

  /** Its session is lost and it goes on in a new one, which knows of the room only what it is told now: everybody may know. */
  #lost(room, seat) {
    seat.lost = true;
    this.#put(room, seat.id, { afresh: true });
  }

  #bind(room, seat, key) {
    // Where it works goes with it: a session is opened again in its folder.
    const cwd = this.#peers.describe(key)?.cwd;
    Object.assign(seat, { key, handle: key, at: cwd });
    this.#store('rooms.jsonl', { room: room.id, seat: seat.id, handle: key, cwd });
    this.look();
  }

  /** The session behind a seat, opened or opened again when there is none. */
  async #session(room, seat) {
    if (seat.key) return seat.key;
    seat.opening ??= (async () => {
      const cwd = await Promise.resolve(seat.at ?? seat.cwd ?? this.#peers.folder?.(room.log.about?.cwd) ?? room.log.about?.cwd);
      const initialMode = seat.mode;
      const key = await this.#peers.open(seat.agent, cwd, seat.handle, () => this.#lost(room, seat), initialMode ? { mode: initialMode } : undefined);
      this.#bind(room, seat, key);
      if (seat.mode && seat.mode !== initialMode) {
        await Promise.resolve(this.#peers.setMode(key, seat.mode))
          .then(() => this.look(), error => this.#logger?.warn?.(`rooms: ${seat.id} did not take mode ${seat.mode} (${error?.message ?? error})`));
      }
      return key;
    })().finally(() => { seat.opening = undefined; });
    return seat.opening;
  }

  // ── keeping it going ───────────────────────────────────────────────────────

  #wake(room, seat, text, { reply = false, offer, files } = {}) {
    if (room.ctx.spent >= BUDGET) {
      if (!room.log.paused) {
        this.#pause(room, seat.id);
        this.#say(room, seat.id, `This has gone back and forth ${BUDGET} times since you last spoke. Shall we go on?`, [YOU]);
      }
      return;
    }
    room.ctx.spent += 1;
    if (seat.node !== this.#self) return void this.#toHost(room, seat.node, { wake: { seat: seat.id, text, reply, offer } });
    seat.waking = (seat.waking ?? 0) + 1;
    this.#session(room, seat)
      .then(async key => {
        const lost = seat.lost ? 'The session you worked in here could not be opened again: this one is new. Of the room you know what follows, and what is in its folder.\n\n' : '';
        // All that was said is news to it, but for what it is woken with.
        if (seat.lost) room.told.set(seat.id, new Set([seat.direct]));
        seat.lost = false;
        seat.direct = undefined;
        return this.#peers.wake(key, { text: `${lost}${text}\n\n${this.#view(room, seat)}`, ctx: room.ctx, room: room.id, reply, images: await this.#pictures(room, files) });
      })
      .catch(error => {
        this.#logger?.warn?.(`rooms: ${seat.id} cannot be reached (${error.message})`);
        this.#trouble(room, seat, error.message);
      })
      .finally(() => { seat.waking -= 1; this.#offer(room); });
  }

  #offerSoon(room) {
    room.offering ??= setImmediate(() => { room.offering = undefined; this.#offer(room); });
  }

  /** Every free task to one member with nothing to do, who has not had it offered. */
  #offer(room) {
    if (room.resting || room.log.paused || !this.#leads(room)) return;
    const able = [...room.seats.values()].filter(seat => this.#reached(seat) && !seat.out), asked = new Set(room.offers.values());
    const idle = able.filter(seat => !seat.waking && !seat.opening && !asked.has(seat.id) && !this.#held(room, seat) && (!seat.key || this.#peers.free(seat.key)));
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
      this.#wake(room, seat, `${this.#address(room)} has work nobody is doing: ${task.id} "${task.title}". Take it (work with take: "${task.id}") and do it, or end your turn and it goes to another.`, { offer: task.id });
    }
    this.#finish(room);
  }

  /** Everything is done: the first member looks at the whole and says what came of it. */
  #finish(room) {
    const tasks = [...room.log.board().values()];
    if (tasks.length === 0 || tasks.some(task => task.state !== 'done') || room.finished === tasks.length) return;
    const first = [...room.seats.values()].find(seat => this.#reached(seat) && !seat.out);
    if (!first) return;
    this.#put(room, first.id, { finished: tasks.length });
    const each = room.log.about.each && tasks.map(task => `## ${task.title}\n${task.result}`).join('\n\n');
    if (each) return this.#wake(room, first, `Everybody in ${this.#address(room)} has an answer of their own:\n\n${each}\n\nPut them together for the person: the conclusion in one short sentence on a line of its own, then where you all agree, where not and who is right there (check it), and what you advise.`, { reply: true });
    this.#wake(room, first, `Every task in ${this.#address(room)} is done. Check that the whole holds together, put right what does not, and say last what came of it: the point in one short sentence on a line of its own, then what the person has to know.`, { reply: true });
  }

  /** It cannot go on until the person speaks again: what it had is another's. */
  #trouble(room, seat, why) {
    const reason = headline(why) || 'it could not go on';
    this.#put(room, seat.id, { trouble: reason });
    this.#letGo(room, seat, reason);
    if (room.opening) this.#start(room);
  }

  /** What the person opened the room for, to the first member that can take it. */
  /**
   * The room is told what it was opened for. Those the person has start on it are all woken
   * at once: the first of them works out the parts, the rest read up on it meanwhile and take
   * a part as soon as there is one. Without any named it is the first member alone. Whoever
   * of them cannot go on leaves it to the next, and nobody is told twice.
   */
  #start(room) {
    if (room.log.board().size > 0 || room.log.paused) return;
    const able = [...room.seats.values()].filter(seat => this.#reached(seat) && !seat.out);
    const [first = able[0], ...along] = able.filter(seat => room.starters?.includes(seat.id));
    if (!first) return;
    const fresh = [first, ...along].filter(seat => !room.started.has(seat.id));
    for (const seat of fresh) room.started.add(seat.id);
    const others = able.filter(seat => seat !== first).map(({ id }) => id), opening = `The person opened a room and wants this:\n\n${room.opening}\n\n`;
    const also = along.length > 0 ? ` ${along.map(({ id }) => id).join(' and ')} ${along.length > 1 ? 'start' : 'starts'} on it with you and will take parts as soon as the list has some, so put them there first thing.` : '';
    const split = others.length > 0 ? ` If it splits into parts that touch different files, put them on the list (work with add) and take one; ${others.join(' and ')} will be woken for the rest.${also} If it does not, do it yourself, and before you finish have one of them look over what you did (send to ${this.#address(room)}/${others[0]}): fresh eyes see more.` : '';
    if (fresh.includes(first)) this.#wake(room, first, `${opening}Start on it.${split} Say last how you go about it or what came of it: the point in one short sentence on a line of its own, then what the person has to know.`, { reply: true });
    for (const seat of fresh) {
      if (seat !== first) this.#wake(room, seat, `${opening}${first.id} works out its parts and puts them on the list. You start on it at the same time: read up on it now, and take a part as soon as the list has one for you (work), or add one that is missing. Change no files before you have taken a part. Say last what you took and what came of it; if there was nothing for you, say only PASS.`, { reply: true });
    }
  }

  /** The turn it had for what it was offered is over. */
  #passed(room, seat) {
    for (const [task, to] of room.offers) if (to === seat.id) room.offers.delete(task);
    if (seat.offeredBy) this.#toHost(room, seat.offeredBy, { passed: seat.id });
    seat.offeredBy = undefined;
  }

  #letGo(room, seat, why) {
    for (const task of this.#holds(room, seat)) {
      // Its view is nobody else's to give.
      if (room.log.about.each) { this.#change(room, seat.id, task, { state: 'done', result: why }); continue; }
      this.#change(room, seat.id, task, { state: 'open', who: null, why });
      room.tried.add(`${task.id} ${seat.id}`);
    }
  }

  #pause(room, by) {
    if (!room.log.paused) this.#put(room, by, { paused: true });
  }

  /** The person spoke: whatever stood still may go on. */
  #afresh(room) {
    room.ctx.spent = 0;
    room.resting = false;
    room.tried.clear();
    room.passed.clear();
    for (const seat of room.seats.values()) seat.out = false;
  }

  #resume(room) {
    this.#afresh(room);
    if (room.log.paused) this.#put(room, YOU, { paused: false });
  }

  // ── for agents: the tool `work`, and `send` to a room ──────────────────────

  /** What `to` names in a room: undefined for the room itself, else that member's session or its address on another host. */
  async reach(to, from) {
    const [, id, seatId] = to.split('/'), room = this.#known(id, from);
    if (!seatId) return undefined;
    const seat = room.seats.get(seatId);
    if (!seat) throw new PeerError(`${this.#address(room)} has no ${seatId}; there are ${[...room.seats.keys()].join(', ')}`);
    if (seat.node === this.#self) return this.#session(room, seat);
    if (!this.#reached(seat)) throw new PeerError(`${seatId} is on ${this.others?.nameOf(seat.node) ?? 'another device'}, which is out of reach now`);
    return `${this.#address(room, seat)}@${seat.node}`;
  }

  /** The address of the member `name` means to somebody in a room with it: an agent or a seat by its plain name. */
  member(key, name) {
    for (const [room, me] of this.#seatsOf(key)) {
      const seat = [...room.seats.values()].find(each => each !== me && (each.id === name || each.agent === name || `${each.agent}@${each.node}` === name));
      if (seat) return this.#address(room, seat);
    }
    return undefined;
  }

  /** How the others in the room `to` is about know this session; undefined when it is not in it. */
  nameIn(to, key) {
    const room = this.#rooms.get(to.split('/')[1]), seat = room && this.#seatOf(room, key);
    return seat && this.#address(room, seat);
  }

  labelOf(address) {
    const [, id, seat] = address.split('/');
    return this.#rooms.get(id)?.seats.get(seat)?.label;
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
    const made = args.done !== undefined && Array.isArray(args.made) ? await this.#madeOf(room, seat, args.made) : undefined;
    const said = this.#act(room, seat, { ...args, made });
    if (room.resting) this.#resume(room);
    // Its own turn goes on: the others get what is free once this call is over.
    setImmediate(() => this.#offer(room));
    return `${said ? `${said}\n\n` : ''}${this.#view(room, seat)}`;
  }

  async #begin(key, { title, with: others = [] }) {
    const { cwd, agent, label } = this.#peers.describe(key), agents = await this.#agents();
    const names = (Array.isArray(others) ? others : [others]).map(str).filter(Boolean);
    for (const name of names) if (!agents.some(({ id }) => id === name) && !this.#peers.describe(name)) throw new PeerError(`there is no ${name}; call peers to see who is here`);
    const room = this.#open(str(title), cwd, agent);
    this.#sit(room, agent, { agent, label, key });
    for (const name of names) {
      const open = this.#peers.describe(name);
      this.#sit(room, agent, open?.agent ? { agent: open.agent, label: open.label, key: name } : this.#seatFor(agents, name));
    }
    return room;
  }

  /** Agents that can have a seat, here and on other hosts. */
  async #agents() {
    return [...(await this.#peers.around()).agents, ...this.others?.agents() ?? []];
  }

  #seatFor(agents, name) {
    const { id, agent = id, label, host } = agents.find(each => each.id === name);
    return { agent, label, host };
  }

  #open(title, cwd, by, more = {}) {
    const room = this.#room(shortId());
    this.#put(room, by, { open: { title: title.slice(0, 120), cwd, ...more } });
    return room;
  }

  #act(room, seat, { add = [], take, step, done, made, drop, ask, options }) {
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
      this.#change(room, seat.id, task, { state: 'done', step: task.steps.length, result: kept(str(done)), ...made?.kept.length ? { made: made.kept } : {} });
      // Who let something go by while this was going on may think better of it.
      room.passed.clear();
      said.push(`${task.id} is done. Take what is free, or end your turn: you are woken when there is more for you.${made?.lost.length ? ` Not found, so not listed: ${made.lost.join(', ')}.` : ''}`);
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
      if (task.state === 'done') return about.each && !room.finished && task.who !== seat.id ? 'done; kept from you until all are' : `done by ${task.who}: ${headline(task.result) || 'nothing said'}`;
      if (task.state === 'need') return `${task.who} waits for the person: ${headline(task.question)}`;
      if (task.state === 'doing') return task.who === seat.id ? `yours${step}${task.steps[task.step] ? ` (next: ${task.steps[task.step]})` : ''}${task.answer ? `. The person answered: ${task.answer}` : ''}` : `${task.who} is at it${step}`;
      const offer = room.offers.get(task.id);
      if (offer && offer !== seat.id) return `being given to ${offer}`;
      return ready.has(task.id) ? `free${task.why ? ` (${task.why})` : ''}` : `free after ${waits.join(', ')}`;
    };
    const fresh = this.#fresh(room, seat);
    const called = each => (each.name ? `${each.id} "${each.name}"` : each.id);
    const cwd = (seat.key && this.#peers.describe(seat.key)?.cwd) ?? about.cwd, others = [...room.seats.values()].filter(each => each !== seat), far = others.some(each => each.node !== seat.node);
    return [
      `${this.#address(room)} "${about.title}"${cwd ? `, in ${cwd}` : ''}. You are ${called(seat)}. Also here: ${others.map(each => (each.node === seat.node ? called(each) : `${called(each)} (on ${this.others?.nameOf(each.node) ?? 'another device'})`)).concat('the person').join(', ')}.${seat.name ? ' The names in quotes are what the person calls each of you.' : ''}${far ? ' Who is on another device has its own files: put what they need of yours into your words.' : ''}`,
      ...board.size > 0 ? ['Tasks:', ...[...board.values()].flatMap(task => {
        // Only who has it, or may take it now, needs the particulars.
        const mine = (task.who === seat.id && task.state !== 'done') || room.offers.get(task.id) === seat.id;
        return [`- ${task.id} "${task.title}": ${place(task)}`, ...mine && task.details ? [`  ${task.details.replaceAll('\n', '\n  ')}`] : []];
      })] : ['No tasks yet.'],
      ...fresh.length > 0 ? ['New:', ...fresh] : [],
    ].join('\n');
  }

  /** What was said in the room that this member has not been shown, a line each; it has been shown now. */
  #fresh(room, seat) {
    const news = room.log.all().filter(record => record.say && record.by !== seat.id && (record.to.length === 0 || record.to.includes(seat.id) || record.by === YOU) && !(record.kind && record.to.includes(seat.id)));
    const seen = room.told.get(seat.id) ?? new Set(), fresh = news.filter(({ id }) => !seen.has(id));
    room.told.set(seat.id, new Set(news.map(({ id }) => id)));
    return fresh.slice(-12).map(({ by, say, to, files }) => `- ${by === YOU ? 'the person' : by}${to.length > 0 && !to.includes(seat.id) ? ` to ${to.join(', ')}` : ''}: ${headline(say)}${files?.length ? ` (with ${files.map(file => `${file.name}: ${this.#where(room, file)}`).join(', ')})` : ''}`);
  }

  /**
   * What its rooms have said since this session last saw them, for when something else
   * reaches it: an ask from one who has just told the room something is about that.
   */
  news(key) {
    return this.#seatsOf(key).map(([room, seat]) => [room, this.#fresh(room, seat)]).filter(([, fresh]) => fresh.length > 0)
      .map(([room, fresh]) => [`Said in ${this.#address(room)} since you last looked:`, ...fresh].join('\n')).join('\n\n') || undefined;
  }

  /** What was said in a room, oldest first, for a member that looks back. */
  read(key, address, { count = 5, before } = {}) {
    const room = this.#known(address.slice(5).split('/')[0], key);
    if (!this.#seatOf(room, key)) throw new PeerError(`you are not in ${this.#address(room)}`);
    const said = room.log.all().filter(record => record.say), end = before === undefined ? said.length : said.findIndex(({ id }) => id === before);
    if (end < 0) throw new PeerError(`${this.#address(room)} has no message ${before}`);
    const shown = said.slice(Math.max(0, end - Math.min(50, Math.max(1, Number(count) || 5))), end), one = before === undefined && Number(count) === 1;
    if (shown.length === 0) return 'Nothing before that.';
    return shown.map(({ id, by, to, say }) => `#${id} ${by === YOU ? 'the person' : by}${to.length > 0 ? ` to ${to.map(each => (each === YOU ? 'the person' : each)).join(', ')}` : ''}: ${!one && say.length > 2_000 ? `${say.slice(0, 2_000)}… (${say.length} characters)` : say}`).join('\n\n');
  }

  // ── for people ─────────────────────────────────────────────────────────────

  /** `folders`: where members on other hosts work, by host. `modes`: initial permission mode per agent spec. `each`: all answer the same on their own, then one puts it together. `first`: those of `agents` that start on it at once, when it is not the first alone. */
  async open({ title, agents, cwd, folders = {}, modes = {}, each = false, first = [], text }) {
    await this.ready;
    const there = await this.#agents();
    if (agents.length === 0 || agents.some(name => !there.some(({ id }) => id === name))) throw new PeerError('pick agents that can be reached');
    const room = this.#open(title || headline(text), cwd, YOU, each ? { each } : {});
    const seats = agents.map(name => ({ ...this.#seatFor(there, name), ...(modes[name] ? { mode: modes[name] } : {}) }))
      .map(seat => this.#sit(room, YOU, { ...seat, cwd: folders[seat.host] }));
    const starters = each ? [] : seats.filter((seat, at) => first.includes(agents[at])), said = this.#say(room, YOU, text, [], { start: true });
    for (const seat of starters.length > 0 ? starters : seats.slice(0, 1)) this.#tell(room, seat, said.id);
    if (each) {
      for (const { id, label } of room.seats.values()) {
        const { add } = this.#put(room, YOU, { add: { id: `t${shortId().slice(0, 3)}`, title: label, details: kept(text), steps: [], needs: [], for: id } });
        this.#change(room, YOU, room.log.board().get(add.id), { state: 'doing', who: id });
      }
      return room.id;
    }
    room.opening = text;
    room.starters = starters.map(seat => seat.id);
    this.#start(room);
    return room.id;
  }

  /** `files` as the channel carries them (room-files.js): they are kept here, and the record only describes them. */
  async say({ room: id, to, text, files = [] }) {
    await this.ready;
    const room = this.#known(id), seat = to ? room.seats.get(to) : undefined;
    if (to && !seat) throw new PeerError(`there is no ${to} in this room`);
    const kept = await this.#keep(room, decodeAttachments(files));
    this.#resume(room);
    this.#say(room, YOU, text, seat ? [seat.id] : [], kept.length > 0 ? { files: kept } : {});
  }

  async #keep(room, files) {
    const kept = [];
    for (const { bytes, ...file } of files) {
      const own = { id: `f${shortId()}`, ...file, size: bytes.length, host: this.#self };
      await this.#files.put(room.id, { ...own, bytes });
      kept.push(own);
    }
    return kept;
  }

  /** One file of a room, if this host has its bytes: the record of another host's does not make it ours. */
  async file({ room: id, id: fileId }) {
    await this.ready;
    const room = this.#known(id), file = room.log.all().flatMap(record => record.files ?? []).find(each => each.id === fileId);
    const bytes = file?.host === this.#self ? await this.#files.read(room.id, file).catch(() => undefined) : undefined;
    if (!bytes) throw new AgentError('not-found', 'this file is not on this host');
    return { name: file.name, mediaType: file.mediaType, size: file.size, data: bytes.toString('base64') };
  }

  /** Where a member works for this room. */
  async #folder(room, seat) {
    return (seat.key && this.#peers.describe(seat.key)?.cwd) || seat.cwd || await this.#peers.folder?.(room.log.about?.cwd) || room.log.about?.cwd;
  }

  /** The files a finished task made that are there: kept as [{path, size, host}] and the paths that were not. */
  async #madeOf(room, seat, paths) {
    const folder = await this.#folder(room, seat), kept = [], lost = [], seen = new Set();
    if (!folder) return { kept, lost: paths.map(String) };
    for (const raw of paths.map(str).filter(Boolean).slice(0, 12)) {
      const full = resolve(folder, raw);
      if (seen.has(full)) continue;
      seen.add(full);
      const info = await stat(full).catch(() => undefined);
      if (!info?.isFile()) { lost.push(raw); continue; }
      const inside = relative(folder, full);
      kept.push({ path: inside && !inside.startsWith('..') && !isAbsolute(inside) ? inside.split(/[\\/]/).join('/') : full, size: info.size, host: this.#self });
    }
    return { kept, lost };
  }

  /** One file a task listed as made, read from where the member works: nothing else on this host is reachable this way. */
  async made({ room: id, task: taskId, path }) {
    await this.ready;
    const room = this.#known(id), task = room.log.board().get(taskId), seat = task?.state === 'done' ? room.seats.get(task.who) : undefined;
    const listed = Array.isArray(task?.made) && task.made.some(each => each?.path === path && each.host === this.#self);
    const folder = listed && seat ? await this.#folder(room, seat) : undefined, full = folder ? resolve(folder, path) : undefined;
    const info = full ? await stat(full).catch(() => undefined) : undefined;
    const bytes = info?.isFile() && info.size <= FILE_LIMITS.maxFileBytes ? await readFile(full).catch(() => undefined) : undefined;
    if (!bytes || bytes.length > FILE_LIMITS.maxFileBytes) throw new AgentError('not-found', 'this file is not on this host');
    const name = path.split(/[\\/]/).pop();
    return { name, mediaType: madeType(name), size: bytes.length, data: bytes.toString('base64') };
  }

  #where(room, file) {
    return file.host === this.#self ? this.#files.path(room.id, file) : 'not on this device';
  }

  /** Where the files that came with words are, for a member that opens them by path. */
  #filesNote(room, files = []) {
    if (files.length === 0) return '';
    const lines = files.map(file => `- ${file.name} (${file.mediaType}, ${file.size} bytes): ${this.#where(room, file)}`);
    return `\n\nFiles that came with it:\n${lines.join('\n')}${files.some(file => file.width && file.host === this.#self) ? '\nPictures are also attached as images, if you can see them.' : ''}`;
  }

  /** The pictures among them, as bytes, for a member whose backend takes images. */
  async #pictures(room, files = []) {
    const pictures = await Promise.all(files.filter(file => file.width && file.host === this.#self)
      .map(file => this.#files.read(room.id, file).then(bytes => ({ name: file.name, mediaType: file.mediaType, bytes }), () => undefined)));
    return pictures.filter(Boolean);
  }

  async add({ room: id, title, to }) {
    await this.ready;
    const room = this.#known(id);
    this.#resume(room);
    this.#put(room, YOU, { add: { id: `t${shortId().slice(0, 3)}`, title: title.slice(0, 200), steps: [], needs: [], ...(room.seats.has(to) ? { for: to } : {}) } });
  }

  /** Give a task to one member, also one somebody else has. */
  async assign({ room: id, task: taskId, to }) {
    await this.ready;
    const room = this.#known(id), task = room.log.board().get(taskId), seat = room.seats.get(to);
    if (!task || !seat || task.state === 'done') throw new PeerError('this task cannot be given to it');
    const held = this.#held(room, seat);
    if (held && held.id !== taskId) throw new PeerError(`${seat.id} is still at "${held.title}"`);
    this.#resume(room);
    this.#change(room, YOU, task, { state: 'doing', who: seat.id });
  }

  async answer({ room: id, task: taskId, text }) {
    await this.ready;
    const room = this.#known(id), task = room.log.board().get(taskId);
    if (task?.state !== 'need') throw new PeerError('this is already decided');
    this.#resume(room);
    const { id: said } = this.#say(room, YOU, text, [task.who], { about: task.id });
    if (room.seats.has(task.who)) this.#tell(room, room.seats.get(task.who), said);
    this.#change(room, YOU, task, { state: 'doing', answer: kept(text) });
  }

  /** Everybody stops what they do for this room, until the person speaks again. */
  async stop({ room: id }) {
    await this.ready;
    this.#pause(this.#known(id), YOU);
  }

  /** Change one seat's permission mode across the room, and apply it immediately if live here. */
  async setSeatMode({ room: id, seat: seatId, mode }) {
    await this.ready;
    const room = this.#known(id), seat = room.seats.get(seatId);
    if (!seat) throw new PeerError(`there is no ${seatId} in this room`);
    const clean = str(mode);
    if (!clean) throw new PeerError('mode is required');
    if (seat.node === this.#self && seat.key) await this.#peers.setMode(seat.key, clean);
    this.#put(room, YOU, { seatMode: { seat: seat.id, mode: clean } }, { applyMode: false });
    if (seat.node === this.#self && seat.key) this.look();
  }
}
