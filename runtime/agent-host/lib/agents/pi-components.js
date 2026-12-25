// Pi uses two executables, not one. pi-acp@0.0.36 starts `pi --mode rpc`
// (`pi.cmd` on Windows), or the command in PI_ACP_PI_COMMAND. Its own
// executable override is a different role. Share discovery and install plans.
import { posix, win32 } from 'node:path';
import { fallbackLocateExecutable } from './cli-env.js';

export const PI_PACKAGES = {
  cli: { name: '@earendil-works/pi-coding-agent', version: '1.10.0' },
  adapter: { name: 'pi-acp', version: '0.0.36' },
};

function candidates(module, command, options) {
  try {
    const found = typeof module?.discoverExecutables === 'function'
      ? module.discoverExecutables(command, options)
      : [(module?.locateExecutable ?? fallbackLocateExecutable)(command, options)];
    return found.filter(item => item?.executablePath);
  } catch { return []; }
}

export function piCliCommand(env = process.env, platform = process.platform) {
  const name = 'PI_ACP_PI_COMMAND';
  const key = platform === 'win32' ? Object.keys(env).find(k => k.toUpperCase() === name) : name;
  const override = key === undefined ? undefined : env[key];
  return { command: override ?? (platform === 'win32' ? 'pi.cmd' : 'pi'), configured: override != null };
}

function isPiCommandCandidate(command, item, platform) {
  if (platform !== 'win32') return true;
  // pi-acp invokes .cmd/.bat through cross-spawn, otherwise native spawn.
  // In particular finding pi.exe is not evidence that Windows pi.cmd works.
  const ext = win32.extname(command).toLowerCase();
  const actual = win32.extname(item.executablePath).toLowerCase();
  return ext ? ['.cmd', '.bat', '.exe', '.com'].includes(ext) && actual === ext : ['.exe', '.com'].includes(actual);
}

