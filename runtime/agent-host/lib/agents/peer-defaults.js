// What sessions agents open for each other start with: the model, mode and effort the
// person picked for new chats with that agent. The App keeps those; it tells them here, so
// that nobody is asked for every step by an agent they let work on its own elsewhere.
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';

const PARTS = ['model', 'mode', 'effort'];

export class PeerDefaults {
  #file;
  #all; // a promise of agent -> { model, mode, effort }

  constructor(dataRoot) {
    this.#file = join(dataRoot, 'hive', 'defaults.json');
  }

  #read() {
    return this.#all ??= readFile(this.#file, 'utf8').then(text => clean(JSON.parse(text))).catch(() => ({}));
  }

  async of(agent) {
    return (await this.#read())[agent] ?? {};
  }

  /** Agents not named keep what they have. */
  async keep(defaults) {
    const before = await this.#read(), all = { ...before, ...clean(defaults) };
    if (JSON.stringify(all) === JSON.stringify(before)) return;
    this.#all = Promise.resolve(all);
    await mkdir(dirname(this.#file), { recursive: true, mode: 0o700 });
    await writeFile(this.#file, JSON.stringify(all), { mode: 0o600 });
  }
}

const clean = defaults => Object.fromEntries(Object.entries(defaults ?? {}).map(([agent, picked]) => [agent,
  Object.fromEntries(PARTS.filter(part => typeof picked?.[part] === 'string' && picked[part] && picked[part].length <= 512).map(part => [part, picked[part]]))]));
