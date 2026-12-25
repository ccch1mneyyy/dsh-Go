// Desktop owns its profile. Install a single removable Cordis entry without
// reserializing the user's comments, !!js expressions or other plugin settings.
import { randomUUID } from 'node:crypto';
import { copyFile, lstat, mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';

import { desktopPatch } from './desktop-profile.js';
export { desktopPatch };

const id = 'dsh-go-desktop-hive';

// Installed host versions are garbage-collected. Give Desktop a stable, self-contained
// plugin directory, independent of the app's current executable and of npm.
async function installPlugin(dir) {
  await mkdir(join(dir, 'agents'), { recursive: true, mode: 0o700 });
  await writeFile(join(dir, 'package.json'), '{"private":true,"type":"module"}\n');
  for (const source of ['agents/asks.js', 'agents/peer-tools.js', 'agents/session-modes.js',
    'agents/dsh-peer.js', 'web-hive-link.js', 'web-hive-plugin.js']) {
    await copyFile(new URL(source, import.meta.url), join(dir, source));
  }
}

export async function desktopHive(action, dataRoot, dshHome = process.env.DSH_HOME?.trim() || join(homedir(), '.dsh')) {
  const file = resolve(dshHome, 'profiles', 'desktop', 'cordis.patch.yml');
  const dir = join(dataRoot, 'dsh', 'desktop-plugin');
  const entry = { id, name: join(dir, 'web-hive-plugin.js').replaceAll('\\', '/'), config: { desktop: true, dataRoot } };
  const info = await lstat(file).catch(error => {
    if (error.code === 'ENOENT') throw new Error('Open DSH Desktop once to initialize its profile, then try again.');
    throw error;
  });
  if (!info.isFile()) throw new Error('Expected a regular Desktop profile patch file');
  const text = await readFile(file, 'utf8');
  const next = desktopPatch(text, entry, action);
  if (action === 'status') return next;
  if (action === 'on') await installPlugin(dir);
  if (text !== next) {
    const temp = file + '.' + randomUUID();
    try {
      await writeFile(temp, next, { flag: 'wx', mode: info.mode & 0o777 });
      if (await readFile(file, 'utf8') !== text) throw new Error('Desktop profile changed during installation. Try again.');
      await rename(temp, file);
    } finally {
      await rm(temp, { force: true });
    }
  }
  return action === 'on';
}