export function locatePiCli(module, { env = process.env, cwd = process.cwd(), platform = process.platform } = {}) {
  const { command, configured } = piCliCommand(env, platform);
  const options = { env, cwd, platform };
  // The adapter passes the command verbatim, not a shell command line. Allow
  // spaces within the path, but do not silently strip quotes or padding.
  const valid = command && command.trim() === command && !/^['"]|['"]$/.test(command);
  const located = valid ? candidates(module, command, options).filter(item => isPiCommandCandidate(command, item, platform)) : [];
  const cli = located.find(item => !item.offPath);
  const foundCli = cli ?? located[0] ?? (!configured && platform === 'win32' ? candidates(module, 'pi', options)[0] : undefined);
  let cliProblem;
  if (!cli) {
    if (configured) cliProblem = 'The command in PI_ACP_PI_COMMAND is not runnable. Correct the configured Pi CLI command before using pi-acp.';
    else if (located.length) cliProblem = 'Pi CLI is installed outside PATH. Add its directory to the host PATH so pi-acp can start it.';
    else if (foundCli) cliProblem = 'Pi CLI was found, but Windows pi-acp starts pi.cmd. Add pi.cmd to PATH or set PI_ACP_PI_COMMAND to the Pi executable.';
  }
  return { command, configured, cli, foundCli, cliProblem };
}

/** An extensionless Windows adapter override may resolve to a launcher sibling.
 * Treat those names as one ambiguous adapter identity, not independent CLIs. */
export function piAdapterFiles(override, platform = process.platform) {
  if (!override) return [];
  if (platform !== 'win32' || /\.(?:exe|cmd|bat|com|ps1|[cm]?js|tsx?|jsx)$/i.test(override)) return [override];
  return [override, ...['.exe', '.cmd', '.bat', '.com', '.ps1'].map(ext => override + ext)];
}

export function piLauncherKey(file, { platform = process.platform, cwd = process.cwd() } = {}) {
  if (!file) return undefined;
  const path = platform === 'win32' ? win32 : posix;
  const key = path.isAbsolute(file) ? path.normalize(file) : path.resolve(cwd, file);
  return platform === 'win32' ? key.toLowerCase() : key;
}

export const piLauncherFiles = item => [item?.executablePath, item?.realPath, item?.shimTarget].filter(Boolean);

function sameLauncher(a, b, executableOverride, options) {
  const keys = new Set([...piLauncherFiles(b), ...piAdapterFiles(executableOverride, options.platform)].map(file => piLauncherKey(file, options)));
  return piLauncherFiles(a).some(file => keys.has(piLauncherKey(file, options)));
}

export function locatePiComponents(module, { env, cwd = process.cwd(), executableOverride, adapterCommand = 'pi-acp', platform = process.platform } = {}) {
  const base = locatePiCli(module, { env, cwd, platform });
  const adapter = candidates(module, adapterCommand, { env, cwd, platform, executableOverride }).find(item =>
    Boolean(executableOverride) || platform !== 'win32' || !item.isScript);
  const missingOverride = executableOverride && !adapter ? executableOverride : undefined;
  const adapterConflict = Boolean(base.cli && adapter && sameLauncher(base.cli, adapter, executableOverride, { platform, cwd }));
  return { ...base, adapter, missingOverride, adapterConflict };
}

/** Disk readiness is evidence that both independently selected commands are discoverable. */
export function piCommandsFound({ cli, adapter, missingOverride, adapterConflict, cliProblem }) {
  return Boolean(cli && adapter && !missingOverride && !adapterConflict && !cliProblem);
}

function adapterFields(adapter) {
  return adapter ? {
    executablePath: adapter.executablePath,
    source: adapter.source ?? 'path',
    offPath: Boolean(adapter.offPath),
  } : {};
}

/** The adapter detection may not see its actual base CLI. Never equate its result with Pi readiness. */
export function piDetection(components, adapterDetection) {
  const { cli, foundCli, adapter, missingOverride, adapterConflict, cliProblem } = components;
  const version = cli?.packageVersion;
  const fields = { cliFound: Boolean(cli || foundCli || adapter), ...adapterFields(adapter), ...(version ? { version } : {}) };
  if (missingOverride) {
    const message = `Configured executable not found: ${missingOverride}`;
    return { installed: false, status: 'broken', ...fields, executablePath: missingOverride, source: 'override', offPath: false, diagnostic: message, hint: message };
  }
  const message = adapterConflict ? 'The configured ACP adapter resolves to the Pi CLI itself. Select the separate pi-acp executable.' : cliProblem;
  if (message) return { installed: false, status: 'broken', ...fields, diagnostic: message, hint: message };
  if (!piCommandsFound(components)) {
    const hint = cli
      ? `Pi CLI is installed; install its ACP adapter: npm i -g ${PI_PACKAGES.adapter.name}@${PI_PACKAGES.adapter.version}`
      : adapter ? `Pi ACP adapter is installed; install the Pi CLI: npm i -g ${PI_PACKAGES.cli.name}@${PI_PACKAGES.cli.version}`
        : `Install Pi and its ACP adapter: npm i -g ${PI_PACKAGES.cli.name} ${PI_PACKAGES.adapter.name}`;
    return { installed: false, status: cli || adapter ? 'needs-component' : 'not-installed', ...fields, hint };
  }
  // Fast scan does not run commands. Full scan still honors the backend's
  // own probe (including any error) instead of reporting a false success.
  if (!adapterDetection) return { installed: false, status: 'checking', ...fields };
  return { ...adapterDetection, ...fields };
}

/** A partial install only installs its absent component, preserving user's CLI. */
export function piInstallPlan(components) {
  if (components.missingOverride || components.adapterConflict || components.cliProblem) return { blocked: piDetection(components).hint };
  const missing = Object.keys(PI_PACKAGES).filter(key => !components[key]).map(key => PI_PACKAGES[key]);
  // Preserve deliberate reinstall/update behavior when both are already present.
  return { packages: missing.length ? missing : Object.values(PI_PACKAGES) };
}
