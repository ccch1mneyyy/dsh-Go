// Which WebDSH and Desktop conversations the person let into the hive, and from where on each may be read. Kept over
// restarts of either side. Who left is kept too: what an agent still has for it must not bring it back.
import { join } from 'node:path';
import { PostFile } from './agents/post-file.js';

const DAY = 24 * 60 * 60_000;
const KEPT = 90 * DAY; // since it was last open
const MOST = 200;

export class Joined {
  #file;

  constructor(dataRoot, logger) {
    this.#file = new PostFile(join(dataRoot, 'hive', 'joined.jsonl'), { warn: text => logger?.warn?.(`joined: ${text}`) });
    for (const [key, value] of [...this.#file.values]) {
      const whole = value && Number.isFinite(value.at) && (value.left === true || Number.isSafeInteger(value.since));
      if (!whole || Date.now() - value.at > KEPT) this.#file.set(key, undefined);
    }
  }

  has(key) { return this.#file.values.get(key)?.since !== undefined; }
  left(key) { return this.#file.values.get(key)?.left === true; }

  /** Of one DSH, as `[key, since, home]`. */
  of(agent) {
    return [...this.#file.values].filter(([key, { since }]) => key.startsWith(`${agent}/`) && since !== undefined).map(([key, { since, home }]) => [key, since, home]);
  }

  add(key, since, home) {
    const had = this.#file.values.get(key);
    // Never further back than it was.
    this.#set(key, { since: Math.max(since, had?.since ?? since), ...(home ? { home } : {}) });
  }

  /** It is open: it counts as used. */
  seen(key) {
    const had = this.#file.values.get(key);
    if (had?.since !== undefined && Date.now() - had.at > DAY) this.#set(key, had);
  }

  leave(key) { this.#set(key, { left: true }); }
  welcome(key) { if (this.left(key)) this.#file.set(key, undefined); }
  forget(key) { this.#file.set(key, undefined); }
  close() { this.#file.close(); }

  #set(key, value) {
    const old = this.#file.values.get(key);
    if (old && value !== old && old.since === value.since && old.left === value.left && old.home === value.home) return;
    this.#file.set(key, { ...value, at: Date.now() });
    if (this.#file.values.size <= MOST) return;
    const [oldest] = [...this.#file.values].filter(([other]) => other !== key).reduce((a, b) => (b[1].at < a[1].at ? b : a));
    this.#file.set(oldest, undefined);
  }
}
