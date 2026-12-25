import { execFileSync } from 'node:child_process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

test('the packaged Desktop YAML parser matches the repository distribution and license', () => {
  const tool = new URL('../lib/vendor-desktop-profile-yaml.mjs', import.meta.url);
  execFileSync(process.execPath, [fileURLToPath(tool), '--check']);
});
