// How what is kept (post.js) goes between two hosts that both know `post`:
//   {post: id, ...}                 an ask, a note, an answer or a withdrawal, as in neighbours.js
//   {posted: id}                    it is on my disk; you need not send it again
//   {became: id, state, to?, why?}  how far your ask or note has come here
// What comes is fetched whole before it is confirmed, so that nothing of it depends on the sender's run.
import { incoming } from './post.js';
import { arrivedWith } from './peer-with.js';

const MISSING = 10 * 60_000, RETRY = 5_000;

export class PostLine {
  #post;
  #peers;
  #others;
  #take;
  #logger;
  #coming = new Map(); // id of what is being fetched or opened for -> { stop, cancelled }
  #queues = new Map(); // address -> what was last sent there: notes and asks stay in order

  /** `take(entry, files, signal)` fetches the files that come with a message. */
  constructor({ post, peers, others, take, logger }) {
    this.#post = post;
    this.#peers = peers;
    this.#others = others;
    this.#take = take;
    this.#logger = logger;
    post.line = this;
  }

  /** The asker of an ask from there, whichever node its host is by now. */
  origin(host, id) {
    const others = this.#others;
    return { host, id, post: true, get node() { return others.nodeOf(host); } };
  }

  carry({ id, host, body: { text, ...body } }) {
    const { bodies } = this.#others;
    bodies.release(id);
    this.#others.tell(host, { post: id, ...body, ...(text === undefined ? {} : bodies.publish(this.#others.nodeOf(host), text, id)) });
  }

  /** Whether `body` is for here. It waits until what was kept is back: it may be about that. */
  heard(entry, body) {
    if (!body.posted && !body.became && typeof body.post !== 'string') return false;
    void this.#post.ready.then(() => this.#heard(entry, body));
    return true;
  }

  #heard(entry, body) {
    const { host } = entry, { post: id } = body;
    if (body.posted) this.#post.posted(host, body.posted);
    else if (body.became) this.#post.became(host, body);
    else if (body.withdraw) this.#withdrawn(host, body);
    else if (this.#coming.has(incoming(host, id))) return; // the sender is only impatient
    else if (body.answer) void this.#answered(entry, body);
    else if (this.#post.knows(host, id)) this.#others.tell(host, { posted: id });
    else if (body.ask || body.note) void this.#asked(entry, body);
  }

  #withdrawn(host, { post: id, withdraw, confirm }) {
    const key = incoming(host, withdraw), pending = this.#coming.get(key);
    if (pending) { pending.cancelled = true; pending.stop.abort(); }
    const status = this.#peers.withdrawn(host, withdraw) ?? (this.#post.withdrawn(host, withdraw) || pending ? 'cancelled' : 'finished');
    this.#others.tell(host, { posted: id });
    if (confirm) this.#others.tell(host, { withdrawn: withdraw, status });
  }

  /** The words of a message and what came with it. Throws when it has to be sent again. */
  async #whole({ host, node }, { content, text, with: along, unfiled }, signal) {
    const whole = { text: content ? await this.#others.bodies.read(node, content, signal) : text, lost: unfiled };
    if (!along) return whole;
    try {
      whole.with = arrivedWith(along, host);
      if (whole.with.files) whole.with.files = await this.#take({ host, node }, whole.with.files, signal);
    } catch (error) {
      if (this.#others.nodeOf(host) !== node) throw error;
      Object.assign(whole, { with: undefined, lost: error.message });
    }
    return whole;
  }

  /** Run `what` unless it is being done; what fails is not confirmed, and comes again. */
  async #once(key, what) {
    const pending = { stop: new AbortController(), cancelled: false };
    this.#coming.set(key, pending);
    try { return await what(pending); } catch (error) {
      if (!pending.cancelled) this.#logger?.warn?.(`post: ${error.message}`);
    } finally { this.#coming.delete(key); }
  }

  /** Who names only the agent wants a new conversation, which has to wait for nobody. */
  #inTurn(to, run) {
    const queue = typeof to === 'string' && to.includes('/') ? to : undefined;
    const job = run(queue && this.#queues.get(queue));
    if (!queue) return;
    this.#queues.set(queue, job);
    void job.finally(() => { if (this.#queues.get(queue) === job) this.#queues.delete(queue); });
  }

  #asked(entry, body) {
    const { host } = entry, { post: id, ask, note, to } = body;
    this.#inTurn(to, async previous => {
      let lost;
      const row = await this.#once(incoming(host, id), async pending => {
        const whole = await this.#whole(entry, { ...body, text: ask ? body.text : note }, pending.stop.signal);
        if (pending.cancelled) return undefined;
        lost = whole.lost;
        const { from, label, folder, limit, root, parent, later, mode, wake } = body;
        return this.#post.arrived(host, id, ask ? 'ask' : 'note', { from, label, to, folder, limit, root, parent, later, mode, wake, text: whole.text, with: whole.with });
      });
      if (row) this.#others.tell(host, { posted: id });
      if (row && lost) return this.#post.refused(row, 'failed', lost);
      await previous;
      if (row) await this.admit(row);
    });
  }

  /** After a restart. */
  again(row) {
    this.#inTurn(row.in.to, async previous => { await previous; await this.admit(row); });
  }

  /** Bring a message that is kept to its session. */
  async admit(row, since = Date.now()) {
    const current = () => this.#post.wants(row), { origin: { host, id } } = row;
    if (!current()) return;
    const { text, ...args } = this.#post.argsOf(row);
    try {
      if (row.kind === 'note') await this.#peers.noted({ ...args, id: row.id, note: text, current });
      else {
        const there = await this.#peers.asked({ ...args, text, origin: this.origin(host, id), current });
        if (there) this.#post.opened(row, there);
      }
    } catch (error) {
      if (!current()) return;
      // A program such as WebDSH may only be on its way back.
      if (error.passing && Date.now() - since < MISSING) return void setTimeout(() => void this.admit(row, since), RETRY).unref();
      this.#logger?.warn?.(`post: ${error.message}`);
      this.#post.refused(row, 'failed', error.message);
    }
  }

  async #answered(entry, body) {
    const { host } = entry, { post: id, answer, state, spent } = body;
    // One that is not waited for any more is confirmed without being fetched.
    const wanted = () => this.#post.numberOf(host, answer);
    const done = !wanted() || await this.#once(incoming(host, id), async pending => {
      const { text, with: along, lost } = await this.#whole(entry, body, pending.stop.signal), no = wanted();
      if (no) this.#peers.answered(no, host, { state, text: String(text ?? ''), spent, files: along?.files, lost });
      return true;
    });
    if (done) this.#others.tell(host, { posted: id });
  }
}
