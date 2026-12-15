// How the agents on this host talk to each other. Nobody is in charge: every session
// has an address and the same tools (peer-tools.js), and anyone may tell, ask or
// answer anyone. A note wants no answer and wakes nobody; an ask does both.
//
// What keeps a conversation between equals from standing still:
//  - an ask belongs to what its author was doing when it asked, so asks form a tree;
//  - waiting brings whatever an agent could get on with: what it waits for, other agents'
//    asks, and an ask it had put aside once everything for that is in. What was handed over
//    is handed over again until it is answered. So of all open asks, one that waits for no
//    other is always in somebody's hands, and nothing stands still;
//  - an agent that does not wait is woken, later, with the answers to what it put aside;
//  - what an agent says last answers the ask its turn is about, once nothing it asked
//    for that is still open; an ask left unanswered says so. Every ask comes to an end.
// And from running away: each ask is charged to the person's request it goes back to.
//
// A session is driven through a driver, so a DSH session is a peer like any other.
const BUDGET = 20;
const WAIT_MS = 150_000;
const MAX_TEXT = 100_000;
const SHOWN = 2_000;
// An answer longer than this comes cut: whoever asked carries it in its context from then on,
// and can read the rest if the beginning does not do.
const LONG = 4_000, LONG_KEPT = 32;

export class PeerError extends Error {}

const isAsk = ctx => ctx?.state !== undefined;
const open = ask => ask.state === 'open';

export class Peers {
  #drivers;
  #parties = new Map(); // session key -> party
  #asks = new Map(); // id -> ask, until its author has the answer
  #long = new Map(); // id -> the whole of an answer that was cut
  #numbered = 0;
  #delivered = 0;
  #logger;

  /**
   * A driver runs the sessions whose key starts with its prefix: `open(agent, cwd)` gives a
   * session key, `deliver(key, id, text)` starts a turn with an input, `stop(key)` ends the
   * running one, `idle(key)`, `describe(key)` and `read(key)` tell about it, and `agents()`
   * lists who can be opened. It reports back through started/took/said/ended/gone.
   */
  constructor(drivers, { logger } = {}) {
    this.#drivers = drivers;
    this.#logger = logger;
  }

