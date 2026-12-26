// Sessions a host archived on its own, for catalogs that have no archive of
// their own (ACP agents): the backend's transcripts stay where they are, and
// only these ids are kept out of the catalog pages this host serves.
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';

function parse(raw) {
  const entries = new Map();
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) return entries;
  for (const [backendId, ids] of Object.entries(raw)) {
    if (!Array.isArray(ids)) continue;
    const kept = ids.filter(id => typeof id === 'string' && id !== '');
    if (kept.length > 0) entries.set(backendId, new Set(kept));
  }
  return entries;
}

export class ArchivedSessions {
  #file;
  #loaded;
  #writing = Promise.resolve();
  #seq = 0;

  constructor(dataRoot) {
    this.#file = dataRoot ? join(dataRoot, 'archived-sessions.json') : undefined;
  }

  #read() {
    return this.#loaded ??= (this.#file
      ? readFile(this.#file, 'utf8').then(text => parse(JSON.parse(text))).catch(() => new Map())
      : Promise.resolve(new Map()));
  }

  /** The archived session ids of one backend. */
  async ids(backendId) {
    return new Set((await this.#read()).get(backendId) ?? []);
  }

  add(backendId, sessionId) {
    const op = this.#writing.then(async () => {
      const entries = await this.#read();
      if (entries.get(backendId)?.has(sessionId)) return;
      const ids = new Set(entries.get(backendId) ?? []);
      ids.add(sessionId);
      const next = new Map(entries);
      next.set(backendId, ids);
      if (this.#file) {
        const snapshot = JSON.stringify(Object.fromEntries([...next].map(([id, set]) => [id, [...set]])));
        await mkdir(dirname(this.#file), { recursive: true, mode: 0o700 });
        const tmp = `${this.#file}.${process.pid}.${++this.#seq}.tmp`;
        try {
          await writeFile(tmp, snapshot, { mode: 0o600 });
          await rename(tmp, this.#file);
        } catch (error) {
          await rm(tmp, { force: true }).catch(() => {});
          throw error;
        }
      }
      this.#loaded = Promise.resolve(next);
    });
    this.#writing = op.catch(() => {});
    return op;
  }

  get pending() {
    return this.#writing;
  }
}
