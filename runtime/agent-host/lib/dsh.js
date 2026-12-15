// The person's own DSH on this computer, when there is one: found, reused when it already runs, started
// when asked, installed when asked. Its settings and keys are never touched: it is only run as
// `dsh web --host 127.0.0.1 --port 0 --no-open`, like the app does over SSH (remote_bootstrap.dart).
import { execFile, spawn } from 'node:child_process';
import { closeSync, existsSync, openSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { chmod, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { delimiter, dirname, join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { installPackages } from './agents/package-install.js';

const PACKAGE = '@deepseek-ai/dsh';
const WINDOWS = process.platform === 'win32';
const LAUNCH = /https?:\/\/[^\s]*[?&]token=[^\s&]+/g;

/** Where npm, nvm, volta, bun, pnpm and Homebrew put commands, which a service's PATH often lacks. */
function places(home, env) {
  const nested = (root, ...rest) => {
    try { return readdirSync(root).map(name => join(root, name, ...rest)); } catch { return []; }
  };
  return [
    ...(env.PATH ?? env.Path ?? '').split(delimiter),
    ...WINDOWS ? [env.APPDATA && join(env.APPDATA, 'npm'), join(home, 'AppData', 'Roaming', 'npm'), env.PNPM_HOME, env.LOCALAPPDATA && join(env.LOCALAPPDATA, 'pnpm'), join(home, '.volta', 'bin'), join(home, '.bun', 'bin')] : [
      join(home, '.local', 'bin'), join(home, '.npm-global', 'bin'), join(home, '.npm', 'bin'), join(home, '.volta', 'bin'), join(home, '.bun', 'bin'),
      join(home, '.local', 'share', 'pnpm'), join(home, 'Library', 'pnpm'), '/usr/local/bin', '/opt/homebrew/bin',
      ...nested(join(home, '.nvm', 'versions', 'node'), 'bin'), ...nested(join(home, '.local', 'share', 'fnm', 'node-versions'), 'installation', 'bin'),
    ],
  ].filter(Boolean);
}

const isFile = path => { try { return statSync(path).isFile(); } catch { return false; } };

/** How to run the `dsh` at `file`: an npm shim on Windows is a .cmd, which Node will not start without a shell, so the script behind it is. */
function launcher(file) {
  if (!WINDOWS || !/\.(cmd|bat)$/i.test(file)) return { file, args: [] };
  const script = /"%~?dp0%?\\([^"]+\.[cm]?js)"/i.exec(readFileSync(file, 'utf8'))?.[1];
  const entry = script && join(dirname(file), script);
  return entry && existsSync(entry) ? { file: process.execPath, args: [entry] } : { file, args: [], shell: true };
}

/** `dsh` on this computer: `{ file, args, shell? }`, or undefined. */
export function findDsh({ home = homedir(), env = process.env } = {}) {
  for (const directory of places(home, env)) {
    for (const name of WINDOWS ? ['dsh.cmd', 'dsh.exe', 'dsh.bat'] : ['dsh']) {
      const file = join(directory, name);
      if (isFile(file)) return launcher(file);
    }
  }
}

function output(command, args, { env, timeout = 15_000 } = {}) {
  return new Promise(resolve => {
    execFile(command.file, [...command.args, ...args], { env, timeout, windowsHide: true, shell: command.shell }, (failure, stdout) => resolve(failure ? undefined : String(stdout).trim()));
  });
}

const alive = pid => { try { process.kill(pid, 0); return true; } catch (failure) { return failure.code === 'EPERM'; } };

function launchOf(text) {
  const line = text.match(LAUNCH)?.at(-1);
  if (!line) return undefined;
  const url = new URL(line);
  return { port: Number(url.port), token: url.searchParams.get('token') };
}

/** `dataRoot`: where this host keeps what it knows of the DSH it started (`dsh/`). `home`/`env`: for tests. */
export function createDsh({ dataRoot, home = homedir(), env = process.env, startMs = 60_000 }) {
  const directory = join(dataRoot, 'dsh'), pidFile = join(directory, 'web.pid'), logFile = join(directory, 'web.log');
  let installing, starting;

  const answers = async ({ port, token }) => {
    try {
      const response = await fetch(`http://127.0.0.1:${port}/`, { headers: { authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(2000), redirect: 'manual' });
      await response.body?.cancel();
      // Success or the redirect it gives; a 401 is whatever else has the port now.
      return response.status < 400;
    } catch { return false; }
  };

  /** The `dsh web` this host started and is still there, or one the app started over SSH on this computer. */
  async function running() {
    for (const [pidPath, log] of [[pidFile, logFile], [join(home, '.dsh-app-remote', 'web.pid'), join(home, '.dsh-app-remote', 'web.log')]]) {
      const pid = Number(await readFile(pidPath, 'utf8').catch(() => ''));
      if (!pid || !alive(pid)) continue;
      const launch = launchOf(await readFile(log, 'utf8').catch(() => ''));
      if (launch && await answers(launch)) return launch;
    }
  }

  async function status() {
    const command = findDsh({ home, env }), launch = await running();
    return {
      v: 1, installed: command !== undefined, version: command ? await output(command, ['--version'], { env }) ?? null : null,
      running: launch !== undefined, port: launch?.port ?? null, token: launch?.token ?? null,
    };
  }

  async function launch() {
    const have = await running();
    if (have) return have;
    const command = findDsh({ home, env });
    if (!command) throw Object.assign(new Error('DSH is not installed on this computer'), { code: 'not-installed' });
    // The log holds the token of the web page.
    await mkdir(directory, { recursive: true, mode: 0o700 });
    await chmod(directory, 0o700);
    await writeFile(logFile, '', { mode: 0o600 });
    await chmod(logFile, 0o600);
    const log = openSync(logFile, 'a');
    let child;
    try {
      child = spawn(command.file, [...command.args, 'web', '--host', '127.0.0.1', '--port', '0', '--no-open'], {
        cwd: home, env: { ...env, NO_COLOR: '1' }, stdio: ['ignore', log, log], detached: true, windowsHide: true, shell: command.shell,
      });
    } finally { closeSync(log); }
    let exited = false;
    child.once('exit', () => { exited = true; });
    child.once('error', () => { exited = true; });
    child.unref();
    await writeFile(pidFile, String(child.pid));
    for (const stop = Date.now() + startMs; Date.now() < stop;) {
      const found = launchOf(await readFile(logFile, 'utf8').catch(() => ''));
      if (found) return found;
      if (exited) break;
      await delay(100);
    }
    stopProcess(child.pid);
    await rm(pidFile, { force: true });
    const tail = (await readFile(logFile, 'utf8').catch(() => '')).trim().split(/\r?\n/).slice(-5).join('\n');
    throw Object.assign(new Error(`DSH did not start${tail ? `: ${tail}` : ''}`), { code: 'start-failed' });
  }

  function stopProcess(pid) {
    try { process.kill(pid); } catch { /* already gone */ }
  }

  return {
    status,
    /** Started when it is not running; one start at a time. */
    start: async () => { await (starting ??= launch().finally(() => { starting = undefined; })); return status(); },
    install: async () => {
      installing ??= installPackages([{ name: PACKAGE, version: 'latest' }], { global: true }).finally(() => { installing = undefined; });
      const result = await installing;
      if (result.code !== 0) throw Object.assign(new Error(`installing DSH failed: ${result.tail.slice(-3).join(' ')}`), { code: 'install-failed' });
      return status();
    },
    /** For the port a tunnelled `dsh` stream goes to. */
    endpoint: running,
    /** Ends the one this host started (not one that was already there). */
    async stop() {
      const pid = Number(await readFile(pidFile, 'utf8').catch(() => ''));
      if (pid) stopProcess(pid);
      await rm(pidFile, { force: true });
    },
  };
}
