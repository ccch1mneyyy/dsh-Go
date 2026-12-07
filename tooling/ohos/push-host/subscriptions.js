import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';
import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';

export const kinds = ['approval', 'question', 'done', 'failed', 'dsbot-bot', 'dsbot-room'];
const bindingPattern = /^[A-Za-z0-9_-]{43}$/;
export const validBinding = value => typeof value === 'string' && bindingPattern.test(value);
export function validSubscription(row) {
  return validBinding(row?.binding) && typeof row.token === 'string' && /^[!-~]{1,4096}$/.test(row.token) &&
    Array.isArray(row.kinds) && row.kinds.length <= kinds.length && row.kinds.every(k => kinds.includes(k));
}

// The operator's 32-byte key is provisioned separately from this ciphertext.
export function openSubscriptions(path, key) {
  if (key.length !== 32) throw new Error('PUSH_STORAGE_KEY_INVALID');
  let rows = [];
  try {
    const blob = readFileSync(path);
    const decrypt = createDecipheriv('aes-256-gcm', key, blob.subarray(0, 12));
    decrypt.setAuthTag(blob.subarray(12, 28));
    rows = JSON.parse(Buffer.concat([decrypt.update(blob.subarray(28)), decrypt.final()]).toString());
    if (!Array.isArray(rows) || !rows.every(validSubscription)) throw new Error();
  } catch (error) {
    if (error.code !== 'ENOENT') throw new Error('PUSH_STORAGE_UNAVAILABLE');
  }
  return {
    list: () => rows,
    update(binding, subscription) {
      const next = rows.filter(r => r.binding !== binding && (!subscription || r.token !== subscription.token));
      if (!subscription && next.length === rows.length) return;
      if (subscription) next.push(subscription);
      const iv = randomBytes(12);
      const cipher = createCipheriv('aes-256-gcm', key, iv);
      const encrypted = Buffer.concat([cipher.update(JSON.stringify(next)), cipher.final()]);
      mkdirSync(dirname(path), {recursive: true, mode: 0o700});
      const tmp = `${path}.${randomBytes(8).toString('hex')}.tmp`;
      writeFileSync(tmp, Buffer.concat([iv, cipher.getAuthTag(), encrypted]), {mode: 0o600, flag: 'wx'});
      renameSync(tmp, path);
      rows = next;
    },
  };
}
