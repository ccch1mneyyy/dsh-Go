import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const html = fs.readFileSync(process.env.DSH_VARIABLE_YAML_PAGE, 'utf8');
const tag = '<script nonce="n0nce">';
const start = html.lastIndexOf(tag);
const end = html.lastIndexOf('</script></body>');
assert.ok(start >= 0 && end > start + tag.length, 'complete canvas parent script');
const script = html.slice(start + tag.length, end);

async function withVariables(input, check) {
  const calls = [];
  const chat = { children: [], addEventListener() {} };
  const window = {
    setTimeout, clearTimeout, addEventListener() {},
    document: { getElementById: () => chat },
    customElements: { get: () => true },
    IntersectionObserver: class {},
    DshTavern: {
      postMessage: raw => {
        const message = JSON.parse(raw);
        if (message.type === 'call') calls.push(message);
      },
    },
  };
  window.window = window;
  vm.createContext(window);
  vm.runInContext(script, window);
  const ready = window.dsh.scripts.ready();
  assert.equal(calls.length, 1);
  assert.equal(calls[0].method, 'snapshot');
  assert.notEqual(calls[0].id, undefined);
  assert.notEqual(calls[0].id, null);
  window.dsh.answer({
    id: calls[0].id, ok: true,
    result: {
      messages: [{
        messageId: 0, ref: { chatId: 'chat', nodeId: 'node-0' },
        role: 'assistant', name: 'Assistant', message: 'body', data: {},
      }],
      variables: [], lastSeq: 0, pathRevision: 'r', resourceRefs: {},
    },
  });
  await ready;
  assert.equal(calls.length, 1);
  const write = window.replaceVariables(input, { type: 'message', message_id: 0 });
  const settled = write.then(
    () => ({ outcome: 'unexpected_success' }),
    error => ({ outcome: 'planned_rejection', code: error.code, committed: error.committed }),
  );
  assert.equal(calls.length, 2);
  const request = calls[1];
  assert.equal(request.method, 'replaceVariables');
  assert.deepEqual(request.params.target, { scope: 'message', messageId: 0 });
  try {
    assert.deepEqual(request.params.value, input);
    const pending = window.getVariables({ type: 'message', message_id: 0 });
    assert.deepEqual(JSON.parse(JSON.stringify(pending)), input);
    check(window);
  } finally {
    window.dsh.answer({
      id: request.id, ok: false,
      error: {
        code: 'revisionConflict', committed: false,
        message: 'Controlled cleanup after reading the pending display value',
      },
    });
    assert.deepEqual(await settled, {
      outcome: 'planned_rejection', code: 'revisionConflict', committed: false,
    });
  }
}

test('formatted message variables retain ordinary own fields named __proto__', async () => {
  const input = JSON.parse('{"stat_data":{"__proto__":{"child":"kept"},"keep":"visible","$meta":"hidden"}}');
  await withVariables(input, window => {
    const actual = {
      whole: window.formatAsDisplayedMessage('{{format_message_variable::stat_data}}', { message_id: 0 }),
      child: window.formatAsDisplayedMessage('{{format_message_variable::stat_data.__proto__}}', { message_id: 0 }),
    };
    assert.deepEqual(actual, {
      whole: '<p>__proto__:<br>  child: kept<br>keep: visible</p>',
      child: '<p>child: kept</p>',
    });
  });
});

test('formatted message variables retain ordinary values and filter dollar fields recursively', async () => {
  const input = {
    stat_data: {
      count: 0, ready: false, nil: null,
      items: [{ value: 'ok', $meta: 'hidden' }],
      $meta: 'hidden',
    },
  };
  await withVariables(input, window => {
    assert.equal(
      window.formatAsDisplayedMessage('{{format_message_variable::stat_data}}', { message_id: 0 }),
      '<p>count: 0<br>ready: false<br>nil: null<br>items:<br>  - value: ok</p>',
    );
  });
});
