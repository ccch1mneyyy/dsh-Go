import assert from 'node:assert/strict';
import { test } from 'node:test';
import { roundedRectPath } from '../src/canvas_paths.js';

function oldCanvas() {
  const calls = [];
  const ctx = Object.fromEntries(['moveTo', 'arcTo', 'closePath', 'rect'].map(name => [name, (...args) => calls.push([name, ...args])]));
  return {ctx, calls};
}

test('current canvas keeps the native path and receiver', () => {
  const {ctx, calls} = oldCanvas();
  ctx.roundRect = function (...args) {
    assert.equal(this, ctx);
    calls.push(['roundRect', ...args]);
  };
  roundedRectPath(ctx, 18, 80, 308, 52, 12);
  assert.deepEqual(calls, [['roundRect', 18, 80, 308, 52, 12]]);
});

test('old WebView appends four exact circular corners for chat texture', () => {
  const {ctx, calls} = oldCanvas();
  roundedRectPath(ctx, 18, 80, 308, 52, 12);
  assert.deepEqual(calls, [
    ['moveTo', 30, 80],
    ['arcTo', 326, 80, 326, 132, 12],
    ['arcTo', 326, 132, 18, 132, 12],
    ['arcTo', 18, 132, 18, 80, 12],
    ['arcTo', 18, 80, 326, 80, 12],
    ['closePath'],
  ]);
  assert.equal('roundRect' in ctx, false);
});

test('old canvas clamps oversized radius and preserves a square corner zero radius', () => {
  const {ctx, calls} = oldCanvas();
  roundedRectPath(ctx, 2, 3, 10, 6, 20);
  assert.deepEqual(calls[0], ['moveTo', 5, 3]);
  assert.deepEqual(calls.slice(1,5).map(x => x.at(-1)), [3,3,3,3]);
  assert.deepEqual(calls.at(-1), ['closePath']);
  calls.length = 0;
  roundedRectPath(ctx, 1, 2, 4, 5, 0);
  roundedRectPath(ctx, 1, 2, 0, 5, 3);
  assert.deepEqual(calls, [['rect', 1, 2, 4, 5], ['rect', 1, 2, 0, 5]]);
});

test('unsupported generic roundRect inputs cannot enter this specialized helper', () => {
  const {ctx, calls} = oldCanvas();
  for (const args of [[0,0,-1,2,1], [0,0,1,-2,1], [0,0,1,2,-1], [NaN,0,1,2,1], [0,0,1,2,[1,2]]]) {
    assert.throws(() => roundedRectPath(ctx, ...args), RangeError);
  }
  assert.deepEqual(calls, []);
});
