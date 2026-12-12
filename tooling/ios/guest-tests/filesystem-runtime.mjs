// Executed inside the generated override tree against the installed filesystem service.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, symlink, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { Context } from '@deepseek-ai/cordis';
import { LocalFileSystem } from '@deepseek-ai/dsh-fs-local';
import { guestFilePath } from './runtime/ios/guest/file-paths.mjs';

test('filesystem delegation preserves guest aliases, no-follow and cancellation', async t => {
  const base = await mkdtemp(join(tmpdir(), 'ios-guest-files-'));
  const workspaceRoot = join(base, 'work');
  const temporaryRoot = join(base, 'guest-temp');
  const ctx = new Context();
  const owner = Symbol.for('dsh.go.ios.guest.owner');
  t.after(async () => {
    delete globalThis[owner];
    try { await ctx.fiber.dispose(); }
    finally { await rm(base, { recursive: true, force: true }); }
  });
  await Promise.all([mkdir(workspaceRoot), mkdir(temporaryRoot)]);
  await writeFile(join(workspaceRoot, 'input.txt'), 'workspace content');
  await writeFile(join(temporaryRoot, 'temp.txt'), 'temporary content');
  await symlink(join(base, 'outside'), join(workspaceRoot, 'outside-link'));
  await writeFile(join(base, 'outside'), 'outside content');
  let mappings = 0;
  globalThis[owner] = {
    filePath(path, options, subprocess, flags) {
      mappings++;
      return guestFilePath(path, options, subprocess, flags, temporaryRoot);
    },
  };
  await ctx.plugin(LocalFileSystem, { cwd: workspaceRoot });
  const options = { iosGuestWorkspaceRoot: workspaceRoot };
  const workspace = await ctx.fs.resolve('/workspace/input.txt', options);
  assert.equal(String(workspace.targetKey), join(workspaceRoot, 'input.txt'));
  assert.equal(await ctx.fs.readText(workspace), 'workspace content');
  const temporary = await ctx.fs.resolve('/tmp/temp.txt', options);
  assert.equal(String(temporary.targetKey), join(temporaryRoot, 'temp.txt'));
  const relative = await ctx.fs.resolve('input.txt', { ...options, cwd: workspaceRoot });
  assert.equal(String(relative.targetKey), String(workspace.targetKey));
  const ordinary = await ctx.fs.resolve(join(workspaceRoot, 'input.txt'));
  assert.equal(String(ordinary.targetKey), String(workspace.targetKey));
  assert.equal((await ctx.fs.lstat('/workspace/outside-link', options)).type, 'symlink');
  await assert.rejects(ctx.fs.resolve('/workspace/outside-link', options), { code: 'FS_SANDBOX_DENIED' });
  const signal = AbortSignal.abort();
  const before = mappings;
  await assert.rejects(ctx.fs.resolve('/workspace/outside-link', { ...options, signal }), { code: 'FS_ABORTED' });
  await assert.rejects(ctx.fs.lstat('/workspace/outside-link', options, signal), { code: 'FS_ABORTED' });
  assert.equal(mappings, before, 'cancelled calls must not resolve guest paths');
});
