// The Noise implementation against the vectors of packages/dsh_remote (the Dart side checks the same file).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { generateKey, NoiseSession } from '../agent-host/lib/gateway/noise.js';

const b64 = text => Buffer.from(text, 'base64url');
const { vectors: [vector] } = JSON.parse(readFileSync(new URL('../../packages/dsh_remote/test/fixtures/noise-ik.json', import.meta.url), 'utf8'));
const { staticKeys: { initiator: ini, responder: res }, ephemeralPrivateKeys: eph, handshake, transport } = vector;
const pair = () => {
  const prologue = b64(vector.prologue.bytes);
  return [
    new NoiseSession({ initiator: true, privateKey: b64(ini.privateKey), remotePublicKey: b64(res.publicKey), prologue, ephemeral: b64(eph.initiator) }),
    new NoiseSession({ initiator: false, privateKey: b64(res.privateKey), prologue, ephemeral: b64(eph.responder) }),
  ];
};

test('noise: the golden handshake and transport messages match byte for byte', () => {
  const [client, host] = pair();
  const one = client.writeHandshake(b64(handshake.message1.payload));
  assert.equal(one.toString('base64url'), handshake.message1.message);
  assert.equal(host.readHandshake(one).toString('base64url'), handshake.message1.payload);
  assert.equal(host.remoteStatic.toString('base64url'), ini.publicKey);
  const two = host.writeHandshake(b64(handshake.message2.payload));
  assert.equal(two.toString('base64url'), handshake.message2.message);
  assert.equal(client.readHandshake(two).toString('base64url'), handshake.message2.payload);
  for (const step of transport) {
    const [from, to] = step.sender === 'initiator' ? [client, host] : [host, client];
    const sealed = from.encrypt(b64(step.plaintext));
    assert.equal(sealed.toString('base64url'), step.ciphertext);
    assert.deepEqual(to.decrypt(sealed), b64(step.plaintext));
  }
  assert.deepEqual(client.counters, { sending: 2, receiving: 1 });
});

test('noise: tampering, replay, other prologue and a wrong host key fail', () => {
  const [client, host] = pair();
  host.readHandshake(client.writeHandshake());
  client.readHandshake(host.writeHandshake());
  const a = client.encrypt(Buffer.from('first'));
  assert.deepEqual(host.decrypt(a), Buffer.from('first'));
  assert.throws(() => host.decrypt(a), { code: 'NOISE_DECRYPT_FAILED' });
  const forged = client.encrypt(Buffer.from('second'));
  forged[0] ^= 1;
  assert.throws(() => host.decrypt(forged), { code: 'NOISE_DECRYPT_FAILED' });

  const [other] = pair(), stranger = generateKey();
  const rival = new NoiseSession({ initiator: false, privateKey: stranger.privateKey, prologue: b64(vector.prologue.bytes) });
  assert.throws(() => rival.readHandshake(other.writeHandshake()), { code: 'NOISE_DECRYPT_FAILED' });
  const [, third] = pair(), changed = new NoiseSession({ initiator: true, privateKey: b64(ini.privateKey), remotePublicKey: b64(res.publicKey), prologue: Buffer.from('another') });
  assert.throws(() => third.readHandshake(changed.writeHandshake()), { code: 'NOISE_DECRYPT_FAILED' });
  assert.throws(() => host.writeHandshake(), { code: 'NOISE_HANDSHAKE_ORDER' });
});
