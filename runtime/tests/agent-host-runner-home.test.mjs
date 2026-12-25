import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { promisify } from 'node:util';

const run = promisify(execFile);
const install = new URL('../agent-host/lib/service/install.js', import.meta.url).href;

test('installed Unix runner reopens the original login home when scheduler HOME differs', { skip: process.platform === 'win32' }, async t => {
  const root = mkdtempSync(join(tmpdir(), 'dsh-runner-home-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const home = join(root, 'login home'), scheduler = join(root, 'scheduler home');
  const bin = join(root, 'bin');
  for (const dir of [home, scheduler, bin]) mkdirSync(dir, { recursive: true });
  // Never ask the machine's real login manager to do anything.
  for (const name of ['systemctl', 'crontab', 'loginctl']) {
    const file = join(bin, name);
    writeFileSync(file, '#!/bin/sh\nexit 2\n');
    chmodSync(file, 0o700);
  }
  const env = { HOME: home, PATH: bin, LC_ALL: 'C' };
  const installed = await run(process.execPath, ['--input-type=module', '-e',
    `import { install } from ${JSON.stringify(install)}; console.log(JSON.stringify(await install({ id: 'synthetic' }))); `],
  { env });
  const { hash } = JSON.parse(installed.stdout);
  const program = join(home, '.dsh-go', 'host');
  const runner = join(program, 'run.mjs');
  const version = join(program, 'versions', hash, 'bin', 'dsh-go-agents.js');
  const output = join(root, 'seen.json');
  // Real installed runner, inert child: capture the directory identity it
  // would use, without launching any model, server, or scheduler.
  writeFileSync(version, `import { writeFileSync } from 'node:fs'; import { homedir } from 'node:os';
writeFileSync(${JSON.stringify(output)}, JSON.stringify({ home: homedir(), cwd: process.cwd(), program: process.env.DSH_GO_HOST_HOME ?? null, args: process.argv.slice(2) }));`);
  const launch = async (args = []) => {
    await run(process.execPath, [runner, ...args], { env: { ...env, HOME: scheduler } });
    return JSON.parse(readFileSync(output, 'utf8'));
  };
  assert.deepEqual(await launch(), { home, cwd: home, program, args: ['serve'] });
  // Manual launches with explicit options retain their own environment.
  assert.deepEqual(await launch(['--port', '0']), { home: scheduler, cwd: scheduler, program: null, args: ['serve', '--port', '0'] });
  // An existing install without the new metadata keeps the legacy behavior
  // until the next install, rather than guessing from a custom program path.
  const context = join(program, 'runner-home.json');
  // A later installer invocation with an explicit program root must not
  // quietly repoint the existing login identity.
  await run(process.execPath, ['--input-type=module', '-e',
    `import { install } from ${JSON.stringify(install)}; await install({ id: 'synthetic' }); `],
  { env: { ...env, HOME: scheduler, DSH_GO_HOST_HOME: program } });
  assert.deepEqual(JSON.parse(readFileSync(context, 'utf8')), { home });
  assert.deepEqual(await launch(), { home, cwd: home, program, args: ['serve'] });
  writeFileSync(context, '{}');
  await assert.rejects(launch(), /invalid installed runner home/);
  rmSync(context);
  assert.deepEqual(await launch(), { home: scheduler, cwd: scheduler, program: null, args: ['serve'] });
});
