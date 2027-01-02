// Small values by key, kept in one file that is only ever added to: the last line of a key counts.
// Written at once rather than soon, so that what is sent afterwards is known to be kept.
import { appendFileSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';

const SMALL = 1024 * 1024;

export class PostFile {
  #file;
  #logger;
  #lines = new Map(); // key -> its line, as long as it is held
  #held = 0; // characters in them
  #size = 0; // characters in the file
  #broken = false;
  values = new Map();

  constructor(file, logger) {
    this.#file = file;
    this.#logger = logger;
    let text = '';
    try {
      mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
      text = readFileSync(file, 'utf8');
    } catch (error) {
      // What is there may still be good: it is not written over.
      if (error.code !== 'ENOENT') this.#fail(error);
    }
    const lines = text.split('\n');
    // The host was cut off in the last one: what it was about was not sent yet.
    const half = lines.pop();
    let bad = 0;
    for (const line of lines) {
      try { const { k, v } = JSON.parse(line); this.#hold(k, v, `${line}\n`); } catch { bad += 1; }
    }
    if (bad > 0) logger?.warn?.(`post: ${bad} damaged lines were left out`);
    this.#size = text.length;
    if (half || bad > 0 || this.#size > this.#held) this.#rewrite();
  }

  #fail(error) {
    this.#broken = true;
    this.#logger?.warn?.(`post: messages are not kept over a restart (${error.message})`);
  }

  #hold(key, value, line) {
    this.#held -= this.#lines.get(key)?.length ?? 0;
    if (value === undefined) { this.#lines.delete(key); this.values.delete(key); return; }
    this.#lines.set(key, line);
    this.values.set(key, value);
    this.#held += line.length;
  }

  /** `undefined` lets go of it. */
  set(key, value) {
    if (value === undefined && !this.#lines.has(key)) return;
    const line = `${JSON.stringify({ k: key, v: value })}\n`;
    this.#hold(key, value, line);
    if (this.#broken) return;
    try {
      appendFileSync(this.#file, line, { mode: 0o600 });
      this.#size += line.length;
    } catch (error) { return this.#fail(error); }
    if (this.#size > SMALL && this.#size > 2 * this.#held) this.#rewrite();
  }

  /** False once the disk failed: then nothing is kept, and nobody must be told that it is. */
  get kept() {
    return !this.#broken;
  }

  /** What is said while the host closes its sessions is not what became of it. */
  close() {
    this.tidy();
    this.#broken = true;
  }

  /** Words that were let go of are not left lying in the file. */
  tidy() {
    if (this.#size > this.#held) this.#rewrite();
  }

  #rewrite() {
    if (this.#broken) return;
    try {
      writeFileSync(`${this.#file}.new`, [...this.#lines.values()].join(''), { mode: 0o600 });
      renameSync(`${this.#file}.new`, this.#file);
      this.#size = this.#held;
    } catch (error) { this.#fail(error); }
  }
}