  #driver(key) {
    return this.#drivers.find(driver => driver.owns(key));
  }

  #party(key) {
    if (!this.#parties.has(key)) this.#parties.set(key, { key, inbox: [], turn: undefined, next: undefined, delivery: undefined, waiter: undefined });
    return this.#parties.get(key);
  }

  knows(key) {
    return this.#parties.has(key);
  }

  /** Whether this session has something coming or owed, so it must not be put away. */
  expects(key) {
    const party = this.#parties.get(key);
    return party !== undefined && (party.inbox.some(item => item.kind !== 'note') || party.delivery !== undefined
      || [...this.#asks.values()].some(ask => open(ask) && (ask.from === key || ask.to === key)));
  }

  // ── what the drivers report ────────────────────────────────────────────────

  started(key) {
    const party = this.#party(key);
    party.turn = { ctx: party.next, text: '', held: [] };
    party.next = undefined;
  }

  /** An input is in the running turn, or in the one about to start. */
  took(key, id) {
    const party = this.#parties.get(key);
    if (party?.delivery?.id !== id) return;
    if (party.turn) party.turn.ctx = party.delivery.ctx; else party.next = party.delivery.ctx;
    party.delivery = undefined;
  }

  said(key, text) {
    const turn = this.#parties.get(key)?.turn;
    if (turn && text.trim()) turn.text = text;
  }

  /** `outcome`: completed, stopped (somebody ended it) or failed. */
  ended(key, outcome = 'completed', why) {
    const party = this.#parties.get(key);
    if (!party?.turn) return;
    const { turn } = party;
    party.turn = undefined;
    this.#release(party, undefined);
    for (const ask of turn.held) if (open(ask)) this.#settle(ask, 'unanswered');
    const mine = [...this.#asks.values()].filter(ask => open(ask) && ask.ctx === turn.ctx && turn.ctx !== undefined);
    // Who stops an agent stops what it set going.
    if (outcome === 'stopped') for (const ask of mine) this.#withdraw(ask);
    if (isAsk(turn.ctx) && open(turn.ctx)) {
      if (outcome !== 'completed') this.#settle(turn.ctx, outcome, why);
      else if (mine.length === 0 && !party.inbox.some(({ kind, ask }) => kind === 'reply' && ask.ctx === turn.ctx)) this.#settle(turn.ctx, 'answered', turn.text);
    }
    this.#deliver(party);
  }

  gone(key) {
    const party = this.#parties.get(key);
    if (!party) return;
    this.#parties.delete(key);
    this.#release(party, undefined);
    for (const ask of this.#asks.values()) {
      if (ask.to === key && open(ask)) this.#settle(ask, 'failed', 'its session ended');
      else if (ask.from === key) this.#withdraw(ask);
    }
  }

  // ── the tools ──────────────────────────────────────────────────────────────

  /** One tool call by the session `key`; the text the agent gets back. */
  async call(key, tool, args = {}, signal) {
    const party = this.#party(key);
    party.turn ??= { ctx: party.next, text: '', held: [] };
    switch (tool) {
      case 'peers': return this.#list(key);
      case 'send': return this.#send(party, args);
      case 'wait': return this.#wait(party, args, signal);
      case 'read': return this.#read(args);
      default: throw new PeerError(`unknown tool ${tool}`);
    }
  }

  async #list(me) {
    const agents = (await Promise.all(this.#drivers.map(driver => driver.agents()))).flat();
    const sessions = this.#drivers.flatMap(driver => driver.sessions()).filter(({ key }) => key !== me);
    const lines = [`You are ${me}.`, '', 'Agents you can start something new with (send to the name):',
      ...agents.map(({ id, label }) => `- ${id}: ${label}`)];
    if (sessions.length > 0) lines.push('', 'Conversations already open here (send to the address):',
      ...sessions.map(({ key, label, title, cwd, busy }) => `- ${key}: ${label}${title ? `, "${title}"` : ''}, in ${cwd}, ${busy ? 'working' : 'idle'}`));
    return lines.join('\n');
  }

  async #send(party, { to, message, reply_to: replyTo, expect_reply: expectReply = true, cancel }) {
    if (cancel !== undefined) {
      const ask = this.#asks.get(cancel);
      if (ask?.from !== party.key) throw new PeerError(`you have no ask ${cancel}`);
      this.#withdraw(ask);
      return `${cancel} is withdrawn.`;
    }
    if (typeof message !== 'string' || !message.trim()) throw new PeerError('message is empty');
    if (message.length > MAX_TEXT) throw new PeerError(`message is longer than ${MAX_TEXT} characters; put it in a file and name the file`);
    if (replyTo !== undefined) {
      const ask = this.#asks.get(replyTo);
      if (ask?.to !== party.key) throw new PeerError(`nobody asked you ${replyTo}`);
      if (!open(ask)) throw new PeerError(`${replyTo} is already settled (${ask.state})`);
      this.#settle(ask, 'answered', message);
      return `${replyTo} is answered, back to ${this.#name(ask.from)}.`;
    }
    if (typeof to !== 'string' || !to) throw new PeerError('say whom it is for (`to`), or which ask it answers (`reply_to`)');
    if (to === party.key) throw new PeerError('that is you');
    // What this turn is about: an ask it serves, or a person's request.
    const ctx = party.turn.ctx ??= { spent: 0 }, root = ctx.root ?? ctx;
    if (expectReply && root.spent >= BUDGET) {
      throw new PeerError(`this request has already led to ${BUDGET} asks between agents. Stop here, and tell the person how far you got and what is left.`);
    }
    const key = await this.#reach(to, party.key), item = { from: party.key, text: message };
    if (!expectReply) {
      this.#arrive(key, { kind: 'note', ...item });
      return `Left for ${this.#name(key)}; it will see it when it next works.`;
    }
    root.spent += 1;
    const ask = { id: `a${++this.#numbered}`, ...item, to: key, ctx, root, state: 'open' };
    this.#asks.set(ask.id, ask);
    this.#arrive(key, { kind: 'ask', ask });
    return `${ask.id} is with ${this.#name(key)}. Call wait if you need the answer now; otherwise end your turn and you will be woken with it.`;
  }

  /** An address as it is, or a new session with an agent, where its caller works. */
  async #reach(to, from) {
    if (this.#driver(to)?.describe(to)) return to;
    for (const driver of this.#drivers) {
      if (!(await driver.agents()).some(({ id }) => id === to)) continue;
      return driver.open(to, this.#driver(from).describe(from)?.cwd);
    }
    throw new PeerError(`there is no ${to}; call peers to see who is here`);
  }

  #wait(party, { seconds } = {}, signal) {
    const { turn } = party, held = turn.held.find(open);
    if (held) return this.#asked(held, 'You have not answered this yet:');
    const ready = this.#take(party);
    if (ready) return ready;
    const coming = [...this.#asks.values()].filter(ask => open(ask) && ask.from === party.key && ask.ctx === turn.ctx);
    if (coming.length === 0) return 'Nothing you asked for in this turn is still open.';
    const limit = Math.min(WAIT_MS, Math.max(1, Number(seconds) || WAIT_MS / 1000) * 1000);
    return new Promise((resolve, reject) => {
      const abort = () => { this.#release(party, undefined, true); reject(signal.reason); };
      const timer = setTimeout(() => this.#release(party, `Still waiting for ${coming.map(ask => `${ask.id} (${this.#name(ask.to)})`).join(', ')}. Call wait again, or end your turn: you will be woken with the answer.`), limit);
      timer.unref?.();
      party.waiter = { resolve, stop: () => { clearTimeout(timer); signal?.removeEventListener('abort', abort); } };
      signal?.addEventListener('abort', abort, { once: true });
    });
  }

  #release(party, text, silent = false) {
    const { waiter } = party;
    if (!waiter) return;
    party.waiter = undefined;
    waiter.stop();
    if (!silent) waiter.resolve(text ?? 'This turn is over.');
  }

  /** What has arrived for the running turn, as text; undefined when nothing has. */
  #take(party) {
    const { turn, inbox } = party, parts = [];
    const ask = inbox.find(item => item.kind === 'ask');
    party.inbox = inbox.filter(item => {
      if (item.kind === 'note') parts.push(this.#noted(item));
      else if (item.kind === 'reply' && item.ask.ctx === turn.ctx) parts.push(this.#answered(item.ask));
      else if (item === ask) { turn.held.push(ask.ask); parts.push(this.#asked(ask.ask, 'While you wait, you are asked:')); } else return true;
      return false;
    });
    if (parts.length === 0) parts.push(...this.#aside(party));
    return parts.length > 0 ? parts.join('\n\n') : undefined;
  }

  /** An ask put aside earlier that now has all its answers: somebody may be waiting for it. */
  #aside(party) {
    const ready = party.inbox.find(({ kind, ask }) => kind === 'reply' && isAsk(ask.ctx) && open(ask.ctx)
      && ![...this.#asks.values()].some(other => open(other) && other.ctx === ask.ctx));
    if (!ready) return [];
    const { ctx } = ready.ask, parts = [];
    party.inbox = party.inbox.filter(item => {
      if (item.kind !== 'reply' || item.ask.ctx !== ctx) return true;
      parts.push(this.#answered(item.ask));
      return false;
    });
    party.turn.held.push(ctx);
    return [`Meanwhile, for ${ctx.id}, which you had put aside:`, ...parts, this.#asked(ctx, 'You can answer it now:')];
  }

  #read({ from, count = 5, before } = {}) {
    if (this.#long.has(from)) return this.#long.get(from);
    const read = typeof from === 'string' ? this.#driver(from)?.read(from) : undefined;
    if (!read) throw new PeerError(`there is no conversation ${from}; call peers to see which there are`);
    const end = before === undefined ? read.length : read.findIndex(item => item.id === before);
    if (end < 0) throw new PeerError(`${from} has no message ${before}`);
    const shown = read.slice(Math.max(0, end - Math.min(50, Math.max(1, Number(count) || 5))), end);
    if (shown.length === 0) return 'Nothing before that.';
    const one = before === undefined && Number(count) === 1;
    return shown.map(({ id, who, text }) => `#${id} ${who}: ${!one && text.length > SHOWN ? `${text.slice(0, SHOWN)}… (${text.length} characters)` : text}`).join('\n\n');
  }

  // ── delivery ───────────────────────────────────────────────────────────────

  #arrive(key, item) {
    const party = this.#party(key);
    party.inbox.push(item);
    if (party.waiter) {
      const text = this.#take(party);
      if (text) this.#release(party, text);
    } else this.#deliver(party);
  }

  /** Wake an idle agent for one thing: an ask, or the answers to what it had put aside. */
  #deliver(party) {
    const driver = this.#driver(party.key);
    if (party.turn || party.next || party.delivery || !driver.idle(party.key)) return;
    party.inbox = party.inbox.filter(({ kind, ask }) => kind !== 'reply' || !isAsk(ask.ctx) || open(ask.ctx));
    const first = party.inbox.find(item => item.kind !== 'note');
    if (!first) return;
    const ctx = first.kind === 'ask' ? first.ask : first.ask.ctx, parts = [];
    party.inbox = party.inbox.filter(item => {
      if (item.kind === 'note') parts.push(this.#noted(item));
      else if (item.kind === 'reply' && item.ask.ctx === ctx) parts.push(this.#answered(item.ask));
      else if (item === first) parts.push(this.#asked(first.ask)); else return true;
      return false;
    });
    const left = [...this.#asks.values()].filter(ask => open(ask) && ask.ctx === ctx);
    if (first.kind === 'reply' && left.length > 0) parts.push(`Still open: ${left.map(ask => `${ask.id} (${this.#name(ask.to)})`).join(', ')}.`);
    const delivery = party.delivery = { id: `peer-${++this.#delivered}-${Date.now().toString(36)}`, ctx };
    const fail = reason => {
      if (party.delivery !== delivery) return;
      party.delivery = undefined;
      this.#logger?.warn?.(`peers: ${party.key} did not take a message (${reason})`);
      if (isAsk(ctx) && open(ctx)) this.#settle(ctx, 'failed', reason);
      this.#deliver(party);
    };
    driver.deliver(party.key, delivery.id, parts.join('\n\n')).then(({ accepted, reason }) => { if (!accepted) fail(reason ?? 'it was refused'); }, error => fail(error.message));
  }

  /** Try again for a session that has come to rest on its own. */
  rested(key) {
    const party = this.#parties.get(key);
    if (party) this.#deliver(party);
  }

  #settle(ask, state, text = '') {
    ask.state = state;
    ask.answer = text;
    if (!this.#parties.has(ask.from)) return void this.#asks.delete(ask.id);
    this.#arrive(ask.from, { kind: 'reply', ask });
  }

  /** Take an ask back, and what was set going for it. */
  #withdraw(ask) {
    if (!open(ask)) return;
    ask.state = 'withdrawn';
    this.#asks.delete(ask.id);
    for (const child of this.#asks.values()) if (child.ctx === ask) this.#withdraw(child);
    const party = this.#parties.get(ask.to);
    if (!party) return;
    party.inbox = party.inbox.filter(item => item.ask !== ask);
    if (party.turn?.ctx === ask || party.delivery?.ctx === ask) void Promise.resolve(this.#driver(ask.to).stop(ask.to)).catch(() => {});
  }

  // ── words ──────────────────────────────────────────────────────────────────

  #name(key) {
    const label = this.#driver(key)?.describe(key)?.label;
    return label ? `${label} (${key})` : key;
  }

  #noted({ from, text }) {
    return `A note from ${this.#name(from)}:\n${text}`;
  }

  #asked(ask, lead) {
    const how = lead
      ? `Answer with send(reply_to: "${ask.id}") before you go on.`
      : `What you say last in this turn goes back as the answer; begin with its point in one line. If something is unclear, ask back with send(to: "${ask.from}").`;
    return `${lead ? `${lead}\n\n` : ''}${ask.id} from ${this.#name(ask.from)}, another agent working for the same person:\n\n${ask.text}\n\n${how}`;
  }

  #cut({ id, answer }) {
    if (answer.length <= LONG) return answer;
    this.#long.set(id, answer);
    if (this.#long.size > LONG_KEPT) this.#long.delete(this.#long.keys().next().value);
    const line = answer.lastIndexOf('\n', LONG);
    return `${answer.slice(0, line > LONG / 2 ? line : LONG).trimEnd()}\n\n… (cut; read(from: "${id}") gives all ${answer.length} characters)`;
  }

  #answered(ask) {
    this.#asks.delete(ask.id);
    const who = this.#name(ask.to);
    switch (ask.state) {
      case 'answered': return `${who} answered ${ask.id}:\n\n${this.#cut(ask) || '(it finished without saying anything)'}`;
      case 'unanswered': return `${who} ended its turn without answering ${ask.id}.`;
      case 'stopped': return `${who} was stopped before it could answer ${ask.id}.`;
      default: return `${who} could not answer ${ask.id}: ${ask.answer || ask.state}`;
    }
  }
}
